import Foundation
import CryptoKit
import Observation

@Observable @MainActor
final class PhoneModel {
    private var session: PhoneSession?
    private var channel: PhoneChannel?
    private var cursor = 0
    private var refresh: Task<Void, Never>?
    private(set) var generation = 0
    private(set) var macs: [RemoteDevice] = []
    private(set) var mac: RemoteDevice?
    private(set) var online = false
    private(set) var registered = false
    private(set) var busy = false
    private(set) var retrying = false
    var notice = ""
    var members: [RemotePacket.Member] = []
    var questions: [RemotePacket.Ask] = []
    var routes: [RemotePacket] = []
    var progress: [String:RemotePacket] = [:]
    /// Reply text a member is writing for a task sent from this phone, by task id. Shown at the end of the transcript.
    struct Draft: Equatable {
        let id: String
        let member: String
        var text: String
        var finished = false
    }
    private(set) var writing: [String: Draft] = [:]
    /// The Mac pushes the page the phone is viewing and streams reply text, so the phone stops asking after each change.
    private(set) var macLive = false
    /// What the phone sent and when, so a task in flight shows at once and keeps a running clock.
    struct Sent {
        let member: String
        let text: String
        let start: Date
        let answer: Bool
        var media: [PhoneMedia] = []
    }
    /// A picture or video picked on the phone, already sized for the relay.
    struct PhoneMedia: Identifiable, Equatable, Sendable {
        let id: UUID
        let name: String
        let data: Data
        let video: Bool
        /// A small JPEG for the composer strip.
        let preview: Data?
        init(name: String, data: Data, video: Bool, preview: Data?) {
            id = UUID(); self.name = name; self.data = data; self.video = video; self.preview = preview
        }
    }
    /// Pictures and videos waiting in each conversation's composer.
    var attachments: [String: [PhoneMedia]] = [:]
    /// How far each task's pictures and videos have travelled, 0…1.
    private(set) var uploading: [String: Double] = [:]
    /// Gap between upload chunks, so a long video stays under the relay's per-minute message limit.
    static var uploadPace: Duration = .milliseconds(280)
    /// A picture or video from the transcript, ready to open.
    var quickLook: URL?
    @ObservationIgnored private var mediaCache: [String: Content] = [:]
    @ObservationIgnored private var mediaOrder: [String] = []
    @ObservationIgnored private var mediaTail: Task<Void, Never>?
    private(set) var sent: [String:Sent] = [:]
    /// A message that did not get through, kept so the owner can send it again in one tap.
    struct Failed: Identifiable, Equatable {
        let id: String
        let member: String
        let text: String
        let answer: String?
        let route: String?
        let reason: String
        var media: [PhoneMedia] = []
        var uploaded: [String] = []
        /// Whether the Mac may already hold this id. Reusing it lets the Mac drop the copy if the first one arrives too.
        let sameID: Bool
    }
    private(set) var failed: [Failed] = []
    /// How long a task may wait for the Mac to pick it up before the phone offers to send it again.
    static var unanswered: Duration = .seconds(45)
    @ObservationIgnored private var watches: [String: Task<Void, Never>] = [:]
    private(set) var switchNotice = ""

    /// One task on its way or at work, in the order it was sent.
    struct Activity: Identifiable {
        let id: String
        let member: String
        let name: String
        let stage: String
        let start: Date
        let steps: [RemotePacket.Step]
        let total: Int
        let left: Int
        var since: Date? = nil
        var fraction: Double? = nil

        func title(at now: Date) -> String {
            switch stage {
            case "upload":
                return "正在上传附件 · \(Int(((fraction ?? 0) * 100).rounded()))%"
            case "task", "answer":
                return now.timeIntervalSince(since ?? start) < 8 ? "正在送达 Mac" : "Mac 还没回应，可能在休眠或网络较慢"
            case "accepted": return "已交给 \(name)，准备开始"
            case "reply": return "已有回复，还有 \(left) 位在处理"
            default: return total > 0 ? "\(name) 正在工作 · 第 \(total) 步" : "\(name) 正在工作"
            }
        }
    }

    var activities: [Activity] {
        progress.compactMap { id, p -> Activity? in
            guard p.t != "route" else { return nil }
            let origin = sent[id]
            let member = p.member ?? origin?.member ?? ""
            let name = p.t == "accepted" ? (p.text ?? "员工")
                : members.first { $0.id == member }?.name ?? (member.isEmpty ? "团队" : "员工")
            return Activity(id: id, member: origin?.member ?? member, name: name, stage: p.t,
                            start: origin?.start ?? Date(timeIntervalSince1970: p.ts / 1000),
                            steps: p.steps ?? [], total: p.n ?? 0, left: p.n ?? 0,
                            since: Date(timeIntervalSince1970: p.ts / 1000), fraction: uploading[id])
        }.sorted { $0.start < $1.start }
    }

    /// Words sent from this phone that the Mac's transcript does not show yet.
    func echoes(for recipient: String) -> [String] {
        let shown = Set(items.suffix(8).filter { $0.r == "u" }.map { $0.x.trimmingCharacters(in: .whitespacesAndNewlines) })
        return sent.values.filter { $0.member == recipient && !$0.answer && !shown.contains($0.text)
            && Date().timeIntervalSince($0.start) < 90 }
            .sorted { $0.start < $1.start }.map { $0.text + Self.mediaNote($0.media) }
    }
    static func mediaNote(_ media: [PhoneMedia]) -> String {
        let pictures = media.filter { !$0.video }.count, videos = media.count - pictures
        let parts = [pictures > 0 ? "\(pictures) 张图片" : nil, videos > 0 ? "\(videos) 段视频" : nil].compactMap { $0 }
        return parts.isEmpty ? "" : "\n\n📎 " + parts.joined(separator: "、")
    }

    struct Preview: Identifiable {
        let id: String
        let title: String
    }
    private(set) var teamModel: RemotePacket.TeamModel?
    private var teamStamp = 0.0
    private(set) var switchingTeam = false
    private(set) var switchError = ""
    var providers: [RemotePacket.Provider] = []
    var providerStamp: Date?
    var deviceSnapshot: RemotePacket?
    var firstPage: RemotePacket?
    private(set) var lastReport: (id: String, content: Content)?
    func recent(_ date: Date?) -> Bool {
        if let date { return Date().timeIntervalSince(date) < 90 }
        return false
    }
    func recent(_ packet: RemotePacket?) -> Bool {
        recent(packet.map { Date(timeIntervalSince1970: $0.ts / 1000) })
    }
    var preview: Preview?
    @ObservationIgnored var pending: [String: AsyncThrowingStream<RemotePacket, Error>.Continuation] = [:]
    @ObservationIgnored var deadlines: [String: Task<Void, Never>] = [:]

    // Papers on this phone and the reader's AI work. Papers.swift holds the logic.
    var shelf: [SavedPaper] = []
    var paperCatalog: [RemotePacket.Item] = []
    /// Characters in each paper's 解读 on the Mac, by record.
    var readingSizes: [String: Int] = [:]
    /// 解读 already on this phone, so they open offline.
    var savedReadings: Set<String> = []
    var downloads: [String: PaperDownload] = [:]
    var downloadErrors: [String: String] = [:]
    @ObservationIgnored var downloadQueue: [String] = []
    @ObservationIgnored var activeDownload: (id: String, task: Task<Void, Never>)?
    /// 解读 and questions in progress, by task id.
    var studies: [String: PhoneStudy] = [:]
    var studyErrors: [String: String] = [:]
    var paperAsks: [String: [PaperAsk]] = [:]
    var translationNotes: [String: String] = [:]
    @ObservationIgnored var translationWatch: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var paragraphs: [String: String] = [:]
    /// The iPhone's own offline translation, set by the reader. Tried before the Mac.
    @ObservationIgnored var paragraphSave: Task<Void, Never>?
    @ObservationIgnored var offlineTranslate: ((String) async throws -> String)?
    /// The paper whose new 解读 just arrived, for a short notice; the version bumps once its text is here.
    var readingNotice: String?
    var readingVersion = 0
    @ObservationIgnored private var slotTail: Task<Void, Never>?

    /// The Mac keeps one document transfer per phone and drops the older one when another starts.
    /// Everything that uses it runs here, one after another.
    func exclusive<T: Sendable>(_ body: @escaping @MainActor () async throws -> T) async throws -> T {
        let previous = slotTail
        let job = Task { @MainActor () async throws -> T in
            _ = await previous?.value
            try Task.checkCancellation()
            return try await body()
        }
        slotTail = Task { _ = try? await job.value }
        return try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
    }
    var recipient = ""
    var drafts: [String:String] = [:]
    var items: [RemotePacket.Item] = []
    // In-memory only. Never reuse a transcript across an account or pairing change.
    private var recent: [String:([RemotePacket.Item], Bool)] = [:]
    var hasMore = false
    var loaded = false
    var signedIn: Bool { session != nil }
    var paired: Bool { mac?.link == .approved }
    var code: String? {
        guard let mac, let key = try? session?.privateKey else { return nil }
        return RemoteCrypto.confirmationCode(macKey: mac.publicKey, phoneKey: RemoteCrypto.publicKey(of: key))
    }

    private let server: URL
    private let save: (PhoneSession?) throws -> Void

    init(server: URL = AccountAPI.defaultServer,
         load: () throws -> PhoneSession? = PhoneSession.load,
         save: @escaping (PhoneSession?) throws -> Void = PhoneSession.save) {
        self.server = server
        self.save = save
        do { session = try load() }
        catch { notice = error.localizedDescription }
        loadPaperShelf()
    }

    private func api(_ value: PhoneSession) -> RemoteAPI {
        RemoteAPI(server: server, token: value.token)
    }

    func perform(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        notice = ""
        Task {
            defer { busy = false }
            do { try await action() }
            catch RemoteFailure.signedOut { expire() }
            catch is CancellationError {}
            catch { notice = error.localizedDescription }
        }
    }

    func connect(_ text: String) async throws {
        guard session == nil else { throw ClientError("请先解除原有配对。") }
        let key = P256.KeyAgreement.PrivateKey()
        let claim = try await RemoteAPI(server: server, token: "").claim(text, phoneKey: RemoteCrypto.publicKey(of: key))
        let value = PhoneSession(token: claim.token, key: key.rawRepresentation, pin: .init(id: claim.mac, publicKey: claim.key))
        do {
            guard session == nil else { throw ClientError("当前已经连接。") }
            try save(value)
        } catch {
            await AccountAPI(server: server).logout(token: value.token)
            throw error
        }
        session = value
        restart()
    }

    func login(email: String, code: String) async throws {
        let value = try await PhoneSession.login(email: email, code: code, server: server)
        try save(value)
        session = value
        restart()
    }

    func logout() async throws {
        guard let value = session else { return }
        try save(nil)
        reset()
        await AccountAPI(server: server).logout(token: value.token)
    }

    private func expire() {
        let pairedDevice = session?.token.hasPrefix("mtpair.") == true
        reset()
        do { try save(nil); notice = pairedDevice ? "配对已取消或失效，请重新扫码。" : "登录已过期，请重新登录。" }
        catch { notice = error.localizedDescription }
    }

    private func reset() {
        clearPapers()
        session = nil
        macs = []
        cursor = 0
        clearChat()
        restart()
    }

    private func clearChat() {
        preview = nil
        teamModel = nil
        teamStamp = 0
        switchingTeam = false
        switchError = ""
        providers = []
        providerStamp = nil
        providerRequest = nil
        providersRefreshing = false
        firstPage = nil
        lastReport = nil
        deviceSnapshot = nil
        mac = nil
        members = []
        questions = []
        routes = []
        progress = [:]
        writing = [:]
        macLive = false
        read = [:]
        UserDefaults.standard.removeObject(forKey: Self.readKey)
        sent = [:]
        failed = []
        attachments = [:]
        uploading = [:]
        mediaCache = [:]
        mediaOrder = []
        asks = [:]
        watches.values.forEach { $0.cancel() }
        watches = [:]
        switchNotice = ""
        drafts = [:]
        recent = [:]
        recipient = ""
        items = []
        hasMore = false
        loaded = false
    }

    func restart() {
        pause()
        generation += 1
    }

    func pause() {
        switchingTeam = false
        refresh?.cancel()
        for request in pending.values { request.finish(throwing: ClientError("与 Mac 的连接已中断，请重新连接。")) }
        channel = nil
        online = false
        registered = false
    }

    func pair(scan: String? = nil, selected: RemoteDevice? = nil) async throws {
        guard var value = session, registered else { throw ClientError("正在恢复连接，请稍后重试。") }
        let relay = api(value)
        let list = try await relay.devices()
        let peer: RemoteDevice
        if let scan {
            peer = try RemoteInvite.resolve(scan, devices: list)
        } else if let selected, let found = list.first(where: {
            $0.isMac && $0.id == selected.id && $0.publicKey == selected.publicKey
        }) {
            peer = found
        } else { throw ClientError("请选择要连接的 Mac。") }
        guard peer.online else { throw ClientError("请在 Mac 打开 Myteam，确认手机遥控已就绪。") }
        if peer.link == .none { try await relay.requestLink(to: peer.id) }
        guard session?.token == value.token else { return }
        value.pin = .init(id: peer.id, publicKey: peer.publicKey)
        try save(value)
        session = value
        restart()
    }

    func unlink() async throws {
        guard let value = session, let pin = value.pin else { return }
        try await api(value).unlink(pin.id)
        guard session?.token == value.token else { return }
        try forgetMac()
    }

    private func forgetMac() throws {
        if session?.token.hasPrefix("mtpair.") == true {
            try save(nil)
            reset()
            return
        }
        var value = session
        value?.pin = nil
        try save(value)
        session = value
        clearChat()
        clearPapers()
        restart()
    }

    // Only the active scene owns a poll. The cursor advances after authenticated
    // packets have been handled. Resume requests fresh state, never repeats tasks.
    #if DEBUG
    /// Xcode-only: MYTEAM_DEMO=1 fills the app with sample people, messages and models so the
    /// simulator shows the real screens without a Mac. Nothing is sent anywhere.
    var demo = false
    func fillDemo() {
        demo = true
        notice = ""
        session = PhoneSession(token: "demo", key: Data(repeating: 7, count: 32), pin: nil)
        mac = RemoteDevice(["id": "demo-mac", "kind": "mac", "name": "MacBook Pro", "publicKey": "demo", "online": true, "link": "approved"])
        online = true
        members = [.init(id: "researcher", name: "研究员", job: "文献与资料", busy: true),
                   .init(id: "engineer", name: "工程师", job: "机器人应用", busy: false),
                   .init(id: "finance", name: "财务", job: "账目与报价", busy: false)]
        recipient = ""
        let now = Date().timeIntervalSince1970
        items = [
            .init(id: "d1", r: "u", x: "帮我看下这周燃料电池方向有什么新论文，挑三篇最值得读的。", ts: now - 3600),
            .init(id: "d2", r: "m", who: "研究员", x: "挑了三篇：\n\n1. **PEM 电堆自动装配的视觉对位**：用双目相机把膜电极对位误差压到 0.1 mm。\n2. **气体扩散层的在线缺陷检测**：产线上 30 ms 一张。\n3. **低铂催化剂的寿命测试**：给出 5000 小时数据。\n\n| 论文 | 方向 | 值得读的原因 |\n|---|---|---|\n| PEM 装配 | 自动化 | 和你的工装方向最近 |\n| GDL 检测 | 视觉 | 可直接用在产线 |\n| 低铂寿命 | 材料 | 数据完整 |", ts: now - 3500),
            .init(id: "d3", r: "u", x: "第一篇帮我写个中文解读。", ts: now - 600),
            .init(id: "d4", r: "m", who: "研究员", x: "好的，正在通读原文，写好后放进「资料」。", ts: now - 590)]
        loaded = true
        var claude = RemotePacket.Provider(id: "Claude Code", name: "Claude · Cage", status: "已登录", enabled: true)
        claude.balances = ["5 小时额度  剩 72%", "本周额度  剩 41%"]
        claude.options = [.init("opus", "Opus 5.5"), .init("sonnet", "Sonnet 5.5")]
        var codex = RemotePacket.Provider(id: "Codex", name: "Codex", status: "已登录", enabled: true)
        codex.balances = ["5 小时额度  剩 90%"]
        let cursor = RemotePacket.Provider(id: "Cursor", name: "Cursor", status: "未登录", enabled: false)
        providers = ToolBrand.sorted([codex, cursor, claude])
        teamModel = .init(count: 3, engine: "Claude Code", modelID: nil, label: "Claude Code · 默认", pending: 0, revision: "demo")
    }
    #endif

    func listen() async {
        #if DEBUG
        if demo { return }
        #endif
        guard let value = session else { return }
        let run = generation
        var delay = 1
        let relay = api(value)
        while !Task.isCancelled && run == generation {
            do {
                let phone = try await relay.registerPhone(name: "Myteam · iPhone", publicKey: RemoteCrypto.publicKey(of: value.privateKey))
                var wait = 0
                var lastSync = Date.distantPast
                while !Task.isCancelled && run == generation {
                    let result = try await relay.poll(after: cursor, wait: wait)
                    try Task.checkCancellation()
                    guard run == generation else { return }
                    registered = true
                    retrying = false
                    delay = 1
                    macs = result.devices.filter(\.isMac)
                    wait = 10
                    if let pin = value.pin {
                        guard let peer = macs.first(where: { $0.id == pin.id && $0.publicKey == pin.publicKey }),
                              peer.link != .none else {
                            try forgetMac()
                            notice = "配对已取消或 Mac 密钥已变化，请重新连接。"
                            return
                        }
                        mac = peer
                        if peer.link == .approved {
                            let conn = try value.channel(mac: peer, phone: phone)
                            channel = conn
                            for item in result.messages where item.from == peer.id {
                                do { receive(try conn.receive(item)) }
                                catch {
                                    // A paper arrives as raw encrypted frames, not packets.
                                    if let frame = conn.frame(item) { receive(frame) }
                                    else { notice = "有消息无法解密，请刷新对话。" }
                                }
                            }
                            let reconnect = !online || Date().timeIntervalSince(lastSync) > 90
                            online = peer.online
                            if peer.online && reconnect {
                                // Both go out at once: the roster and the page come back in the same wait.
                                let hello = { var packet = RemotePacket("hello"); packet.live = true; return packet }()
                                async let greeted: Void = conn.send(hello, via: relay)
                                async let asked: Void = conn.send(RemotePacket("history", member: recipient), via: relay)
                                _ = try await (greeted, asked)
                                try Task.checkCancellation()
                                guard run == generation else { return }
                                lastSync = Date()
                            }
                            wait = online ? 35 : 6
                        } else { channel = nil; online = false; wait = 4 }
                    }
                    cursor = max(cursor, result.messages.last?.id ?? 0)
                }
            } catch {
                guard !Task.isCancelled, run == generation else { return }
                if error as? RemoteFailure == .signedOut { expire(); return }
                pause()
                retrying = true
                try? await Task.sleep(for: .seconds(delay))
                delay = min(delay * 2, 30)
            }
        }
    }

    #if DEBUG
    /// Bench builds watch every packet the phone handles. Never set in shipped builds.
    @ObservationIgnored var probe: ((RemotePacket) -> Void)?
    #endif

    private func receive(_ p: RemotePacket) {
        #if DEBUG
        probe?(p)
        #endif
        if let state = p.teamModel, p.ts >= teamStamp {
            teamModel = state
            teamStamp = p.ts
            switchError = ""
        }
        if p.t == "devices", p.ts >= (deviceSnapshot?.ts ?? 0) { deviceSnapshot = p }
        if let id = p.id, studies[id] != nil, ["accepted", "steps", "reply", "error", "sendFailed"].contains(p.t) {
            studyPacket(p)
            return
        }
        if p.t == "error", let id = p.id, let request = pending[id] {
            request.finish(throwing: ClientError(p.text ?? "Mac 未完成请求。"))
            return
        }
        switch p.t {
        case "dismissedAsk", "tokenUsage", "teamModel", "catalog", "chunk", "documentError", "providers", "devices", "screen", "video", "thumbnail", "uploaded",
             "paperStart", "paperBlock", "reading", "translation", "translatedText":
            // The fresh readings that follow the Mac's quick answer.
            if p.t == "providers", let id = p.id, pending[id] == nil, id == providerRequest { applyProviders(p); return }
            guard let id = p.id, let request = pending[id] else { return }
            if p.t == "documentError" { request.finish(throwing: ClientError(p.text ?? "读取资料失败。")) }
            else { request.yield(p); resetDeadline(id) }
        case "roster":
            macLive = p.live == true
            members = p.members ?? []
            let active = Set(members.map(\.id) + [""])
            recent = recent.filter { active.contains($0.key) }
            if !recipient.isEmpty && !members.contains(where: { $0.id == recipient }) { select("") }
        case "asks": questions = p.asks ?? []
        case "page":
            guard p.member == recipient else { return }
            let page = p.items ?? []
            if let before = p.before {
                guard before == items.first?.id else { return }
                items = page + items
                hasMore = p.more == true
            } else {
                if let first = page.first, let start = items.firstIndex(where: { $0.id == first.id }), start > 0 {
                    items = Array(items[..<start]) + page
                } else {
                    items = page
                    hasMore = p.more == true
                }
            }
            loaded = true
            // The finished reply is in the transcript now.
            if writing.values.contains(where: \.finished) { writing = writing.filter { !$0.value.finished } }
        case "changed":
            firstPage = nil
            requestHistory(debounce: true)
        case "route":
            if let id = p.id { progress[id] = nil; sent[id] = nil }
            if !routes.contains(where: { $0.id == p.id }) { routes.append(p) }
        case "accepted", "steps", "reply", "error":
            if let id = p.id, p.t != "error" || sent[id] == nil {
                watches.removeValue(forKey: id)?.cancel()
                failed.removeAll { $0.id == id }
            }
            if p.t == "error", let id = p.id, let origin = sent[id] {
                // The Mac turned it down; hold the words so the owner can try again.
                watches.removeValue(forKey: id)?.cancel()
                progress[id] = nil
                sent[id] = nil
                fail(.init(id: id, member: origin.member, text: origin.text, answer: origin.answer ? asks[id] : nil,
                           route: nil, reason: p.text ?? "任务未执行。", media: origin.media, sameID: false))
                requestHistory(debounce: true)
                return
            }
            if let id = p.id {
                if p.t == "error" || (p.t == "reply" && (p.n ?? 0) == 0) { progress[id] = nil; forget(id) }
                else if p.t == "steps", p.steps?.isEmpty != false, let old = progress[id], old.t == "steps" { progress[id]?.n = p.n }
                else { progress[id] = p }
                if p.t == "steps" { write(p, task: id) }
                if p.t == "error" { writing = writing.filter { $0.value.id != id } }
                if p.t == "reply" { finishDraft(Self.draftKey(id, p.member ?? "")) }
            }
            if p.t == "error" { notice = p.text ?? "任务未执行。" }
            // A live Mac pushes the page right after it accepts the task or the reply lands.
            if p.t != "steps" && (!macLive || p.t == "error") { requestHistory(debounce: true) }
        default: break
        }
    }

    /// The reply as it is written. A piece that does not line up with what the phone holds waits for the next whole copy.
    private func write(_ p: RemotePacket, task id: String) {
        guard let text = p.draft, let at = p.draftAt else { return }
        let member = p.member ?? sent[id]?.member ?? ""
        // A group task can go to several members at once, each writing their own reply.
        let key = Self.draftKey(id, member)
        if at == 0 {
            writing[key] = text.isEmpty ? nil : Draft(id: id, member: member, text: text)
        } else if var draft = writing[key], !draft.finished, draft.text.utf16.count == at {
            draft.text += text
            writing[key] = draft
        }
    }
    static func draftKey(_ task: String, _ member: String) -> String { task + "|" + member }

    /// Keep the streamed words until the page with the finished reply arrives, at most a few seconds.
    private func finishDraft(_ key: String) {
        guard writing[key] != nil else { return }
        writing[key]?.finished = true
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            if self?.writing[key]?.finished == true { self?.writing[key] = nil }
        }
    }

    /// The last message the owner saw in each conversation, for the new-messages divider. Ids only, no content.
    @ObservationIgnored private var read: [String: String] = UserDefaults.standard.dictionary(forKey: PhoneModel.readKey) as? [String: String] ?? [:]
    static let readKey = "myteam.phone.read"
    func lastRead(_ recipient: String) -> String? { read[recipient] }
    func markRead(_ recipient: String, id: String) {
        guard read[recipient] != id, recipient.count <= 64 else { return }
        read[recipient] = id
        if read.count > 60 { read = read.filter { entry in entry.key.isEmpty || members.contains { $0.id == entry.key } } }
        UserDefaults.standard.set(read, forKey: Self.readKey)
    }

    /// Drafts for the conversation on screen, oldest task first.
    func liveDrafts(for recipient: String) -> [Draft] {
        writing.values.filter { recipient.isEmpty ? sent[$0.id]?.member ?? "" == "" || $0.member == "" : $0.member == recipient }
            .sorted { (sent[$0.id]?.start ?? .distantPast) < (sent[$1.id]?.start ?? .distantPast) }
    }

    /// Keep the words on screen until the transcript shows them, then let them go.
    private func forget(_ id: String) {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            self?.sent[id] = nil
            self?.asks[id] = nil
        }
    }

    func select(_ member: String) {
        if loaded && recipient != member && (recipient.isEmpty || members.contains(where: { $0.id == recipient })) {
            recent[recipient] = (Array(items.suffix(24)), hasMore || items.count > 24)
        }
        if recipient != member {
            recipient = member
            items = recent[member]?.0 ?? []
            hasMore = recent[member]?.1 ?? false
            loaded = recent[member] != nil
        }
        requestHistory()
    }

    func requestHistory(before: String? = nil, debounce: Bool = false) {
        refresh?.cancel()
        let target = recipient
        refresh = Task {
            do {
                if debounce { try await Task.sleep(for: .milliseconds(350)) }
                try Task.checkCancellation()
                try await transmit(RemotePacket("history", member: target, before: before))
            } catch { if !Task.isCancelled && online { notice = error.localizedDescription } }
        }
    }

    func transmit(_ packet: RemotePacket) async throws {
        guard online, let session, let channel else { throw ClientError("Mac 尚未连接。") }
        try await channel.send(packet, via: api(session))
    }

    func resetDeadline(_ id: String, seconds: Int = 25) {
        deadlines[id]?.cancel()
        deadlines[id] = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            self?.pending[id]?.finish(throwing: ClientError("Mac 没有响应，请确认 Myteam 已更新并保持在线。"))
        }
    }

    struct Content: Sendable {
        let data: Data
        let name: String?
        let attachments: [String]
        var paperPages: Int?
    }

    struct PaperGroup: Identifiable {
        let id: String
        let papers: [RemotePacket.Item]
    }

    static func paperGroups(_ entries: [RemotePacket.Item]) -> [PaperGroup] {
        let grouped = Dictionary(grouping: entries) { $0.paperTopic ?? "未分类" }
        var seen = Set<String>()
        return entries.compactMap { item in
            let name = item.paperTopic ?? "未分类"
            guard seen.insert(name).inserted else { return nil }
            return PaperGroup(id: name, papers: grouped[name] ?? [])
        }
    }

    /// Fetch metadata only. A topic can span two or more catalog pages.
    func paperList(_ search: String, after: String?) async throws -> (items: [RemotePacket.Item], more: Bool) {
        var cursor = after
        var ids = Set<String>()
        var entries: [RemotePacket.Item] = []
        for _ in 0..<10 {
            let next = try await catalog(search, after: cursor, literature: true)
            try Task.checkCancellation()
            let items = next.items ?? []
            let fresh = items.filter { ids.insert($0.id).inserted }
            entries += fresh
            guard next.more == true else { return (entries, false) }
            guard !fresh.isEmpty, let end = items.last?.id, end != cursor else {
                throw ClientError("文献列表已变化，请下拉刷新。")
            }
            cursor = end
        }
        return (entries, true)
    }

    func catalog(_ search: String, after: String?, literature: Bool = false) async throws -> RemotePacket {
        let page = try await request(.init("library", text: String(search.prefix(100)), name: literature ? "papers" : nil, before: after), expecting: "catalog")
        try Task.checkCancellation()
        if literature && page.name != "papers" { throw ClientError("请更新 Mac 上的 Myteam 后查看文献。") }
        if !literature && search.isEmpty && after == nil { firstPage = page }
        return page
    }

    /// Asks the Mac to show its 「允许查看桌面」 sheet, or its Screen Recording settings once granted.
    func requestDisplay() async throws -> String {
        try await request(.init("requestDisplay"), expecting: "devices").text ?? ""
    }

    func closeScreen(_ viewer: String? = nil) async {
        var packet = RemotePacket("closeScreen", id: UUID().uuidString)
        packet.viewerID = viewer
        try? await transmit(packet)
    }

    func screen(_ device: String, viewer: String, jpeg: Bool = false) async throws -> (data: Data, preview: Bool, at: Date) {
        guard deviceSnapshot?.desktopAccess == true else { throw ClientError("这台 iPhone 暂无查看权限。") }
        var packet = RemotePacket("screen", ev: device)
        packet.viewerID = viewer
        packet.highResolution = true
        if jpeg { packet.jpeg = true }
        let frame = try await request(packet, expecting: "screen")
        guard let data = frame.bytes, deviceSnapshot?.desktopAccess == true else {
            throw ClientError("已停止共享。")
        }
        return (data, frame.previewOnly == true, Date(timeIntervalSince1970: frame.ts / 1000))
    }

    func switchTeam(engine: String, modelID: String?) async {
        guard !switchingTeam, online, let state = teamModel, state.count > 0 else { return }
        let origin = generation
        switchingTeam = true
        switchError = ""
        defer { if origin == generation { switchingTeam = false } }
        switchNotice = ""
        // A member finishing a task changes the team's revision, and a slow relay can deliver the
        // command late. The owner asked for the same thing either way, so retry once.
        for attempt in 0..<2 {
            var command = RemotePacket("switchTeam")
            command.engine = engine
            command.modelID = modelID
            command.teamModel = attempt == 0 ? state : (teamModel ?? state)
            do {
                let reply = try await request(command, expecting: "teamModel")
                guard reply.teamModel?.engine == engine, reply.teamModel?.modelID == modelID else {
                    throw ClientError("Mac 上的设置有变化，请查看当前模型。")
                }
                if let state = reply.teamModel { teamModel = state; teamStamp = max(teamStamp, reply.ts) }
                if origin == generation { switchNotice = reply.text ?? "已切换为 \(reply.teamModel?.label ?? "所选模型")" }
                return
            } catch {
                guard origin == generation else { return }
                let text = error.localizedDescription
                if attempt == 0, text.contains("团队设置已变化"), teamModel?.revision != state.revision { continue }
                // Older Macs refused anything sent more than 20 s earlier; a slow relay gets one fresh try.
                if attempt == 0, text.contains("已过期") || text.contains("已超过") { continue }
                switchError = error.localizedDescription
                return
            }
        }
    }

    func dismissQuestion(_ id: String) async throws {
        guard questions.contains(where: { $0.id == id }) else { return }
        let reply = try await request(.init("dismissAsk", ask: id), expecting: "dismissedAsk")
        guard reply.ask == id else { throw ClientError("跳过的问题不匹配，请刷新。") }
        questions.removeAll { $0.id == id }
    }

    @ObservationIgnored private var providerRequest: String?
    /// The Mac answered with the readings it had and is reading fresh ones.
    private(set) var providersRefreshing = false

    @discardableResult
    func loadProviders(manual: Bool) async throws -> RemotePacket {
        let id = UUID().uuidString
        providerRequest = id
        let reply = try await request(.init("providers", more: manual), expecting: "providers", id: id)
        applyProviders(reply)
        return reply
    }

    private func applyProviders(_ reply: RemotePacket) {
        providers = ToolBrand.sorted(reply.providers ?? [])
        providerStamp = Date()
        providersRefreshing = reply.more == true
        if reply.more != true { providerRequest = nil }
    }

    func request(_ input: RemotePacket, expecting type: String, id: String = UUID().uuidString) async throws -> RemotePacket {
        var message = input
        message.id = id
        let (stream, sink) = AsyncThrowingStream<RemotePacket, Error>.makeStream()
        pending[id] = sink
        defer { pending[id] = nil; deadlines.removeValue(forKey: id)?.cancel(); sink.finish() }
        resetDeadline(id)
        try await transmit(message)
        var frame = Data()
        var expected: Int?
        for try await packet in stream where packet.t == type {
            try Task.checkCancellation()
            guard type == "screen" else { return packet }
            guard deviceSnapshot?.desktopAccess == true, let bytes = packet.bytes, !bytes.isEmpty else {
                throw ClientError("已停止共享。")
            }
            if packet.total == nil, packet.n == nil, frame.isEmpty, bytes.count <= 34_000 { return packet }
            guard packet.viewerID == input.viewerID, packet.n == frame.count,
                  let total = packet.total, total > frame.count, total <= RemotePacket.screenLimit,
                  expected == nil || expected == total,
                  bytes.count == min(total - frame.count, RemotePacket.screenPartSize) else {
                throw ClientError("画面传输不完整，请重新连接。")
            }
            expected = total
            frame.append(bytes)
            if frame.count == total {
                var result = packet
                result.bytes = frame
                return result
            }
        }
        throw CancellationError()
    }

    func document(_ record: String, attachment: Int? = nil, kind: String = "document", page: Int? = nil, progress: @escaping (Double) -> Void = { _ in }) async throws -> Content {
        if kind == "media" { return try await transfer(record, attachment: attachment, kind: kind, page: page, progress: progress) }
        return try await exclusive { try await self.transfer(record, attachment: attachment, kind: kind, page: page, progress: progress) }
    }

    private func transfer(_ record: String, attachment: Int?, kind: String, page: Int?, progress: (Double) -> Void) async throws -> Content {
        let id = UUID().uuidString
        let (stream, sink) = AsyncThrowingStream<RemotePacket, Error>.makeStream()
        pending[id] = sink
        var complete = false
        let owner = mac?.id
        defer {
            pending[id] = nil
            deadlines.removeValue(forKey: id)?.cancel()
            sink.finish()
            if !complete && online && mac?.id == owner {
                Task { if self.mac?.id == owner { try? await self.transmit(.init("cancelDocument", id: id)) } }
            }
        }
        // An uncached paper may first need downloading on the Mac.
        resetDeadline(id, seconds: page == nil ? 25 : 90)
        var input = RemotePacket(kind, id: id, n: attachment, ev: record)
        input.paperPage = page
        try await transmit(input)
        var data = Data(), links: [String] = []
        var expected: Int?
        for try await packet in stream {
            try Task.checkCancellation()
            guard packet.t == "chunk", packet.n == data.count, let bytes = packet.bytes, let total = packet.total,
                  total >= 0, total <= RemotePacket.documentLimit, expected == nil || expected == total,
                  bytes.count == min(total - data.count, RemotePacket.chunkSize) else {
                throw ClientError("资料传输不完整，请重试。")
            }
            if expected == nil { expected = total; links = packet.attachments ?? [] }
            data.append(bytes)
            progress(Double(data.count) / Double(max(total, 1)))
            if data.count == total {
                complete = true
                let content = Content(data: data, name: packet.name, attachments: links, paperPages: packet.paperPages)
                if page == nil && kind == "document" && attachment == nil && data.count <= 2_000_000 { lastReport = (record, content) }
                return content
            }
        }
        throw CancellationError()
    }

    func send(_ text: String, to member: String, answer: String? = nil, route: String? = nil, media: [PhoneMedia] = []) async throws {
        var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.isEmpty && !media.isEmpty { body = media.allSatisfy(\.video) ? "请看这段视频。" : "请看附件。" }
        guard !body.isEmpty, body.count <= 4000 else { throw ClientError("每条消息请填写 1 到 4000 个字。") }
        guard media.count <= RemotePacket.maxAttachments else { throw ClientError("每条消息最多带 \(RemotePacket.maxAttachments) 个图片或视频。") }
        guard !switchingTeam else { throw ClientError("正在同步全员模型，请稍后发送。") }
        if answer == nil && route == nil {
            if drafts[member] == text { drafts[member] = nil }
            if !media.isEmpty { attachments[member] = nil }
        }
        let carried = route.flatMap { id in routes.first { $0.id == id }?.attachments } ?? []
        try await dispatch(id: UUID().uuidString, member: member, text: body, answer: answer, route: route,
                           media: media, uploaded: carried)
    }

    /// Send a failed message again. A copy the Mac may already hold keeps its id, so it never runs twice.
    func resend(_ id: String) async throws {
        guard let item = failed.first(where: { $0.id == id }) else { return }
        guard !switchingTeam else { throw ClientError("正在同步全员模型，请稍后发送。") }
        failed.removeAll { $0.id == id }
        try await dispatch(id: item.sameID ? item.id : UUID().uuidString, member: item.member, text: item.text,
                           answer: item.answer, route: item.route, media: item.media, uploaded: item.uploaded)
    }

    /// Put a failed message back in the composer to change it, or let it go.
    func discard(_ id: String, edit: Bool = false) {
        guard let item = failed.first(where: { $0.id == id }) else { return }
        failed.removeAll { $0.id == id }
        if edit && item.answer == nil {
            drafts[item.member] = item.text
            if !item.media.isEmpty { attachments[item.member] = item.media }
        }
    }

    @ObservationIgnored private var asks: [String: String] = [:]

    private func dispatch(id: String, member: String, text: String, answer: String?, route: String?,
                          media: [PhoneMedia] = [], uploaded: [String] = []) async throws {
        var task = RemotePacket(answer == nil ? "task" : "answer", id: id, member: member, text: text, ask: answer)
        sent[id] = Sent(member: member, text: text, start: Date(), answer: answer != nil, media: media)
        if let answer { asks[id] = answer }
        do {
            var ids = uploaded
            if !media.isEmpty {
                progress[id] = RemotePacket("upload", id: id, member: member)
                uploading[id] = 0
                defer { uploading[id] = nil }
                let total = max(1, media.reduce(0) { $0 + $1.data.count })
                var done = 0
                ids = []
                for item in media {
                    ids.append(try await upload(item) { sent in self.uploading[id] = Double(done + sent) / Double(total) })
                    done += item.data.count
                }
            }
            if !ids.isEmpty { task.attachments = ids }
            task.ts = (Date().timeIntervalSince1970 * 1000).rounded()
            progress[id] = task
            try await transmit(task)
        }
        catch RemoteFailure.signedOut { progress[id] = nil; sent[id] = nil; throw RemoteFailure.signedOut }
        catch {
            progress[id] = nil
            sent[id] = nil
            fail(.init(id: id, member: member, text: text, answer: answer, route: route,
                       reason: error.localizedDescription, media: media, uploaded: media.isEmpty ? uploaded : [], sameID: true))
            return
        }
        if let answer { questions.removeAll { $0.id == answer } }
        else if let route { routes.removeAll { $0.id == route } }
        watches[id]?.cancel()
        watches[id] = Task { [weak self] in
            do { try await Task.sleep(for: Self.unanswered) } catch { return }
            guard let self, let stage = self.progress[id]?.t, stage == "task" || stage == "answer" else { return }
            self.watches[id] = nil
            self.progress[id] = nil
            self.sent[id] = nil
            self.fail(.init(id: id, member: member, text: text, answer: answer, route: route,
                            reason: "Mac 一直没有接收，可能在休眠或网络断开。", media: media,
                            uploaded: media.isEmpty ? uploaded : [], sameID: true))
        }
    }

    /// Send one picture or video in relay-sized chunks and wait until the Mac has checked it whole.
    func upload(_ item: PhoneMedia, progress: (Int) -> Void) async throws -> String {
        let id = UUID().uuidString
        let (stream, sink) = AsyncThrowingStream<RemotePacket, Error>.makeStream()
        pending[id] = sink
        defer { pending[id] = nil; deadlines.removeValue(forKey: id)?.cancel(); sink.finish() }
        resetDeadline(id)
        let total = item.data.count
        var offset = 0
        while offset < total {
            try Task.checkCancellation()
            let end = min(total, offset + RemotePacket.chunkSize)
            var packet = RemotePacket("upload", id: id, name: item.name, n: offset)
            packet.bytes = item.data.subdata(in: offset..<end)
            packet.total = total
            try await transmit(packet)
            resetDeadline(id)
            offset = end
            progress(offset)
            if offset < total { try await Task.sleep(for: Self.uploadPace) }
        }
        for try await packet in stream where packet.t == "uploaded" { return id }
        throw CancellationError()
    }

    /// A picture or video from one conversation message. Fetches run one at a time, because the Mac
    /// keeps a single transfer per phone; recent ones stay in memory.
    func media(_ event: String, index: Int, progress: @escaping (Double) -> Void = { _ in }) async throws -> Content {
        let key = event + ":" + String(index)
        if let hit = mediaCache[key] { return hit }
        let previous = mediaTail
        let job = Task { () throws -> Content in
            _ = await previous?.value
            if let hit = self.mediaCache[key] { return hit }
            return try await self.document(event, attachment: index, kind: "media", progress: progress)
        }
        mediaTail = Task { _ = try? await job.value }
        let content = try await job.value
        if mediaCache[key] == nil {
            mediaCache[key] = content
            mediaOrder.append(key)
            while mediaOrder.count > 40 || mediaCache.values.reduce(0, { $0 + $1.data.count }) > 80_000_000, mediaOrder.count > 1 {
                mediaCache[mediaOrder.removeFirst()] = nil
            }
        }
        return content
    }

    private func fail(_ item: Failed) {
        failed.removeAll { $0.id == item.id }
        failed.append(item)
        if failed.count > 20 { failed.removeFirst(failed.count - 20) }
    }
}

/// The three coding tools, shown with their logos in a fixed order: Claude Code, Codex, Cursor.
enum ToolBrand {
    static let order = ["Claude Code", "Codex", "Cursor"]

    static func logo(_ engine: String?) -> String? {
        switch engine {
        case "Claude Code": "ToolClaude"
        case "Codex": "ToolCodex"
        case "Cursor": "ToolCursor"
        default: nil
        }
    }

    /// The tool's own name ("Claude Code"), not the Mac's runtime label ("Claude · Cage").
    static func title(_ provider: RemotePacket.Provider) -> String {
        order.contains(provider.id) ? provider.id : provider.name
    }

    static func sorted(_ providers: [RemotePacket.Provider]) -> [RemotePacket.Provider] {
        providers.enumerated().sorted { a, b in
            let x = order.firstIndex(of: a.element.id) ?? order.count, y = order.firstIndex(of: b.element.id) ?? order.count
            return x == y ? a.offset < b.offset : x < y
        }.map(\.element)
    }
}

import AppKit
import CryptoKit
import MyteamCore
import MyteamResearch
import Observation

/// 手机遥控的 Mac 端：登记这台 Mac、确认手机的连接申请、收任务交给员工、把回复发回手机。
/// 默认关闭，在「设置 → 账号」里开启。协议和加密见 MyteamCore/RemoteRelay.swift。
///
/// 手机能做这些事：看在岗员工名单、看群聊和每位员工的对话记录、给一位员工或群聊发一条文字任务、
/// 看任务进行中的步骤、回答员工停下来问用户的问题。其余需要在 Mac 上确认的事（选项目、分工、招人、装技能）
/// 一律不替用户决定，直接告诉手机「要回 Mac 上处理」。
@MainActor @Observable
final class RemoteControl {
    static let shared = RemoteControl()
    static let enabledKey = "myteam.remote.enabled"
    /// 超过这个时间才送到的任务不执行：Mac 睡了一夜醒来不该突然开始干昨天的活。
    static let freshness: TimeInterval = 600
    static let switchWindow: TimeInterval = 60
    static let expiredSwitch = "切换请求送到 Mac 时已超过 1 分钟，没有执行。"

    static let maxTask = 4000
    static let maxReply = 12000

    enum Status: Equatable {
        case off, signedOut, connecting, online
        case authorization(String)
        case retrying(String)
    }

    private(set) var status: Status = .off
    /// 同账号下的手机，含待确认和已配对的
    private(set) var phones: [RemoteDevice] = []
    private(set) var macKey: String?
    @ObservationIgnored private var viewers: [String:PhoneDesktop] = [:]
    private var displayGrants: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "myteam.phone.displays") ?? []) {
        didSet { UserDefaults.standard.set(Array(displayGrants), forKey: "myteam.phone.displays") }
    }

    func mayView(_ phone: RemoteDevice) -> Bool {
        phone.link == .approved && displayGrants.contains(phone.publicKey)
    }
    func allowDisplay(_ on: Bool, for phone: RemoteDevice) {
        guard phone.link == .approved else { return }
        if on { displayGrants.insert(phone.publicKey) }
        else {
            displayGrants.remove(phone.publicKey)
            viewers.removeValue(forKey: phone.id)?.stop()
        }
    }

    var enabled: Bool { UserDefaults.standard.bool(forKey: Self.enabledKey) }

    private struct Waiting {
        let phone: String; let task: String; let role: Role
        /// Set for a phone's 解读 request: the reply becomes this paper's reading.
        var paper: UUID? = nil
        var misses = 0; var sentSteps = ""
        var sentDraft = ""
        var drafts = 0
        var lastLive = Date.distantPast
    }
    /// Phones that asked for pushed pages and live reply text, which page each one is looking at,
    /// and a signature of the last page pushed to it.
    @ObservationIgnored private var streamers: Set<String> = []
    @ObservationIgnored private var viewing: [String: String] = [:]
    @ObservationIgnored private var pushed: [String: Int] = [:]
    /// How often a running task updates a live phone, and how many such updates one look may send in all.
    /// Keeps the Mac well inside the relay's 240 messages a minute while leaving room for replies and pages.
    static let livePace: TimeInterval = 0.9
    static let draftWhole = 1500

    @ObservationIgnored private weak var host: DemoStore?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var watcher: Task<Void, Never>?
    @ObservationIgnored private var asker: Task<Void, Never>?
    @ObservationIgnored private var sentAsks = ""
    @ObservationIgnored private var sentDevices: [String: [RemotePacket.Option]] = [:]
    @ObservationIgnored private var sentAccess: [String: Bool] = [:]
    @ObservationIgnored private var sentCapture: [String: Bool] = [:]
    @ObservationIgnored private var sentTeam: RemotePacket.TeamModel?
    @ObservationIgnored private var sentMembers: [RemotePacket.Member] = []
    @ObservationIgnored private var paperPeers: [String: PaperPeer] = [:]
    @ObservationIgnored private let paperBudget = PaperRelayBudget()
    @ObservationIgnored private var transfers: [String: (id: String, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var sentChange = ""
    @ObservationIgnored private var api: RemoteAPI?
    @ObservationIgnored private var key: P256.KeyAgreement.PrivateKey?
    var pairingAPI: RemoteAPI? { api }
    private(set) var selfID: String?
    @ObservationIgnored private var cursor = 0
    @ObservationIgnored private var waiting: [UUID: Waiting] = [:]
    @ObservationIgnored private var seenTasks: [String] = []
    @ObservationIgnored private var prompted: Set<String> = []
    /// Pictures and videos on their way from a phone, keyed by upload id, then finished files waiting for their task.
    private struct Upload { let phone: String; let name: String; let total: Int; var parts: [Int: Data]; var received: Int; let started: Date }
    @ObservationIgnored private var uploads: [String: Upload] = [:]
    @ObservationIgnored private var uploaded: [String: (phone: String, file: ChatFile, at: Date)] = [:]
    static let uploadBudget = 64 * 1024 * 1024

    func attach(_ store: DemoStore) {
        host = store
        if enabled { start() }
    }

    func setEnabled(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Self.enabledKey)
        if on { start() } else { Task { await turnOff() } }
    }

    func start() {
        guard enabled else { return }
        if case .authorization = status {
            loop?.cancel()
            loop = nil
        }
        guard loop == nil else { return }
        loop = Task { [weak self] in await self?.run() }
        asker?.cancel()
        asker = Task { [weak self] in
            // 员工的提问有变化（新问了、在 Mac 上答了）就把整份清单推给已配对的手机
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                await self?.syncAsks()
            }
        }
    }

    /// 停止收发，不动服务器上的登记（退出登录时服务器已经一并清掉）。
    func stop() {
        loop?.cancel(); loop = nil
        watcher?.cancel(); watcher = nil
        asker?.cancel(); asker = nil
        sentAsks = ""
        sentChange = ""
        sentTeam = nil
        sentDevices = [:]
        sentAccess = [:]
        sentCapture = [:]
        sentMembers = []
        streamers = []
        viewing = [:]
        pushed = [:]
        for transfer in transfers.values { transfer.task.cancel() }
        transfers.removeAll()
        for peer in paperPeers.values { peer.close() }
        paperPeers.removeAll()
        for viewer in viewers.values { viewer.stop() }
        viewers.removeAll()
        waiting = [:]
        api = nil; selfID = nil; key = nil; macKey = nil
        phones = []
        status = .off
    }

    /// 关闭遥控：撤销这台 Mac 的登记并换掉密钥，配对过的手机全部失效。
    private func turnOff() async {
        displayGrants.removeAll()
        var old = api
        stop()
        if old == nil, let token = try? await AccountSession.shared.token() {
            old = RemoteAPI(token: token)
        }
        guard !enabled else { return }
        do {
            try await AccountSession.shared.forgetPairing()
            macKey = nil
        } catch { status = .authorization(error.localizedDescription) }
        try? await old?.removeDevice()
    }

    func code(for phone: RemoteDevice) -> String? {
        macKey.flatMap { RemoteCrypto.confirmationCode(macKey: $0, phoneKey: phone.publicKey) }
    }

    func approve(_ phone: RemoteDevice) {
        Task { await change { try await $0.approve(phone.id) } }
    }

    /// 拒绝申请或解除配对
    func remove(_ phone: RemoteDevice) {
        Task { await change { try await $0.unlink(phone.id) } }
    }

    private func change(_ action: (RemoteAPI) async throws -> Void) async {
        guard let api else { return }
        do {
            try await action(api)
            adopt(try await api.devices())
        } catch { status = .retrying(error.localizedDescription) }
    }

    // MARK: - 连接

    private func run() async {
        defer { if !Task.isCancelled { loop = nil } }
        var delay = 2
        status = .connecting
        while !Task.isCancelled {
            let login: (String, P256.KeyAgreement.PrivateKey)?
            do { login = try await AccountSession.shared.remoteLogin() }
            catch {
                // An update or a locked keychain can temporarily prevent silent access.
                // Keep the pairing, never open a system prompt from this loop.
                if Task.isCancelled { return }
                status = .authorization(error.localizedDescription)
                try? await Task.sleep(for: .seconds(delay))
                delay = min(delay * 2, 60)
                continue
            }
            guard !Task.isCancelled else { return }
            guard let (token, key) = login else { status = .signedOut; return }
            do {
                let api = RemoteAPI(token: token)
                let publicKey = RemoteCrypto.publicKey(of: key)
                let id = try await api.register(name: "Mac（\(UsageReporter.deviceName)）", publicKey: publicKey)
                guard !Task.isCancelled else { return }
                (self.api, self.key, selfID, macKey, cursor) = (api, key, id, publicKey, 0)
                var wait = 0   // 第一次不挂起，马上拿到已有的申请和积压
                while !Task.isCancelled {
                    let result = try await api.poll(after: cursor, wait: wait)
                    try Task.checkCancellation()
                    status = .online
                    (delay, wait) = (2, 50)
                    adopt(result.devices)
                    // Each message runs on its own, in arrival order: a slow one (opening video, a
                    // dispatch, a large page) no longer holds up the switch or reply behind it.
                    for message in result.messages {
                        cursor = max(cursor, message.id)
                        Task { [weak self] in await self?.handle(message) }
                    }
                }
            } catch RemoteFailure.signedOut {
                status = .signedOut
                return
            } catch RemoteFailure.notRegistered {
                try? await Task.sleep(for: .seconds(1))   // 被踢掉或登记丢了：重新登记
            } catch is CancellationError {
                return
            } catch {
                if Task.isCancelled { return }
                status = .retrying(error.localizedDescription)
                try? await Task.sleep(for: .seconds(delay))
                delay = min(delay * 2, 60)
            }
        }
    }

    private func adopt(_ devices: [RemoteDevice]) {
        phones = devices.filter { !$0.isMac && $0.link != .none }
        let allowed = Set(phones.filter { $0.link == .approved }.map(\.publicKey))
        if !displayGrants.isSubset(of: allowed) { displayGrants.formIntersection(allowed) }
        for id in Array(viewers.keys) where !phones.contains(where: { $0.id == id && mayView($0) }) {
            viewers.removeValue(forKey: id)?.stop()
        }
        prompted.formIntersection(Set(phones.map(\.id)))
        for phone in phones where phone.link == .pending && !prompted.contains(phone.id) {
            prompted.insert(phone.id)
            ask(phone)
        }
    }

    /// 有手机申请连接时提醒一次。没有窗口可挂时不弹，申请留在「设置 → 账号」里等用户处理。
    private func ask(_ phone: RemoteDevice) {
        guard let code = code(for: phone), let window = NSApp.mainWindow ?? NSApp.windows.first(where: \.isVisible) else { return }
        let alert = NSAlert()
        alert.messageText = "允许这台手机遥控 Myteam？"
        alert.informativeText = """
        「\(phone.name.isEmpty ? "手机" : phone.name)」用你的账号登录后申请连接这台 Mac。

        确认码：\(code.prefix(3)) \(code.suffix(3))

        手机上会显示同一个数。两边一致再允许；不一致或不是你本人操作，请拒绝。
        允许后，手机可以查看群聊和员工对话、派任务、看进度并回答员工提问。
        """
        alert.addButton(withTitle: "拒绝")
        alert.addButton(withTitle: "允许")
        alert.addButton(withTitle: "稍后再说")
        NSApp.requestUserAttention(.informationalRequest)
        alert.beginSheetModal(for: window) { [weak self] response in
            Task { @MainActor in
                guard let self, let current = self.phones.first(where: { $0.id == phone.id && $0.link == .pending }),
                      current.publicKey == phone.publicKey else { return }
                if response == .alertSecondButtonReturn { self.approve(current) }
                else if response == .alertFirstButtonReturn { self.remove(current) }
            }
        }
    }

    @ObservationIgnored private var displayAsks: [String: Date] = [:]

    /// A phone asked to see this Mac's screen. One sheet at a time, at most every 30 seconds per phone.
    private func askDisplay(_ phone: RemoteDevice) -> Bool {
        guard let window = NSApp.mainWindow ?? NSApp.windows.first(where: \.isVisible) else { return false }
        if let last = displayAsks[phone.id], Date().timeIntervalSince(last) < 30 { return true }
        guard window.attachedSheet == nil else { return false }
        displayAsks[phone.id] = Date()
        let alert = NSAlert()
        alert.messageText = "允许「\(phone.name.isEmpty ? "手机" : phone.name)」查看这台 Mac 的屏幕？"
        alert.informativeText = """
        手机的「设备」页会显示 Mac 主屏幕的截图，不能操作 Mac。
        画面经端到端加密只发给这台手机。随时可在「设置 → Myteam 账号」关闭。
        """
        alert.addButton(withTitle: "允许")
        alert.addButton(withTitle: "不允许")
        NSApp.requestUserAttention(.informationalRequest)
        alert.beginSheetModal(for: window) { [weak self] response in
            Task { @MainActor in
                guard let self, response == .alertFirstButtonReturn,
                      let current = self.phones.first(where: { $0.id == phone.id && $0.link == .approved }),
                      current.publicKey == phone.publicKey else { return }
                self.allowDisplay(true, for: current)
                if !CGPreflightScreenCaptureAccess() { self.promptCapture() }
                await self.sendDevices(to: current)
            }
        }
        return true
    }

    /// macOS shows its own prompt the first time; System Settings opens as well so it is never a silent no-op.
    func promptCapture() {
        if !CGRequestScreenCaptureAccess(),
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - 收发

    private func session(with phoneID: String) -> (key: SymmetricKey, phone: String, me: String)? {
        guard let key, let selfID, let phone = phones.first(where: { $0.id == phoneID && $0.link == .approved }),
              let shared = try? RemoteCrypto.sharedKey(key, peer: phone.publicKey, macID: selfID, phoneID: phone.id) else { return nil }
        return (shared, phone.id, selfID)
    }

    @discardableResult
    private func send(_ packet: RemotePacket, to phoneID: String) async -> Bool {
        guard let api, let s = session(with: phoneID),
              let body = try? RemoteCrypto.seal(packet, key: s.key, from: s.me, to: s.phone) else { return false }
        do { try await api.send(body, to: s.phone); return true } catch { return false }
    }

    /// The latest page of the conversation a live phone is looking at, sent only when it differs from the last one.
    /// Saves the phone a request after every change, accepted task and reply.
    private func pushPage(to phone: String) async {
        guard streamers.contains(phone), let member = viewing[phone], let host else { return }
        let page = host.remoteHistory(member: member, before: nil)
        var mark = Hasher()
        mark.combine(member)
        for item in page.items { mark.combine(item.id); mark.combine(item.x.utf8.count); mark.combine(item.document) }
        let signature = mark.finalize()
        guard pushed[phone] != signature else { return }
        pushed[phone] = signature
        if !(await send(RemotePacket("page", member: member, items: page.items, more: page.more), to: phone)) { pushed[phone] = nil }
    }

    /// New conversation content: live phones get the page they are looking at, older phones a nudge to ask for it.
    private func noteChanges() async {
        guard let host else { return }
        let change = host.remoteChangeMark()
        guard change != sentChange else { return }
        let first = sentChange.isEmpty
        sentChange = change
        guard !first else { return }
        for phone in phones where phone.link == .approved && phone.online {
            if streamers.contains(phone.id) { await pushPage(to: phone.id) }
            else { await send(RemotePacket("changed"), to: phone.id) }
        }
    }

    /// 只认已配对手机发来、能用配对密钥解开的消息；其余一律丢弃。
    private func handle(_ message: RemoteInbound) async {
        guard let s = session(with: message.from),
              let packet = try? RemoteCrypto.open(message.body, key: s.key, from: s.phone, to: s.me) else { return }
        switch packet.t {
        case "hello":
            if packet.live == true { streamers.insert(s.phone) } else { streamers.remove(s.phone) }
            pushed[s.phone] = nil
            var roster = RemotePacket("roster", members: host?.remoteMembers() ?? [], name: "Myteam")
            roster.live = true
            // Three independent answers: send them side by side rather than one relay round trip after another.
            var team = RemotePacket("teamModel")
            let ready = host.map { $0.live && !$0.locked } ?? false
            if ready { team.teamModel = host?.teamModel }
            let asks = RemotePacket("asks", asks: host?.remoteAsks() ?? [])
            async let first: Bool = ready ? send(team, to: s.phone) : true
            async let second: Bool = send(roster, to: s.phone)
            async let third: Bool = send(asks, to: s.phone)
            _ = await (first, second, third)
        case "task", "retry":
            guard let id = packet.id, !id.isEmpty, id.count <= 64, !seenTasks.contains(id) else { return }
            seenTasks.append(id)
            if seenTasks.count > 500 { seenTasks.removeFirst(seenTasks.count - 500) }
            guard abs(Date().timeIntervalSince1970 - packet.ts / 1000) < Self.freshness else {
                await send(RemotePacket("error", id: id, text: "这条任务送到时已经过了 10 分钟，没有执行。Mac 现在在线，请重新发送。"), to: s.phone)
                return
            }
            do {
                guard let host else { throw ClientError("Myteam 还没准备好，请稍后再试。") }
                let text = packet.text ?? "", member = packet.member ?? ""
                if packet.t == "retry", member.isEmpty || packet.attachments != nil || packet.text != nil {
                    throw ClientError("请从原任务重试。")
                }
                let files = try phoneFiles(packet.attachments, from: s.phone)
                let earlier = host.remoteLatestUserEvent()
                func event() -> String? { host.remoteLatestUserEvent().flatMap { $0 == earlier ? nil : $0.uuidString } }
                let choice = try host.phoneChoice(packet)
                if member.isEmpty {
                    // 发到群聊：分工规则能定就直接分派，拿不准就请秘书推荐一位，等手机确认
                    switch try host.remoteDispatchGroup(text, choice: choice, files: files) {
                    case .started(let runs):
                        consume(packet.attachments)
                        var names: [String] = []
                        for run in runs {
                            waiting[run.id] = Waiting(phone: s.phone, task: id, role: run.assignment.role)
                            if !names.contains(run.assignment.role.title) { names.append(run.assignment.role.title) }
                        }
                        await send(RemotePacket("accepted", id: id, text: names.joined(separator: "、"), ev: event()), to: s.phone)
                        await pushPage(to: s.phone)
                        watch()
                    case .unsure(let reason):
                        let phone = s.phone
                        Task { [weak self] in
                            if let owner = await host.remoteSuggestOwner(for: text) {
                                var route = RemotePacket("route", id: id, member: owner.id, text: text, name: owner.title)
                                route.attachments = packet.attachments
                                await self?.send(route, to: phone)
                            } else {
                                await self?.send(RemotePacket("error", id: id, text: "没法确定交给谁：\(reason)\n请选一位员工再发。"), to: phone)
                            }
                        }
                    }
                    return
                }
                var studyContext: String?
                var readingPaper: UUID?
                if packet.t == "task", let name = packet.name, name.hasPrefix("study-") {
                    guard let mode = PaperStudy(rawValue:String(name.dropFirst(6))),
                          var paper = host.papers.first(where:{ "paper-" + $0.id.uuidString == packet.ev }),
                          mode != .guide || packet.paperPage != nil else {
                        throw ClientError("文献或阅读方式已变化，请刷新文献库。")
                    }
                    // A whole-paper request needs the original. Fetch an arXiv paper the Mac only links to.
                    if mode != .guide, paper.pdf == nil, paper.arxiv != nil {
                        let path = try await host.downloadPaper(paper)
                        paper.pdf = path
                    }
                    studyContext = try await mode.material(for:paper,page:packet.paperPage,imageOnly:!files.isEmpty)
                    if mode == .reading { readingPaper = paper.id }
                }
                let (role, runs) = try packet.t == "retry"
                    ? host.remoteRetry(packet.ev, member: member)
                    : host.remoteDispatch(text, to: member, choice: choice, files: files, studyContext: studyContext)
                consume(packet.attachments)
                for run in runs { waiting[run.id] = Waiting(phone: s.phone, task: id, role: role, paper: readingPaper) }
                await send(RemotePacket("accepted", id: id, member: role.id, text: role.title, ev: event()), to: s.phone)
                await pushPage(to: s.phone)
                watch()
            } catch {
                await send(RemotePacket("error", id: id, text: error.localizedDescription), to: s.phone)
            }
        case "switchTeam":
            guard let id = packet.id, UUID(uuidString: id) != nil, !seenTasks.contains(id), let host else { return }
            seenTasks.append(id)
            if seenTasks.count > 500 { seenTasks.removeFirst(seenTasks.count - 500) }
            do {
                guard host.live, !host.locked else {
                    throw ClientError(host.savingError.map { "Mac 当前不能保存：\($0)" } ?? "Mac 上的 Myteam 还没准备好，请稍后再试。")
                }
                // Same window as the phone's other requests. The revision check below already stops a
                // stale choice from overwriting a newer one, so a slow relay should not refuse it.
                guard abs(Date().timeIntervalSince1970 - packet.ts / 1000) < Self.switchWindow else {
                    throw ClientError(Self.expiredSwitch)
                }
                let reply = try await host.switchFromPhone(packet)
                await send(reply, to: s.phone)
            } catch {
                var reply = RemotePacket("documentError", id: id, text: error.localizedDescription)
                if host.live && !host.locked { reply.teamModel = host.teamModel }
                await send(reply, to: s.phone)
            }
        case "tokenUsage", "providers", "devices", "requestDisplay", "screen", "closeScreen", "video", "thumbnail":
            guard let id = packet.id, UUID(uuidString: id) != nil, let host,
                  let peer = phones.first(where: { $0.id == s.phone }), host.live, !host.locked,
                  abs(Date().timeIntervalSince1970 - packet.ts / 1000) < 60 else { return }
            switch packet.t {
            case "tokenUsage":
                await send(host.phoneTokenUsage(packet), to: s.phone)
            case "providers":
                let owner = s.phone
                // A live phone sees the readings the Mac already has at once; the fresh ones follow under the same id.
                if streamers.contains(owner), host.phoneProviders().contains(where: { !$0.options.isEmpty }) {
                    var early = RemotePacket("providers", id: id)
                    early.providers = host.phoneProviders()
                    early.teamModel = host.teamModel
                    early.more = true
                    if (try? JSONEncoder().encode(early).count) ?? 0 <= 45_000 { await send(early, to: owner) }
                }
                Task { [weak self] in
                    async let models: Void = host.models.refresh(force: packet.more == true)
                    if packet.more == true { await host.checkLogin(includePlans: true, force: true) }
                    else { await host.openAIStatus() }
                    await models
                    var reply = RemotePacket("providers", id: id)
                    reply.providers = host.phoneProviders()
                    if host.live && !host.locked { reply.teamModel = host.teamModel }
                    // Keep one response within the existing encrypted relay ceiling.
                    while (try? JSONEncoder().encode(reply).count) ?? 0 > 45_000,
                          let i = reply.providers?.indices.max(by: { reply.providers![$0].options.count < reply.providers![$1].options.count }),
                          !reply.providers![i].options.isEmpty {
                        reply.providers![i].options.removeLast()
                    }
                    await self?.send(reply, to: owner)
                }
            case "devices":
                await sendDevices(to: peer, id: id)
            case "requestDisplay":
                // The phone asks; only the person at the Mac grants it.
                let note: String
                if !mayView(peer) {
                    note = askDisplay(peer) ? "已在 Mac 上弹出确认，请在 Mac 上点「允许」。"
                        : "请在 Mac 上打开 Myteam，在「设置 → Myteam 账号」为这台手机打开「允许查看桌面」。"
                } else if !CGPreflightScreenCaptureAccess() {
                    promptCapture()
                    note = "已在 Mac 上打开屏幕录制设置。允许 Myteam 后，可能需要在 Mac 上重新打开 Myteam。"
                } else { note = "" }
                await sendDevices(to: peer, id: id, note: note)
            case "thumbnail":
                guard mayView(peer), let target = packet.ev,
                      let p = PhoneDesktop.profiles.first(where: { $0.id.uuidString == target }),
                      DesktopPairingFlow.isPaired(p) else { return }
                Task { [weak self, weak host] in
                    let result = await DesktopPairingFlow.card(p, keyPath: DesktopPairingFlow.keyURL(p).path)
                    guard let self, let host, host.live, !host.locked, self.mayView(peer),
                          DesktopPairingFlow.isPaired(p) else { return }
                    var reply = RemotePacket("thumbnail", id: id)
                    if case .image(let bytes) = result, let image = CIImage(data: bytes) {
                        reply.bytes = try? PhoneDesktop.compact(image)
                    }
                    await self.send(reply, to: peer.id)
                }
            case "video":
                guard mayView(peer), let target = packet.ev, let token = packet.viewerID,
                      UUID(uuidString: token) != nil, abs(Date().timeIntervalSince1970 - packet.ts / 1000) < 15 else { return }
                let viewer = viewers[peer.id] ?? PhoneDesktop()
                viewers[peer.id] = viewer
                // Opening the video channel can take a while; keep the messages behind it moving.
                Task { [weak self] in
                    guard let self else { return }
                    var reply = RemotePacket("video", id: id)
                    reply.viewerID = token
                    reply.videoOffer = try? await viewer.offer(target, viewerID: token) { [weak self, weak host, weak viewer] in
                        guard let self, let host, let viewer, self.viewers[peer.id] === viewer,
                              self.status == .online, host.live, !host.locked, viewer.viewerID == token else { return false }
                        return self.phones.contains { $0.id == peer.id && $0.publicKey == peer.publicKey && self.mayView($0) }
                    }
                    if self.mayView(peer), host.live, !host.locked { await self.send(reply, to: peer.id) }
                }
            case "screen":
                guard mayView(peer), let target = packet.ev else {
                    await send(RemotePacket("documentError", id: id, text: "请在 Mac 账号设置中允许这台手机查看桌面。"), to: peer.id)
                    return
                }
                let viewer = viewers[peer.id] ?? PhoneDesktop()
                viewers[peer.id] = viewer
                guard packet.viewerID.map({ UUID(uuidString: $0) != nil }) ?? true else { return }
                let hd = packet.highResolution == true
                viewer.request(target, viewerID: packet.viewerID, highResolution: hd, jpeg: packet.jpeg == true) { [weak self, weak viewer] data, error in
                    guard let self, self.mayView(peer), host.live, !host.locked else { return }
                    var reply = RemotePacket(data == nil ? "documentError" : "screen", id: id, text: error)
                    reply.previewOnly = viewer?.previewOnly
                    if hd, let data, let viewer {
                        reply.total = data.count
                        reply.viewerID = packet.viewerID
                        do {
                            for offset in stride(from: 0, to: data.count, by: RemotePacket.screenPartSize) {
                                guard !Task.isCancelled, self.viewers[peer.id] === viewer, self.mayView(peer),
                                      host.live, !host.locked, let api = self.api, let link = self.session(with: peer.id) else { return }
                                let end = min(offset + RemotePacket.screenPartSize, data.count)
                                reply.n = offset
                                reply.bytes = data.subdata(in: offset..<end)
                                let body = try RemoteCrypto.seal(reply, key: link.key, from: link.me, to: link.phone)
                                let start = ContinuousClock.now
                                try await api.send(body, to: peer.id)
                                // Leave room in the relay's 240 messages/minute budget for chat.
                                if end < data.count { try await Task.sleep(until: start + .milliseconds(320), clock: .continuous) }
                            }
                        } catch {
                            if !Task.isCancelled, self.mayView(peer) {
                                await self.send(RemotePacket("documentError", id: id, text: "桌面传输中断，请重新连接。"), to: peer.id)
                            }
                        }
                        return
                    }
                    reply.bytes = data
                    await self.send(reply, to: peer.id)
                }
            default:
                if viewers[peer.id]?.viewerID == packet.viewerID { viewers.removeValue(forKey: peer.id)?.stop() }
            }
        case "upload":
            receiveUpload(packet, from: s.phone)
        case "translateText":
            // One paragraph from the phone's PDF reader. System translation only: no AI, no quota.
            guard let id = packet.id, UUID(uuidString: id) != nil, let text = packet.text,
                  abs(Date().timeIntervalSince1970 - packet.ts / 1000) < Self.freshness else { return }
            let phone = s.phone
            Task { [weak self] in
                var reply = RemotePacket("translatedText", id: id)
                do { reply.text = try await SystemTranslation.chinese(text) }
                catch { reply = RemotePacket("error", id: id, text: error.localizedDescription) }
                await self?.send(reply, to: phone)
            }
        case "translatePaper", "translationStatus":
            guard let id = packet.id, UUID(uuidString:id) != nil, let host, host.canEditTeam,
                  abs(Date().timeIntervalSince1970 - packet.ts / 1000) < Self.freshness,
                  let record = packet.ev else { return }
            var response = RemotePacket("translation", id:id, name:"error", ev:record)
            do {
                guard let paper = host.papers.first(where:{ "paper-" + $0.id.uuidString == record }) else {
                    throw ClientError("请在 Mac 文献库重新下载原件。")
                }
                let manager = host.paperTranslations
                if packet.t == "translatePaper" {
                    guard !seenTasks.contains(id) else { return }
                    // Old Macs reject the prefixed name, so a light request cannot run on the default model.
                    let name = packet.name ?? ""
                    let light = name.hasPrefix("light/")
                    guard let engine = Engine(rawValue:light ? String(name.dropFirst(6)) : name) else {
                        throw ClientError("请选择翻译工具。")
                    }
                    seenTasks.append(id)
                    if seenTasks.count > 500 { seenTasks.removeFirst() }
                    if paper.pdf.map({ FileManager.default.fileExists(atPath:$0) }) != true {
                        _ = try await host.downloadPaper(paper)
                    }
                    guard let current = host.papers.first(where:{$0.id == paper.id}), session(with:s.phone) != nil else {
                        throw ClientError("文献或设备已变更。")
                    }
                    try manager.start(current,host:host,engine:engine,light:light,first:max(0,min(packet.paperPage ?? 0,100000)))
                } else if manager.states[paper.id]?.running != true {
                    await manager.inspect(paper,host:host)
                }
                if let state = manager.states[paper.id] {
                    response.name = state.running ? "running" : state.chinese != nil ? "ready" : "error"
                    response.text = String(state.message.prefix(240))
                } else { response.text = "暂无译本，请选择 AI 开始翻译。" }
            } catch { response.text = String(error.localizedDescription.prefix(240)) }
            await send(response,to:s.phone)
        case "paperAnswer":
            guard let id = packet.id, transfers[s.phone]?.id == id, let peer = paperPeers[s.phone],
                  peer.answer == nil, let answer = packet.text, answer.utf8.count <= 16384 else { return }
            peer.answer = answer
        case "library", "document", "cancelDocument", "media":
            guard let id = packet.id, UUID(uuidString: id) != nil, let host,
                  abs(Date().timeIntervalSince1970 - packet.ts / 1000) < Self.freshness else { return }
            let phone = s.phone
            if packet.t == "cancelDocument" {
                for slot in [phone, phone + ":media"] where transfers[slot]?.id == id {
                    transfers[slot]?.task.cancel()
                }
            } else if packet.t == "library" {
                do {
                    if packet.name == "reading" {
                        // One packet when it fits. A longer note asks the phone to use the document transfer.
                        guard host.live, !host.locked else { throw ClientError("请在 Mac 解锁 Myteam。") }
                        guard let record = packet.ev,
                              let paper = host.papers.first(where: { "paper-" + $0.id.uuidString == record }),
                              !paper.reading.isEmpty else { throw ClientError("这篇论文还没有解读，请刷新文献库。") }
                        var reply = RemotePacket("reading", id: id, text: paper.reading, ev: record)
                        if (try? JSONEncoder().encode(reply).count) ?? .max > 40_000 { reply.text = nil; reply.more = true }
                        await send(reply, to: phone)
                        return
                    }
                    if packet.name == "papers" && packet.before == nil && host.has(ResearchPlugin.id) { host.updatePaperCatalog() }
                    var reply = try host.remoteCatalog(query: packet.text ?? "", after: packet.before, literature: packet.name == "papers")
                    reply.id = id
                    await send(reply, to: phone)
                } catch {
                    await send(RemotePacket("documentError", id: id, text: error.localizedDescription), to: phone)
                }
            } else if let record = packet.ev {
                let media = packet.t == "media"
                // Transcript thumbnails may still arrive while the paper sheet is open.
                let slot = media ? phone + ":media" : phone
                transfers[slot]?.task.cancel()
                transfers[slot] = (id, Task { [weak self] in
                    guard let self else { return }
                    defer { if self.transfers[slot]?.id == id { self.transfers[slot] = nil } }
                    do {
                        let doc = media ? try await host.remoteMedia(record, index: packet.n ?? 0)
                            : try await host.remoteDocument(record, attachment: packet.n, page: packet.paperPage,
                                                            largePaper: packet.name == "paper-v3" && packet.n == nil)
                        try Task.checkCancellation()
                        if !media, record.hasPrefix("paper-"), packet.name == "paper-v2" || packet.name == "paper-v3",
                           packet.paperPage == nil, packet.n == nil {
                            try await self.sendPaper(doc, id: id, to: phone, direct: packet.live == true)
                        } else {
                            try await self.transfer(doc, id: id, to: phone)
                        }
                    } catch {
                        if !Task.isCancelled {
                            await self.send(RemotePacket("documentError", id: id, text: error.localizedDescription), to: phone)
                        }
                    }
                })
            }
        case "history":
            let member = packet.member ?? ""
            if packet.before == nil {
                viewing[s.phone] = member
                pushed[s.phone] = nil
            }
            let page = host?.remoteHistory(member: member, before: packet.before) ?? (items: [], more: false)
            await send(RemotePacket("page", member: member, items: page.items, before: packet.before, more: page.more), to: s.phone)
        case "dismissAsk":
            guard let id = packet.id, UUID(uuidString: id) != nil, let ask = packet.ask, let host else { return }
            do {
                guard abs(Date().timeIntervalSince1970 - packet.ts / 1000) < Self.freshness else {
                    throw ClientError("请求已过期，请重新跳过。")
                }
                try await host.remoteDismiss(ask)
                await send(RemotePacket("dismissedAsk", id: id, ask: ask), to: s.phone)
            } catch {
                await send(RemotePacket("documentError", id: id, text: error.localizedDescription), to: s.phone)
            }
            await send(RemotePacket("asks", asks: host.remoteAsks()), to: s.phone)
            await syncAsks()
        case "answer":
            guard let id = packet.id, !id.isEmpty, id.count <= 64, !seenTasks.contains(id) else { return }
            seenTasks.append(id)
            guard abs(Date().timeIntervalSince1970 - packet.ts / 1000) < Self.freshness else {
                await send(RemotePacket("error", id: id, text: "这条回答送到时已经过了 10 分钟，没有交给员工。请重新回答。"), to: s.phone)
                return
            }
            do {
                guard let host else { throw ClientError("Myteam 还没准备好，请稍后再试。") }
                let earlier = host.remoteLatestUserEvent()
                let (role, runs) = try host.remoteAnswer(packet.ask ?? "", with: packet.text ?? "", choice: host.phoneChoice(packet))
                for run in runs { waiting[run.id] = Waiting(phone: s.phone, task: id, role: role) }
                let event = host.remoteLatestUserEvent().flatMap { $0 == earlier ? nil : $0.uuidString }
                await send(RemotePacket("accepted", id: id, member: role.id, text: role.title, ev: event), to: s.phone)
                if runs.isEmpty { await send(RemotePacket("reply", id: id, member: role.id, text: "已记下你的回答。"), to: s.phone) }
                await pushPage(to: s.phone)
                await syncAsks()
                watch()
            } catch {
                await send(RemotePacket("error", id: id, text: error.localizedDescription), to: s.phone)
            }
        default:
            return
        }
    }

    /// Collect one chunk of a phone's picture or video. Chunks may arrive in any order; the file is checked once whole.
    private func receiveUpload(_ packet: RemotePacket, from phone: String) {
        let now = Date()
        uploads = uploads.filter { now.timeIntervalSince($0.value.started) < 1800 }
        uploaded = uploaded.filter { now.timeIntervalSince($0.value.at) < 1800 }
        guard let id = packet.id, UUID(uuidString: id) != nil, let total = packet.total, let offset = packet.n,
              let bytes = packet.bytes, let raw = packet.name else { return }
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        func refuse(_ text: String) {
            uploads[id] = nil
            Task { [weak self] in await self?.send(RemotePacket("documentError", id: id, text: text), to: phone) }
        }
        if let done = uploaded[id] {
            if done.phone == phone, offset + bytes.count == total {
                Task { [weak self] in await self?.send(RemotePacket("uploaded", id: id), to: phone) }
            }
            return
        }
        guard (1...RemotePacket.videoUploadLimit).contains(total), offset >= 0, offset % RemotePacket.chunkSize == 0,
              offset < total, bytes.count == min(total - offset, RemotePacket.chunkSize),
              !name.isEmpty, name.count <= 120 else { return refuse("附件分片不完整，请重新发送。") }
        var item = uploads[id] ?? Upload(phone: phone, name: name, total: total, parts: [:], received: 0, started: now)
        guard item.phone == phone, item.total == total, item.name == name else { return refuse("附件分片不一致，请重新发送。") }
        if uploads[id] == nil {
            let held = uploads.values.filter { $0.phone == phone }.reduce(0) { $0 + $1.total }
                + uploaded.values.filter { $0.phone == phone }.reduce(0) { $0 + $1.file.ref.size }
            guard held + total <= Self.uploadBudget else { return refuse("Mac 上待处理的附件太多，请稍后再发。") }
        }
        if item.parts[offset] == nil {
            item.parts[offset] = bytes
            item.received += bytes.count
        }
        guard item.received == total else { uploads[id] = item; return }
        uploads[id] = nil
        var data = Data(capacity: total)
        for key in item.parts.keys.sorted() { data.append(item.parts[key]!) }
        do {
            let file = try ChatFile(name: name, data: data)
            guard file.ref.visual else { throw ClientError("手机只能发送图片和视频。") }
            uploaded[id] = (phone, file, now)
            Task { [weak self] in await self?.send(RemotePacket("uploaded", id: id), to: phone) }
        } catch { refuse(error.localizedDescription) }
    }

    private func phoneFiles(_ ids: [String]?, from phone: String) throws -> [ChatFile] {
        let ids = ids ?? []
        guard ids.count <= RemotePacket.maxAttachments else { throw ClientError("每条消息最多带 \(RemotePacket.maxAttachments) 个附件。") }
        return try ids.map { id in
            guard let item = uploaded[id], item.phone == phone else { throw ClientError("附件没有完整送到 Mac，请重新发送。") }
            return item.file
        }
    }

    private func consume(_ ids: [String]?) {
        for id in ids ?? [] { uploaded[id] = nil }
    }

    private func sendPaper(_ doc: RemoteDocument, id: String, to phone: String, direct: Bool) async throws {
        guard let api, let s = session(with: phone) else { return }
        let pairedKey = phones.first { $0.id == phone }?.publicKey
        func allowed() -> Bool {
            !Task.isCancelled && transfers[phone]?.id == id && host?.live == true && host?.locked == false
                && phones.contains { $0.id == phone && $0.link == .approved && $0.publicKey == pairedKey }
        }
        let peer = direct ? PaperPeer() : nil
        paperPeers[phone] = peer
        defer {
            peer?.close()
            if paperPeers[phone] === peer { paperPeers[phone] = nil }
        }
        let offer = (try? await peer?.offer(addresses: PhoneVideoHost.addresses())) ?? ""
        guard allowed() else { throw CancellationError() }
        var header = RemotePacket("paperStart", id: id, text: offer, name: doc.filename)
        header.total = doc.data.count
        header.before = Data(SHA256.hash(data: doc.data)).base64EncodedString()
        guard await send(header, to: phone) else { throw ClientError("文献传输未能启动，请重试。") }
        if let peer, !offer.isEmpty, (try? await peer.transmit(doc.data, allowed: allowed)) == true { return }
        peer?.close()
        // The relay transports opaque strings. Encrypt raw bytes before the only
        // base64 layer. Offsets let Android assemble parallel responses in any order.
        try await withThrowingTaskGroup(of: Void.self) { group in
            var active = 0
            for offset in stride(from: 0, to: doc.data.count, by: 48000) {
                if active == 4 { try await group.next(); active -= 1 }
                try await paperBudget.acquire()
                guard allowed() else { throw CancellationError() }
                let end = min(offset + 48000, doc.data.count)
                var frame = Data([1])
                frame.append(contentsOf: id.utf8)
                withUnsafeBytes(of: UInt32(offset).bigEndian) { frame.append(contentsOf: $0) }
                frame.append(doc.data.subdata(in: offset..<end))
                let aad = Data("\(s.me)>\(phone)".utf8)
                let sealed = try AES.GCM.seal(frame, using: s.key, authenticating: aad)
                guard let body = sealed.combined?.base64EncodedString() else { throw ClientError("加密失败。") }
                group.addTask { try Task.checkCancellation(); try await api.send(body, to: phone) }
                active += 1
            }
            try await group.waitForAll()
        }
    }

    // Keep long transfers off the poll loop. Leave relay capacity for chat and decisions.
    private func transfer(_ doc: RemoteDocument, id: String, to phone: String) async throws {
        var offset = 0
        repeat {
            try Task.checkCancellation()
            guard let api, let s = session(with: phone), let host, host.live, !host.locked else { return }
            let end = min(doc.data.count, offset + RemotePacket.chunkSize)
            var packet = RemotePacket("chunk", id: id, name: doc.filename, n: offset)
            packet.bytes = doc.data.subdata(in: offset..<end)
            packet.total = doc.data.count
            packet.paperPages = doc.paperPages
            if offset == 0 { packet.attachments = doc.attachments }
            let body = try RemoteCrypto.seal(packet, key: s.key, from: s.me, to: s.phone)
            try await api.send(body, to: s.phone)
            offset = end
            if offset < doc.data.count && offset >= RemotePacket.chunkSize * 10 {
                try await Task.sleep(for: .milliseconds(300))
            }
        } while offset < doc.data.count
    }

    private func sendDevices(to peer: RemoteDevice, id: String? = nil, note: String = "") async {
        let devices = PhoneDesktop.list()
        let allowed = mayView(peer)
        let capture = allowed && CGPreflightScreenCaptureAccess()
        guard id != nil || devices != sentDevices[peer.id] || allowed != sentAccess[peer.id] || capture != sentCapture[peer.id] else { return }
        sentDevices[peer.id] = devices
        sentAccess[peer.id] = allowed
        sentCapture[peer.id] = capture
        var reply = RemotePacket("devices", id: id, text: note.isEmpty ? nil : note)
        reply.desktops = devices
        reply.desktopAccess = allowed
        reply.screenPermission = capture
        reply.supportsVideo = allowed
        await send(reply, to: peer.id)
    }

    private func syncAsks() async {
        guard status == .online, let host else { return }
        // 对话有新内容时提醒在线的手机重新取一页（在 Mac 上发的消息、别的任务的回复，手机也能看到）
        if host.live && !host.locked {
            for peer in phones where peer.online && peer.link == .approved && sentDevices[peer.id] != nil {
                await sendDevices(to: peer)
            }
        } else {
            for viewer in viewers.values { viewer.stop() }
            viewers.removeAll()
        }
        if host.live, !host.locked, host.teamModel != sentTeam {
            sentTeam = host.teamModel
            var update = RemotePacket("teamModel")
            update.teamModel = sentTeam
            for phone in phones where phone.link == .approved && phone.online { await send(update, to: phone.id) }
        }
        let members = host.remoteMembers()
        if members != sentMembers {
            sentMembers = members
            for phone in phones where phone.link == .approved && phone.online {
                await send(RemotePacket("roster", members: members, name: "Myteam"), to: phone.id)
            }
        }
        await noteChanges()
        let asks = host.remoteAsks()
        let mark = asks.map(\.id).joined(separator: ",")
        guard mark != sentAsks else { return }
        sentAsks = mark
        for phone in phones where phone.link == .approved {
            await send(RemotePacket("asks", asks: asks), to: phone.id)
        }
    }

    private static func kind(_ kind: AgentStep.Kind) -> String {
        switch kind {
        case .say, .draft: "say"
        case .read: "read"
        case .search: "search"
        case .edit: "edit"
        case .run: "run"
        case .tool: "tool"
        }
    }

    /// 有任务在等回复时每 0.5 秒看一次；都回完就停。
    private func watch() {
        guard watcher == nil else { return }
        watcher = Task { [weak self] in
            while let self, !Task.isCancelled, !self.waiting.isEmpty {
                try? await Task.sleep(for: .milliseconds(500))
                await self.collect()
            }
            self?.watcher = nil
        }
    }

    private func collect() async {
        guard let host else { return }
        var budget = 1
        var answered: Set<String> = []
        for (run, item) in waiting.sorted(by: { $0.value.lastLive < $1.value.lastLive }) {
            if let text = host.remoteReply(to: run) {
                waiting[run] = nil
                let body = text.count > Self.maxReply ? String(text.prefix(Self.maxReply)) + "\n\n（回复太长，后面的部分请回 Mac 上看。）" : text
                // n 是这条任务还有几位员工没回复：群聊里一句话可能分给了几个人
                let left = waiting.values.filter { $0.task == item.task }.count
                var reply = RemotePacket("reply", id: item.task, member: item.role.id, text: body, n: left)
                // A 解读 is saved first, so the phone can fetch the whole text at once. ev says it was saved.
                if let paper = item.paper, host.savePaperReading(paper, text: text, by: item.role) {
                    reply.ev = "paper-" + paper.uuidString
                    reply.text = String(text.prefix(600))
                }
                await send(reply, to: item.phone)
                answered.insert(item.phone)
                continue
            }
            // 进行中的步骤只发给在线的手机：离线时攒着没有意义，还会占掉回复的位置
            let online = phones.first(where: { $0.id == item.phone })?.online == true
            let steps = host.remoteSteps(of: item.role)
            let mark = "\(steps.count)|\(steps.last?.text.prefix(60) ?? "")"
            let stepsChanged = !steps.isEmpty && mark != item.sentSteps
            let live = streamers.contains(item.phone)
            var draft = live ? host.drafts[item.role] ?? "" : ""
            if draft.count > Self.maxReply { draft = String(draft.prefix(Self.maxReply)) + "…" }
            let draftChanged = live && draft != item.sentDraft
            if online && (stepsChanged || draftChanged) && (!live || (budget > 0 && Date().timeIntervalSince(item.lastLive) >= Self.livePace)) {
                let recent = steps.suffix(6).map { RemotePacket.Step(k: Self.kind($0.kind), x: String($0.text.prefix(240))) }
                var packet = RemotePacket("steps", id: item.task, member: item.role.id, steps: stepsChanged || !live ? recent : nil, n: steps.count)
                if draftChanged {
                    // Only what is new, with the whole text now and then and whenever the start changed.
                    let whole = item.sentDraft.isEmpty || draft.utf16.count <= Self.draftWhole || item.drafts % 10 == 9 || !draft.hasPrefix(item.sentDraft)
                    packet.draftAt = whole ? 0 : item.sentDraft.utf16.count
                    packet.draft = whole ? draft : String(draft.dropFirst(item.sentDraft.count))
                }
                if live { budget -= 1; waiting[run]?.lastLive = Date() }
                if await send(packet, to: item.phone) {
                    if stepsChanged { waiting[run]?.sentSteps = mark }
                    if draftChanged { waiting[run]?.sentDraft = draft; waiting[run]?.drafts += 1 }
                }
            }
            if host.remoteFinished(run, by: item.role) {
                // 结束和写回复不是同一步，多等几轮（约 3 秒）再下结论
                if item.misses >= 6 {
                    waiting[run] = nil
                    await send(RemotePacket("error", id: item.task, member: item.role.id, text: "任务已经结束，但没有留下回复，可能在 Mac 上被停止了。"), to: item.phone)
                } else { waiting[run]?.misses += 1 }
            }
        }
        // A reply is already in the conversation: show it now rather than at the next change check.
        for phone in answered { await pushPage(to: phone) }
        await noteChanges()
    }
}

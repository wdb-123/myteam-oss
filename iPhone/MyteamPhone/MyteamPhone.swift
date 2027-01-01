import SwiftUI
import AVFoundation
import VisionKit

@main
struct MyteamPhone: App {
    init() {
        OfficeReader.clearInterruptedPreviews()
        #if DEBUG
        try? FileManager.default.removeItem(at: Self.sampleURL)
        _ = PhoneBench.launch
        #endif
    }
    #if DEBUG
    // Xcode-only visual check. This branch renders only an isolated fixture.
    @State private var showFigureSample = ProcessInfo.processInfo.environment["MYTEAM_CHECK_FIGURES"] == "1"
    static let sample = RemotePacket.Item(id: "fixture-diagram", r: "report", x: """
        ### 二、三者的关系

        ```text
        筹资（找钱） → 投资（买能力） → 经营（赚钱）
             ↑                                  │
             └──── 赚到的钱还债、分红、再投资 ←──┘
        ```

        一句话：**拿钱、花钱买能力、用能力赚钱，再循环。**

        ### 三、三张表的关系

        ```text
        利润表：本月利润
              │ 利润计入"所有者权益"
              ▼
        资产负债表：资产 = 负债 + 权益
              ▲
              │ 期末现金 = 资产负债表上的"货币资金"
        现金流量表：本月现金增减
        ```
        """)
    /// Xcode-only reader check: MYTEAM_CHECK_READER is a PDF path; it opens in the reader without a Mac.
    static let readerSample: SavedPaper? = {
        guard let path = ProcessInfo.processInfo.environment["MYTEAM_CHECK_READER"],
              let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
        try? PaperShelf.write(data, "check.pdf")
        return SavedPaper(id: "paper-check", title: (path as NSString).lastPathComponent, file: "check.pdf", size: data.count, saved: Date())
    }()
    /// Xcode-only library check with made-up rows; nothing is sent anywhere.
    static func fillLibrary(_ model: PhoneModel) {
        func row(_ n: Int, _ title: String, _ topic: String, reading: Int? = nil) -> RemotePacket.Item {
            var item = RemotePacket.Item(id: "paper-check-\(n)", r: "阅读 PDF", who: "arXiv 2612.4\(n)000", x: title)
            item.paperTopic = topic
            item.paperAuthor = "作者 \(n) 等"
            item.paperReading = reading
            return item
        }
        model.paperCatalog = [row(1, "World Models for Robot Manipulation", "具身智能", reading: 5200),
                              row(2, "Vision-Language-Action Policies at Scale", "具身智能"),
                              row(3, "Proton Exchange Membrane Stack Assembly", "燃料电池", reading: 3100),
                              row(4, "Diffusion Policy with $\\pi_{0.5}$ Priors", "具身智能")]
        model.readingSizes = ["paper-check-1": 5200, "paper-check-3": 3100]
        model.savedReadings = ["paper-check-1", "paper-check-3"]
        if let paper = readerSample { model.shelf = [paper] }
        model.downloads["paper-check-2"] = PaperDownload(row: model.paperCatalog[1], fraction: 0.42, started: true)
    }
    static var sampleURL: URL { FileManager.default.temporaryDirectory.appendingPathComponent("myteam-figures.png") }
    #endif

    @State private var model = PhoneModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if ProcessInfo.processInfo.environment["MYTEAM_CHECK_LIBRARY"] == "1" {
                LibraryView().environment(model).foregroundStyle(Color.ink).background(Color.paper.ignoresSafeArea())
                    .onAppear { Self.fillLibrary(model) }
            } else if let paper = Self.readerSample {
                PaperReaderView(paper: paper, readingAvailable: false, close: {}, showReading: {})
                    .environment(model).foregroundStyle(Color.ink).background(Color.paper.ignoresSafeArea())
            } else if showFigureSample {
                Transcript(model: model, report: Self.sample)
                    .background(Color.paper.ignoresSafeArea())
                    .task {
                        try? await Task.sleep(for: .seconds(16))
                        try? FileManager.default.removeItem(at: Self.sampleURL)
                        showFigureSample = false
                    }
            } else { workspace }
            #else
            workspace
            #endif
        }
    }

    private var workspace: some View {
            NavigationStack {
                Group {
                    if !model.signedIn { SignIn() }
                    else if model.paired { Chat() }
                    else { Connections() }
                }
                .toolbar {
                    if model.signedIn && !model.paired {
                        ToolbarItem(placement: .topBarTrailing) { AccountMenu() }
                    }
                }
                .background(Color.paper.ignoresSafeArea())
                .safeAreaInset(edge: .top, spacing: 0) {
                    if model.retrying && model.signedIn {
                        Button("连接中断，正在重试 · 立即重连") { model.restart() }.font(.footnote).padding(8)
                    }
                    if !model.notice.isEmpty {
                        HStack {
                            Text(model.notice).font(.callout)
                            Spacer()
                            Button("关闭", systemImage: "xmark") { model.notice = "" }.labelStyle(.iconOnly)
                        }.padding().background(Color.orange.opacity(0.16))
                    }
                }
            }
            .preferredColorScheme(.light)
            .foregroundStyle(Color.ink)
            .environment(model)
            .tint(Color.blueInk)
            .task(id: "\(model.generation)-\(phase == .active)") {
                if phase == .active { await model.listen() } else { model.pause() }
            }
            .overlay { if phase == .background { Color.paper.ignoresSafeArea() } }
            #if DEBUG
            .task { if ProcessInfo.processInfo.environment["MYTEAM_PHONE_BENCH"] == "1" { await PhoneBench.run(model) } }
            .onAppear { if ProcessInfo.processInfo.environment["MYTEAM_DEMO"] == "1" { model.fillDemo(); Self.fillLibrary(model) } }
            #endif
    }
}

extension Color {
    // Same values as MyteamApp/Presentation/Shell/Theme.swift.
    static let paper = Color(red: 0.995, green: 0.978, blue: 0.935)
    static let page = Color(red: 0.999, green: 0.991, blue: 0.964)
    static let rule = Color(red: 0.67, green: 0.55, blue: 0.41)
    static let tan = Color(red: 0.94, green: 0.88, blue: 0.77)
    static let ink = Color(red: 0.19, green: 0.16, blue: 0.13)
    static let fine = Color(red: 0.39, green: 0.33, blue: 0.27)
    static let blueInk = Color(red: 0.12, green: 0.35, blue: 0.78)
}

struct Primary: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline).frame(maxWidth: .infinity).padding(.vertical, 15)
            .foregroundStyle(Color.paper).background(Color.ink, in: RoundedRectangle(cornerRadius: 16))
            .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
    }
}

private struct ScanMac: View {
    @Environment(PhoneModel.self) private var model
    @State private var scanning = false
    let scanned: (String) -> Void

    var body: some View {
        Button {
            Task {
                guard DataScannerViewController.isSupported,
                      await AVCaptureDevice.requestAccess(for: .video),
                      DataScannerViewController.isAvailable else {
                    model.notice = "相机不可用，请改用配对码或从列表选择 Mac。"
                    return
                }
                scanning = true
            }
        } label: { Label("扫码连接 Mac", systemImage: "qrcode.viewfinder") }
        .buttonStyle(Primary()).disabled(model.busy)
        .sheet(isPresented: $scanning) {
            ZStack(alignment: .top) {
                Scanner { result in
                    scanning = false
                    if let result { scanned(result) }
                    else { model.notice = "相机暂时不可用，请改用配对码或从列表选择 Mac。" }
                }.ignoresSafeArea()
                HStack {
                    Text("扫描 Myteam 配对码").bold()
                    Spacer()
                    Button("取消") { scanning = false }
                }.padding().background(.regularMaterial)
            }
        }
    }
}

private struct SignIn: View {
    @State private var pairing = ""
    @State private var emailEnabled = false
    @Environment(PhoneModel.self) private var model
    @State private var email = ""
    @State private var code = ""
    @State private var retry = Date.distantPast
    @FocusState private var enteringCode: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Image("Brand").resizable().frame(width: 86, height: 86).padding(.leading, -6)
                Text("Myteam").font(.system(size: 38, weight: .bold, design: .rounded))
                Text("随时接上 Mac 里的工作").font(.title3.bold())
                Text("打开 Mac 上的 Myteam → 设置 → Myteam 账号 → 配对 iPhone。首次连接在 Mac 确认一次即可。").foregroundStyle(Color.fine)
                ScanMac { text in model.perform { try await model.connect(text) } }
                HStack {
                    TextField("或输入 8 位配对码", text: $pairing)
                        .keyboardType(.numberPad).font(.body.monospacedDigit())
                        .onChange(of: pairing) { _, value in
                            pairing = String(value.filter { $0.isASCII && $0.isNumber }.prefix(8))
                        }
                    Button("连接") {
                        UIApplication.shared.endTyping()
                        let value = pairing
                        model.perform { try await model.connect(value) }
                    }.disabled(pairing.count != 8 || model.busy)
                }.padding().background(Color.page, in: RoundedRectangle(cornerRadius: 16))
                if emailEnabled {
                    DisclosureGroup("已有邮箱账号登录") {
                        legacyLogin
                    }
                }
                Label("对话端到端加密，任务在你的 Mac 上执行。", systemImage: "lock.shield")
                    .font(.footnote).foregroundStyle(.secondary)
            }.padding(24).padding(.top, 28)
        }.scrollDismissesKeyboard(.immediately)
        .task { emailEnabled = await AccountAPI(server: AccountAPI.defaultServer).emailAvailable() }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("收起键盘") { UIApplication.shared.endTyping() }
            }
        }
    }

    private var legacyLogin: some View {
        VStack(alignment: .leading, spacing: 12) {
                VStack(spacing: 0) {
                    TextField("Myteam 账号邮箱", text: $email)
                        .keyboardType(.emailAddress).textContentType(.emailAddress)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().padding()
                    Divider().padding(.horizontal)
                    HStack {
                        TextField("邮箱验证码", text: $code).keyboardType(.numberPad)
                            .textContentType(.oneTimeCode).focused($enteringCode)
                        TimelineView(.periodic(from: .now, by: 1)) { tick in
                            let left = Int(ceil(retry.timeIntervalSince(tick.date)))
                            Button(left > 0 ? "\(left) 秒后重发" : "获取验证码") {
                                model.perform {
                                    let wait = try await AccountAPI(server: AccountAPI.defaultServer).requestCode(email: email)
                                    retry = Date().addingTimeInterval(Double(wait))
                                    enteringCode = true
                                }
                            }.disabled(left > 0 || email.isEmpty || model.busy)
                        }
                    }.padding()
                }.background(Color.page, in: RoundedRectangle(cornerRadius: 18))
                Text("点「获取验证码」，再到账号邮箱查收 6 位登录码。配对时显示的数字只需核对。")
                    .font(.footnote).foregroundStyle(.secondary)
                Button(model.busy ? "请稍候…" : "登录并连接") {
                    UIApplication.shared.endTyping()
                    model.perform { try await model.login(email: email, code: code) }
                }.buttonStyle(Primary()).disabled(model.busy || code.count != 6 || email.isEmpty)
        }
    }
}

private struct Connections: View {
    @Environment(PhoneModel.self) private var model
    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                Image(systemName: "laptopcomputer.and.iphone").font(.system(size: 56)).foregroundStyle(Color.blueInk).padding(.top, 32)
                if let mac = model.mac, let code = model.code {
                    Text("等待 \(mac.name) 确认").font(.title2.bold())
                    Text("\(code.prefix(3)) \(code.suffix(3))").font(.system(size: 44, weight: .bold, design: .monospaced))
                    Text("核对 Mac 和 iPhone 上的数字。完全一致时，在 Mac 上点「允许」。")
                    Button("取消配对申请") { model.perform { try await model.unlink() } }.disabled(model.busy)
                } else {
                    Text("连接你的 Mac").font(.title.bold())
                    Text("在 Mac 打开 Myteam → 设置 → Myteam 账号，开启「允许手机遥控」。选择下方的电脑，或点 Mac 上的「配对 iPhone」扫码。")
                        .foregroundStyle(.secondary)
                    ScanMac { text in model.perform { try await model.pair(scan: text) } }
                        .disabled(!model.registered)
                    HStack {
                        Text("同账号的 Mac").font(.headline)
                        Spacer()
                        Button("刷新", systemImage: "arrow.clockwise") { model.restart() }.labelStyle(.iconOnly)
                    }.padding(.top, 12)
                    if !model.registered { ProgressView("正在连接…") }
                    else if model.macs.isEmpty { Text("还没找到同账号的 Mac。也可退出登录后使用 Mac 配对码。").foregroundStyle(.secondary) }
                    ForEach(model.macs) { peer in
                        Button { model.perform { try await model.pair(selected: peer) } } label: {
                            HStack {
                                Label(peer.name, systemImage: "desktopcomputer")
                                Spacer()
                                Text(peer.online ? "连接" : "离线")
                                Image(systemName: "chevron.right").font(.caption)
                            }.padding().background(Color.page, in: RoundedRectangle(cornerRadius: 14))
                        }.disabled(!peer.online || !model.registered || model.busy)
                    }
                }
            }.padding(24)
        }

    }
}

struct AccountMenu: View {
    @Environment(PhoneModel.self) private var model
    @State private var confirm = false
    @State private var logout = false
    var body: some View {
        Menu {
            if let mac = model.mac { Text(mac.name) }
            Button("重新连接", systemImage: "arrow.clockwise") { model.restart() }
            if model.paired {
                Button("解除配对", systemImage: "link.badge.minus", role: .destructive) { logout = false; confirm = true }
            }
            Button("退出登录", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) { logout = true; confirm = true }
        } label: { Label("连接设置", systemImage: "ellipsis.circle") }
        .disabled(model.busy)
        .confirmationDialog(logout ? "退出后需要重新登录并配对" : "下次连接需重新确认", isPresented: $confirm, titleVisibility: .visible) {
            Button(logout ? "退出登录" : "解除配对", role: .destructive) {
                model.perform { if logout { try await model.logout() } else { try await model.unlink() } }
            }
        }
    }
}

#if DEBUG
/// Xcode-only timing run, started with MYTEAM_PHONE_BENCH=1 and read from the device console.
/// MYTEAM_PHONE_BENCH_SEND=<member id> also sends one short test message to that member.
@MainActor enum PhoneBench {
    static let launch = Date()
    static func log(_ text: String) { print("BENCH " + text); fflush(stdout) }
    static func ms(_ since: Date) -> Int { Int((Date().timeIntervalSince(since) * 1000).rounded()) }

    static func until(_ timeout: TimeInterval, _ ok: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if ok() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return ok()
    }

    final class Seen { var first: [String: Date] = [:]; var pages: [(Date, [RemotePacket.Item])] = [] }

    static func run(_ model: PhoneModel) async {
        let env = ProcessInfo.processInfo.environment
        let seen = Seen()
        model.probe = { p in
            if seen.first[p.t] == nil { seen.first[p.t] = Date() }
            if p.t == "page" { seen.pages.append((Date(), p.items ?? [])) }
        }
        let frames = Hitches()
        frames.start()
        log("start sinceLaunch=\(ms(launch))")
        if await until(30, { model.registered }) { log("registered ms=\(ms(launch))") }
        guard await until(40, { model.online }) else { log("online timeout"); return }
        log("online ms=\(ms(launch))")
        if await until(30, { !model.members.isEmpty }) { log("roster ms=\(ms(launch)) members=\(model.members.map { "\($0.id):\($0.busy ? 1 : 0)" }.joined(separator: ","))") }
        if await until(30, { model.loaded }) { log("firstPage ms=\(ms(launch)) items=\(model.items.count)") }
        try? await Task.sleep(for: .seconds(2))
        log("startupFrames " + frames.summary)

        for i in 0..<3 {
            let t = Date()
            do {
                _ = try await model.request(RemotePacket("tokenUsage", n: 7), expecting: "tokenUsage")
                log("tokenUsage#\(i) ms=\(ms(t))")
            } catch { log("tokenUsage#\(i) error \(error.localizedDescription)") }
        }
        for i in 0..<2 {
            let t = Date()
            do {
                let reply = try await model.loadProviders(manual: false)
                log("providers#\(i) ms=\(ms(t)) count=\(reply.providers?.count ?? -1) early=\(reply.more == true)")
                if reply.more == true, await until(30, { !model.providersRefreshing }) { log("providers#\(i).fresh ms=\(ms(t))") }
            } catch { log("providers#\(i) error \(error.localizedDescription)") }
        }
        for i in 0..<3 {
            let t = Date(), count = seen.pages.count
            model.requestHistory()
            if await until(15, { seen.pages.count > count }) { log("history#\(i) ms=\(ms(t))") } else { log("history#\(i) timeout") }
        }

        if let member = env["MYTEAM_PHONE_BENCH_SEND"], !member.isEmpty {
            await send(model, to: member, seen: seen)
        }

        // Longer transcript, then scroll it the way a thumb does and count late frames.
        for _ in 0..<3 where model.hasMore {
            let count = seen.pages.count
            if let first = model.items.first { model.requestHistory(before: first.id) }
            _ = await until(15) { seen.pages.count > count }
        }
        try? await Task.sleep(for: .seconds(1))
        log("transcript items=\(model.items.count) " + TranscriptStats.shared.summary)
        if let scroll = TranscriptStats.shared.web?.scrollView {
            let bottom = max(0, scroll.contentSize.height - scroll.bounds.height)
            frames.reset()
            for step in 0...12 {
                scroll.setContentOffset(.init(x: 0, y: bottom * (1 - Double(step) / 12)), animated: true)
                try? await Task.sleep(for: .milliseconds(260))
            }
            for step in 0...12 {
                scroll.setContentOffset(.init(x: 0, y: bottom * Double(step) / 12), animated: true)
                try? await Task.sleep(for: .milliseconds(260))
            }
            log("scrollFrames height=\(Int(scroll.contentSize.height)) " + frames.summary)
        }
        if let field = Self.field(in: UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first) {
            frames.reset()
            field.becomeFirstResponder()
            try? await Task.sleep(for: .milliseconds(1200))
            field.resignFirstResponder()
            try? await Task.sleep(for: .milliseconds(1200))
            log("keyboardFrames " + frames.summary)
        } else { log("keyboardFrames no field") }
        frames.stop()
        log("done")
    }

    static func send(_ model: PhoneModel, to member: String, seen: Seen) async {
        model.select(member)
        _ = await until(15) { model.loaded && model.recipient == member }
        try? await Task.sleep(for: .seconds(1))
        let mark = String(Int(Date().timeIntervalSince1970) % 100000)
        let text = "（手机测速 \(mark)）请只回复「收到 \(mark)」，不要读文件或做其他操作。"
        seen.first = [:]
        let pagesBefore = seen.pages.count
        TranscriptStats.shared.reset()
        let t = Date()
        do { try await model.send(text, to: member) } catch { log("send error \(error.localizedDescription)"); return }
        log("send.post ms=\(ms(t))")
        func page(_ match: (RemotePacket.Item) -> Bool) -> Date? {
            seen.pages.dropFirst(pagesBefore).first { $0.1.contains(where: match) }?.0
        }
        _ = await until(180) {
            page { $0.r == "m" && $0.x.contains(mark) } != nil
        }
        for key in ["accepted", "steps", "draft", "reply", "changed"] {
            if let at = seen.first[key] { log("send.\(key) ms=\(Int(at.timeIntervalSince(t) * 1000))") }
        }
        if let at = page({ $0.r == "u" && $0.x.contains(mark) }) { log("send.echoInPage ms=\(Int(at.timeIntervalSince(t) * 1000))") }
        if let at = page({ $0.r == "m" && $0.x.contains(mark) }) { log("send.replyInPage ms=\(Int(at.timeIntervalSince(t) * 1000))") }
        else { log("send.replyInPage timeout") }
        log("send.transcript " + TranscriptStats.shared.summary)
    }

    static func field(in view: UIView?) -> UIView? {
        guard let view else { return nil }
        if view is UITextView || view is UITextField, view.canBecomeFirstResponder { return view }
        for child in view.subviews { if let hit = field(in: child) { return hit } }
        return nil
    }

    /// Late frames at 60 Hz: a frame that takes over 25 ms showed the previous image at least twice.
    final class Hitches: NSObject {
        private var link: CADisplayLink?
        private var last: CFTimeInterval = 0
        private var frames = 0, late = 0
        private var worst: CFTimeInterval = 0, lost: CFTimeInterval = 0
        func start() {
            let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
            link.preferredFrameRateRange = .init(minimum: 60, maximum: 60, preferred: 60)
            link.add(to: .main, forMode: .common)
            self.link = link
        }
        func stop() { link?.invalidate(); link = nil }
        func reset() { last = 0; frames = 0; late = 0; worst = 0; lost = 0 }
        @objc private func tick(_ link: CADisplayLink) {
            defer { last = link.timestamp }
            guard last > 0 else { return }
            let gap = link.timestamp - last
            frames += 1
            worst = max(worst, gap)
            if gap > 0.025 { late += 1; lost += gap - 1.0 / 60 }
        }
        var summary: String {
            String(format: "frames=%d late=%d worstMs=%.0f lostMs=%.0f", frames, late, worst * 1000, lost * 1000)
        }
    }
}
#endif

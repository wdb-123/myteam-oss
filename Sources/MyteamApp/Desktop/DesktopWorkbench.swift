import SwiftUI
import MyteamCore
import MyteamDesktop

/// Live card previews. Frames stay in memory only and are fetched while the card grid is on screen.
@MainActor @Observable final class DesktopThumbnails {
    /// Benchmarks and previews never open SSH connections.
    static var live = true
    static let interval: Duration = .seconds(6)
    static let idleInterval: Duration = .seconds(30)
    static let parallel = 2

    private(set) var images: [UUID: NSImage] = [:]
    private(set) var states: [UUID: DesktopPairing.Thumbnail] = [:]
    @ObservationIgnored private var due: [UUID: ContinuousClock.Instant] = [:]

    /// Benchmark frames, so the grid is measured with real images and no network.
    static var seed: [UUID: NSImage] = [:]

    init(images: [UUID: NSImage]? = nil) { self.images = images ?? Self.seed }

    func status(_ id: UUID) -> DesktopPairing.Thumbnail? { states[id] }

    /// Runs until the owning view's task is cancelled, which happens as soon as the grid leaves the screen.
    func run(_ profiles: [DesktopProfile]) async {
        guard Self.live else { return }
        let targets = profiles.filter(DesktopPairingFlow.isPaired)
        let keep = Set(targets.map(\.id))
        images = images.filter { keep.contains($0.key) }
        states = states.filter { keep.contains($0.key) }
        guard !targets.isEmpty else { return }
        while !Task.isCancelled {
            if Self.visible() {
                let now = ContinuousClock.now
                let ready = targets.filter { (due[$0.id] ?? now) <= now }
                let jobs = ready.map { p in (p, DesktopPairingFlow.keyURL(p).path) }
                await withTaskGroup(of: (UUID, DesktopPairing.Thumbnail).self) { group in
                    var queue = jobs[...]
                    for _ in 0..<Self.parallel {
                        guard let (p, path) = queue.popFirst() else { break }
                        group.addTask { (p.id, await DesktopPairingFlow.card(p, keyPath: path)) }
                    }
                    for await (id, result) in group {
                        if Task.isCancelled { group.cancelAll(); break }
                        apply(id, result)
                        if let (p, path) = queue.popFirst() {
                            group.addTask { (p.id, await DesktopPairingFlow.card(p, keyPath: path)) }
                        }
                    }
                }
            }
            do { try await Task.sleep(for: Self.interval) } catch { return }
        }
    }

    private func apply(_ id: UUID, _ result: DesktopPairing.Thumbnail) {
        let now = ContinuousClock.now
        if case .image(let data) = result, let image = NSImage(data: data) {
            images[id] = image
            states[id] = nil
            due[id] = now
        } else {
            if result == .offline || result == .revoked || result == .invalid { images[id] = nil }
            states[id] = result
            // Remote setup issues do not change every few seconds. Poll them slowly.
            due[id] = now + Self.idleInterval
        }
    }

    private static func visible() -> Bool {
        NSApp.windows.contains { $0.isVisible && $0.occlusionState.contains(.visible) && $0.contentView != nil && !($0 is NSPanel) }
    }
}

struct DesktopCard: View {
    let profile: DesktopProfile
    let owner: String?
    let paired: Bool
    let image: NSImage?
    let status: DesktopPairing.Thumbnail?
    let open: () -> Void
    let pair: () -> Void
    let options: () -> Void
    let edit: () -> Void
    let unpair: () -> Void
    let remove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Button(action: paired ? open : pair) { preview }.buttonStyle(.plain)
                .help(paired ? "查看桌面" : "配对后显示实时画面")
            HStack(spacing: 6) {
                Image(systemName: icon).foregroundStyle(Palette.blue)
                Text(profile.name).scaledFont(.headline).lineLimit(1)
                Spacer()
                Menu {
                    if paired {
                        Button("查看桌面", action: open)
                        Button("连接选项", action: options)
                    } else {
                        Button("配对这台电脑…", action: pair)
                        Button("用 SSH 密码连接", action: options)
                    }
                    Button("电脑设置", action: edit)
                    if paired { Button("撤销配对…", action: unpair) }
                    Divider()
                    Button("移除电脑", role: .destructive, action: remove)
                } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("\(profile.name) 更多操作")
            }
            Text("\(profile.user)@\(profile.host)").scaledFont(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(Palette.fine)
            HStack {
                Label(owner ?? "未分配员工", systemImage: owner == nil ? "person.crop.circle.badge.questionmark" : "person.crop.circle")
                    .lineLimit(1).foregroundStyle(owner == nil ? Palette.fine : Palette.ink)
                Spacer()
                if paired {
                    Button("查看桌面", action: open).buttonStyle(SoftButton())
                } else {
                    Button("配对", action: pair).buttonStyle(SoftButton(strong: true))
                }
            }
        }.card()
    }

    private var icon: String {
        switch profile.os {
        case .mac: "laptopcomputer"
        case .windows: "pc"
        case .linux: "server.rack"
        case nil: "desktopcomputer"
        }
    }

    private var preview: some View {
        Rectangle().fill(Color.black.opacity(image == nil ? 0.06 : 0.9))
            .aspectRatio(16 / 10, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .overlay { screen }
            .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private var screen: some View {
        ZStack {
            if let image {
                Image(nsImage: image).resizable().interpolation(.medium).aspectRatio(contentMode: .fit)
            } else {
                VStack(spacing: 6) {
                    if paired && status == nil { ProgressView().controlSize(.small) }
                    else { Image(systemName: paired ? "eye.slash" : "link.badge.plus").scaledFont(.title3) }
                    Text(caption).scaledFont(.caption).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                }.foregroundStyle(Palette.fine).padding(10)
            }
            VStack {
                HStack {
                    Spacer()
                    Text(badge).scaledFont(.caption2.weight(.semibold)).lineLimit(1).fixedSize()
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.thinMaterial, in: Capsule())
                }
                Spacer()
            }.padding(6)
        }
    }

    private var badge: String {
        guard paired else { return "未配对" }
        if image != nil { return status == nil ? "● 实时" : "画面暂停" }
        return profile.os?.rawValue ?? "已配对"
    }

    private var caption: String {
        guard paired else { return "配对一次，以后免密连接并显示实时画面" }
        switch status {
        case nil: return "正在获取画面…"
        case .noScreen?:
            return profile.os == .windows ? "未取到画面。请确认对方已登录桌面，并重新运行配对命令。"
                : "对方 Mac 需在 隐私与安全性 → 屏幕录制 中允许 sshd-keygen-wrapper"
        case .noComponent?: return "Linux 安装高速组件后显示画面"
        case .offline?: return "离线、锁屏或未登录桌面"
        case .revoked?: return "对方已撤销配对，请重新配对"
        case .invalid?, .image?: return "画面读取失败，稍后重试"
        }
    }
}

/// Add or re-pair a computer. The other person runs one command; nothing secret is exchanged.
struct DesktopPairingSheet: View {
    let store: AppStore
    @State var profile: DesktopProfile
    let save: (DesktopProfile) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var step: Step
    @State private var os: DesktopOS
    @State private var command = ""
    @State private var code = ""
    @State private var working: String?
    @State private var message = ""
    @State private var copied = false
    @State private var sshPort = ""
    @State private var vncPort = ""
    @State private var task: Task<Void, Never>?
    @State private var method: Method = .password
    @State private var password = ""

    enum Step { case details, run }
    enum Method: String, CaseIterable { case password = "输入密码自动配对", command = "请对方运行命令" }

    init(store: AppStore, profile: DesktopProfile, save: @escaping (DesktopProfile) -> Void) {
        self.store = store
        _profile = State(initialValue: profile)
        self.save = save
        _os = State(initialValue: profile.os ?? .mac)
        _step = State(initialValue: profile.host.isEmpty ? .details : .run)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(profile.host.isEmpty || step == .details ? "添加电脑" : "配对「\(profile.name)」").scaledFont(.title2.bold())
                Spacer()
                Text(step == .details ? "第 1 步，共 2 步" : "第 2 步，共 2 步").scaledFont(.caption).foregroundStyle(Palette.fine)
            }
            if step == .run {
                Picker("配对方式", selection: $method) {
                    ForEach(Method.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().disabled(working != nil)
                    .onChange(of: method) { message = ""; if method == .command && command.isEmpty { prepare() } }
            }
            if step == .run && method == .command {
                Picker("系统", selection: $os) {
                    ForEach(DesktopOS.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().disabled(working != nil)
                    .onChange(of: os) { prepare() }
            }
            if step == .details { details } else if method == .password { automatic } else { run }
            if let working {
                HStack { ProgressView().controlSize(.small); Text(working) }
            }
            if !message.isEmpty {
                Text(message).foregroundStyle(alertOrange).scaledFont(.callout).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if step == .run && working == nil {
                    Button("上一步") { step = .details; message = "" }
                }
                Spacer()
                Button("取消") { task?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                if step == .details {
                    Button("下一步") { next() }.keyboardShortcut(.defaultAction).buttonStyle(SoftButton(strong: true))
                } else {
                    Button("稍后配对") { save(profile); dismiss() }.disabled(working != nil)
                    if method == .password {
                        Button("自动配对") { automate() }.keyboardShortcut(.defaultAction).buttonStyle(SoftButton(strong: true))
                            .disabled(working != nil || password.isEmpty)
                    } else {
                        Button("完成配对") { finish() }.keyboardShortcut(.defaultAction).buttonStyle(SoftButton(strong: true))
                            .disabled(working != nil || DesktopPairing.normalize(code).count != 12)
                    }
                }
            }
        }
        .padding(22).frame(width: 560).background(Palette.paper)
        .onAppear {
            sshPort = String(profile.sshPort)
            vncPort = String(profile.vncPort)
            if step == .run && method == .password { tryExistingKeys() }
        }
        .onDisappear { task?.cancel(); password = "" }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 10) {
            Form {
                TextField("名称", text: $profile.name, prompt: Text("例如 设计工作站"))
                TextField("地址", text: $profile.host, prompt: Text("局域网 IP、WireGuard IP 或主机名"))
                TextField("对方账户名", text: $profile.user, prompt: Text(os == .windows ? "Windows 登录用户名" : "例如 alex"))
                Picker("分配给员工", selection: $profile.member) {
                    Text("不分配").tag(nil as String?)
                    ForEach(store.workspace.employees) { role in Text(role.title).tag(Optional(role.id)) }
                }
                DisclosureGroup("端口") {
                    TextField("SSH 端口", text: $sshPort)
                    TextField("桌面端口（VNC）", text: $vncPort)
                }
            }.textFieldStyle(.roundedBorder)
            Text("下一步只需连接一次：输入对方账户密码由 Myteam 自动安装，或请对方运行一条命令。以后都免密连接。")
                .scaledFont(.callout).foregroundStyle(Palette.fine)
        }
    }

    private var automatic: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(profile.user)@\(profile.host) · SSH \(String(profile.sshPort))").scaledFont(.callout.monospaced())
            SecureField("对方账户的登录密码", text: $password).textFieldStyle(.roundedBorder)
                .onSubmit(automate).disabled(working != nil)
            Text("这台 Mac 已能用自己的 SSH 密钥登录对方时，打开这一步就会自动配对，不用输入。否则输入一次密码：只用于这一次登录，不会保存。Myteam 自动识别系统并安装受限的专用密钥，之后免密连接。首次连接会请你核对一次对方的 SSH 主机指纹。")
                .scaledFont(.caption).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
            Text(requirement).scaledFont(.caption).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var requirement: String {
        "对方需开启 SSH：macOS 在 系统设置 → 通用 → 共享 打开「远程登录」；Windows 需安装并启动 OpenSSH 服务器；Linux 需开启 ssh 服务。"
    }

    private var run: some View {
        VStack(alignment: .leading, spacing: 12) {
            stepRow(1, where_)
            stepRow(2, "粘贴并运行下面的命令。它只把这台 Mac 的公钥加入对方账户，不含任何密码。")
            ScrollView {
                Text(command.isEmpty ? "正在生成这台电脑的专用密钥…" : command)
                    .scaledFont(.caption.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(8)
            }.frame(height: 120).background(Color.black.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Button(copied ? "已复制" : "复制命令") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(command, forType: .string)
                    copied = true
                }.disabled(command.isEmpty)
                Text(note).scaledFont(.caption).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
            }
            stepRow(3, "运行完会显示 12 位配对码。请对方念给你或发给你，填在这里：")
            TextField("例如 AB12-CD34-EF56", text: $code).textFieldStyle(.roundedBorder)
                .scaledFont(.body.monospaced()).onSubmit(finish).disabled(working != nil)
            Text("配对码来自对方电脑的 SSH 主机密钥，用来确认 Myteam 连的正是那台电脑。之后连接都不需要再确认，可在卡片菜单里随时撤销。")
                .scaledFont(.caption).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var where_: String {
        switch os {
        case .mac: "在对方 Mac 上打开「终端」。先在 系统设置 → 通用 → 共享 打开「远程登录」。"
        case .windows: "在对方 Windows 上打开 PowerShell。管理员账户请右键选「以管理员身份运行」。需要已安装并启动 OpenSSH 服务器。"
        case .linux: "在对方 Linux 上打开终端，用桌面所属的普通账户（不要用 root）。需要已开启 SSH 服务。"
        }
    }

    private var note: String {
        switch os {
        case .mac: "画面缩略图需要对方允许屏幕录制；查看完整桌面还需打开「屏幕共享」。"
        case .windows: "会注册一个仅在对方登录时运行的「Myteam Thumbnail」任务用于取缩略图。"
        case .linux: "已装 Linux 高速组件时可直接免确认查看桌面。"
        }
    }

    private func stepRow(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(n)").scaledFont(.caption.bold()).frame(width: 18, height: 18)
                .background(Palette.blue.opacity(0.14), in: Circle())
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func next() {
        message = ""
        profile.host = profile.host.trimmingCharacters(in: .whitespacesAndNewlines)
        profile.user = profile.user.trimmingCharacters(in: .whitespacesAndNewlines)
        profile.name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if profile.name.isEmpty { profile.name = profile.host }
        profile.sshPort = Int(sshPort) ?? 0
        profile.vncPort = Int(vncPort) ?? 0
        guard !profile.host.isEmpty, !profile.user.isEmpty else { message = "请填写地址和对方账户名。"; return }
        do { _ = try profile.sshArguments() } catch { message = error.localizedDescription; return }
        step = .run
        if method == .command { prepare() } else { tryExistingKeys() }
    }

    /// Pairing that needs nothing typed, when this Mac already reaches that computer with its own SSH key.
    private func tryExistingKeys() {
        guard working == nil else { return }
        let p = profile
        task?.cancel()
        task = Task {
            defer { working = nil }
            if let host = await DesktopPairingFlow.pairWithExistingKeys(p, progress: { working = $0 }) {
                guard !Task.isCancelled else { return }
                done(p, host)
            }
        }
    }

    private func prepare() {
        command = ""
        copied = false
        let p = profile, system = os
        task?.cancel()
        task = Task {
            do {
                let key = try await DesktopPairingFlow.key(for: p)
                guard !Task.isCancelled else { return }
                command = DesktopPairing.command(for: system, key: key, vncPort: p.vncPort)
            } catch { message = error.localizedDescription }
        }
    }

    private func automate() {
        guard working == nil, !password.isEmpty else { return }
        message = ""
        let p = profile, secret = password
        task?.cancel()
        task = Task {
            defer { working = nil; password = "" }
            do {
                let host = try await DesktopPairingFlow.install(p, password: secret) { working = $0 }
                try Task.checkCancellation()
                done(p, host)
            } catch {
                guard !Task.isCancelled else { return }
                message = error.localizedDescription
            }
        }
    }

    private func done(_ p: DesktopProfile, _ host: DesktopHost) {
        var paired = p
        paired.os = switch host.system {
        case .mac: .mac
        case .windows: .windows
        case .linux: .linux
        case .unknown: os
        }
        save(paired)
        dismiss()
    }

    private func finish() {
        guard working == nil, DesktopPairing.normalize(code).count == 12 else { return }
        message = ""
        let p = profile, typed = code
        task?.cancel()
        task = Task {
            defer { working = nil }
            do {
                working = "正在核对配对码…"
                try await DesktopPairingFlow.trust(p, code: typed)
                try Task.checkCancellation()
                working = "正在用专用密钥登录…"
                let host = try await DesktopPairingFlow.verify(p)
                try Task.checkCancellation()
                done(p, host)
            } catch {
                guard !Task.isCancelled else { return }
                message = error.localizedDescription
            }
        }
    }
}

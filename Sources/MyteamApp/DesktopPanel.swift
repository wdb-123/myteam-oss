import SwiftUI
import MyteamCore
import Security

/// The visible panel owns the connection. It is never mounted as a retained, hidden page.
struct DesktopPanel: View {
    let store: DemoStore
    @AppStorage("myteam.desktop.profiles.v1") private var data = Data()
    @State private var session: DesktopSession
    @State private var selected: DesktopProfile?
    @State private var editing: DesktopProfile?
    @State private var removing: DesktopProfile?
    @State private var loginNotice: String?
    private enum Transport: String { case video, fast, compact }
    @State private var transport: Transport = .fast
    @AppStorage("myteam.desktop.localPointer") private var localPointer = false
    @State private var confirmation = false
    @Environment(DesktopPresentation.self) private var presentation
    @State private var showingControls = false

    init(store: DemoStore, session: DesktopSession = DesktopSession(), selected: DesktopProfile? = nil) {
        self.store = store
        _session = State(initialValue: session)
        _selected = State(initialValue: selected)
    }

    private var profiles: [DesktopProfile] {
        (try? JSONDecoder().decode([DesktopProfile].self, from: data)) ?? []
    }
    private func save(_ list: [DesktopProfile]) {
        if let encoded = try? JSONEncoder().encode(list) { data = encoded }
    }
    private func add() {
        var profile = DesktopProfile()
        profile.member = store.desktopMember?.id
        editing = profile
    }
    private func choose(_ profile: DesktopProfile?, direct: Bool = false) {
        session.disconnect()
        loginNotice = nil
        selected = profile
        let fresh = DesktopSession()
        session = fresh
        if let profile {
            let saved = UserDefaults.standard.string(forKey: "myteam.desktop.mode." + profile.id.uuidString)
            let mode = saved.flatMap(Transport.init(rawValue:)) ?? .fast
            transport = mode
            if direct {
                fresh.reconnect(profile, compact: mode == .compact, video: mode == .video, localPointer: localPointer)
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if !presentation.active {
                header
                if let warning = loginNotice ?? session.credentialNotice {
                    Text(warning).foregroundStyle(alertOrange).font(.caption)
                }
                Divider()
            }
            if let selected { viewer(selected) }
            else { directory }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(presentation.active ? Color.black : Palette.paper)
        .ignoresSafeArea(.container, edges: presentation.active ? .all : [])
        .onAppear {
            if selected == nil, let member = store.desktopMember, let profile = profiles.first(where: { $0.member == member.id }) {
                choose(profile, direct: true)
            }
        }
        .onDisappear { presentation.exit(); session.disconnect() }
        .onChange(of: session.frame != nil) { if session.frame == nil { presentation.exit() } }
        .onChange(of: presentation.active) { showingControls = false }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) {
            presentation.didExit($0.object as? NSWindow)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in session.releaseControl() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { event in
            if !(event.object is NSPanel) { session.releaseControl() }
        }
        .sheet(item: $editing) { profile in
            DesktopEditor(store: store, profile: profile) { updated in
                var list = profiles.filter { $0.id != updated.id }
                if let member = updated.member {
                    for index in list.indices where list[index].member == member { list[index].member = nil }
                }
                if DesktopKeychain.account(profile) != DesktopKeychain.account(updated) {
                    forget(profile)
                }
                save(list + [updated])
                editing = nil
                choose(updated)
            }
        }
        .alert("移除电脑？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("取消", role: .cancel) {}
            Button("移除", role: .destructive) {
                guard let profile = removing else { return }
                forget(profile)
                UserDefaults.standard.removeObject(forKey: "myteam.desktop.mode." + profile.id.uuidString)
                save(profiles.filter { $0.id != profile.id })
            }
        } message: { Text("移除此 Mac 上保存的连接资料及对应的直连密码。") }
        .alert("接管 \(selected?.name ?? "") 的键盘和鼠标？", isPresented: $confirmation) {
            Button("取消", role: .cancel) {}
            Button("接管") { session.takeControl() }
        } message: {
            Text("请确认远端用户和自动化程序已停止操作。按 Esc 或离开窗口即可结束接管。")
        }
    }

    private func forget(_ profile: DesktopProfile) {
        Task {
            do { try await DesktopKeychain.shared.forget(profile) }
            catch { loginNotice = error.localizedDescription }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            if session.frame != nil {
                ViewThatFits(in: .horizontal) {
                    connectedTitle(minWidth: 90)
                    connectedTitle(minWidth: 0).labelStyle(.iconOnly)
                }
                controls.fixedSize()
            } else {
                navigation
                Spacer()
                if let selected {
                    Text(selected.name).fontWeight(.semibold).lineLimit(1)
                    if !session.connecting {
                        Button { editing = selected } label: { Image(systemName: "slider.horizontal.3") }.help("电脑设置")
                    }
                } else if !profiles.isEmpty {
                    Button(action: add) { Label("添加电脑", systemImage: "plus") }.buttonStyle(SoftButton(strong: true))
                }
            }
        }.padding(.horizontal, 14).frame(height: 48).background(Palette.tan.opacity(0.38))
    }

    private func connectedTitle(minWidth: CGFloat) -> some View {
        HStack(spacing: 12) {
            navigation.fixedSize()
            Text(selected?.name ?? "").fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                .frame(minWidth: minWidth, maxWidth: .infinity, alignment: .leading)
                .help(selected?.name ?? "")
        }
    }

    private var navigation: some View {
        HStack(spacing: 10) {
            Button { store.returnToChat() } label: {
                Label("对话记录", systemImage: "chevron.left")
            }.buttonStyle(.plain).help("返回对话记录")
            Divider().frame(height: 16)
            if selected != nil {
                Button { choose(nil) } label: {
                    Label("全部电脑", systemImage: "display.2")
                }.buttonStyle(.plain).foregroundStyle(Palette.blue).help("全部电脑")
            } else {
                Label("工作桌面", systemImage: "desktopcomputer").font(.headline).foregroundStyle(Palette.ink)
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 8) {
            Label(session.control ? "正在接管" : "仅查看", systemImage: session.control ? "cursorarrow" : "eye")
                .foregroundStyle(session.control ? alertOrange : Palette.blue)
            if session.control {
                Button("结束接管") { session.releaseControl() }.buttonStyle(SoftButton(strong: true))
            } else {
                Button("接管操作") { confirmation = true }.buttonStyle(.borderedProminent).tint(Palette.blue)
            }
            Button("断开") { session.disconnect() }.buttonStyle(SoftButton())
            Divider().frame(height: 16)
            Button {
                if presentation.active { presentation.exit() }
                else if let window = session.screen?.window { presentation.enter(window, session: session) }
            } label: {
                Label(presentation.active ? "退出全屏" : "全屏",
                      systemImage: presentation.active ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    .frame(height: 28).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("desktop-fullscreen")
                .help(presentation.active ? "退出全屏" : "全屏查看远程桌面")
        }
    }

    private var floatingControls: some View {
        VStack(spacing: 0) {
            if showingControls {
                HStack(spacing: 14) {
                    Text(session.control ? "Esc 结束接管" : "Esc 退出全屏").font(.caption).foregroundStyle(Palette.fine)
                    controls
                }
                .padding(.horizontal, 16).frame(height: 46)
                .background(Palette.paper, in: RoundedRectangle(cornerRadius: 12))
                .shadow(color: .black.opacity(0.22), radius: 6, y: 2)
                .padding(.top, 6)
            } else {
                Capsule().fill(session.control ? alertOrange : Color.white.opacity(0.85))
                    .frame(width: 44, height: 4).shadow(radius: 2).frame(width: 140, height: 16)
                    .accessibilityLabel("显示远程桌面控制栏")
            }
        }.contentShape(Rectangle()).onHover { showingControls = $0 }
            .onTapGesture { showingControls = true }
    }

    private var directory: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                CageWorkspace()
                if let member = store.desktopMember, !profiles.contains(where: { $0.member == member.id }) {
                    Text("\(member.title) 尚未绑定电脑。添加电脑或从已有电脑的设置中选择员工。")
                        .foregroundStyle(Palette.fine)
                }
                if profiles.isEmpty {
                    VStack(spacing: 15) {
                        Image(systemName: "display.2").font(.system(size: 44)).foregroundStyle(Palette.blue)
                        Text("连接工作电脑").font(.title2.bold())
                        Text("在 Myteam 中查看远程画面，需要时再接管键盘和鼠标。")
                        Button("添加第一台电脑", action: add).buttonStyle(SoftButton(strong: true))
                    }.frame(maxWidth: .infinity).multilineTextAlignment(.center).padding(.vertical, 38)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 202), spacing: 12)], spacing: 12) {
                        ForEach(profiles) { profile in
                            VStack(alignment: .leading, spacing: 9) {
                                HStack {
                                    Image(systemName: "desktopcomputer").foregroundStyle(Palette.blue)
                                    Text(profile.name).font(.headline).lineLimit(1)
                                    Spacer()
                                    Menu {
                                        Button("连接选项") { choose(profile) }
                                        Button("电脑设置") { editing = profile }
                                        Button("移除电脑", role: .destructive) { removing = profile }
                                    } label: { Image(systemName: "ellipsis") }
                                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                                }
                                Text(profile.host).font(.callout.monospaced()).lineLimit(1)
                                let owner = store.workspace.employees.first(where: { $0.id == profile.member })
                                HStack {
                                    Text(owner?.title ?? "未绑定").lineLimit(1).foregroundStyle(Palette.fine)
                                    Spacer()
                                    Button("查看桌面") { choose(profile, direct: true) }.buttonStyle(SoftButton())
                                }
                            }.card()
                        }
                    }
                }
                setupNote
            }.padding(18)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var setupNote: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label("首次连接", systemImage: "lock.shield").fontWeight(.semibold)
            Text("1. 远端开启 SSH 和标准 VNC 密码认证，限制 VNC 仅供本机访问。")
            Text("2. 在本机终端核实并信任远端 SSH 主机指纹。")
            Text("3. 选择 SSH 登录方式。密码不同请分别填写，已有密钥可只填 VNC 密码。")
            Text("勾选记住密码后，认证成功才保存到本机钥匙串。下次点「查看桌面」直接进入，仅查看画面。")
        }.font(.callout).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true).card()
    }

    @ViewBuilder private func viewer(_ profile: DesktopProfile) -> some View {
        if let image = session.frame {
            VStack(spacing: 0) {
                DesktopViewport(session: session, frame: image, control: session.control)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .top) {
                        if presentation.active { floatingControls }
                    }
                if !presentation.active {
                    HStack {
                        Text("\(String(image.width)) × \(String(image.height))")
                        DesktopRates(session: session)
                        Spacer()
                        if case .video = image { Text("H.264 · GPU") }
                        Text(session.control ? "Esc 结束接管" : "SSH 加密连接")
                    }.font(.caption).padding(9)
                }
            }
        } else if session.connecting {
            VStack(spacing: 16) {
                ProgressView()
                Text("正在连接 \(profile.host)…")
                Button("取消连接") { session.disconnect() }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Label("\(profile.user)@\(profile.host) · SSH \(String(profile.sshPort))", systemImage: "lock.fill")
                    Text("远端本机 VNC · \(String(profile.vncPort))").foregroundStyle(Palette.fine)
                    Picker("传输模式", selection: $transport) {
                        Text("极速 · GPU").tag(Transport.video)
                        Text("VNC 流畅").tag(Transport.fast)
                        Text("节省带宽").tag(Transport.compact)
                    }.pickerStyle(.segmented)
                    Group {
                        switch transport {
                        case .video: Text("Windows 单屏 · NVIDIA 硬件编码。先打开 MyteamVideoHost.exe，视频和键鼠均通过 SSH 传输。")
                        case .fast: Text("适合局域网，优先提高滚动和拖动时的刷新率。")
                        case .compact: Text("加强无损压缩，适合带宽有限的连接。")
                        }
                    }.font(.caption).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
                    if transport == .video {
                        Toggle("使用 Mac 本地指针 · 节省带宽", isOn: $localPointer)
                        Text(localPointer
                             ? "使用 Mac 指针，视频中隐藏 Windows 光标。最高 14 Mbps，适合远程操作。"
                             : "显示 Windows 光标，最高 24 Mbps，优先保证滚动流畅。将鼠标停在底部帧率上可查看连接信息。")
                            .font(.caption).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
                    }
                    DesktopPassword(profile: profile, session: session) { login, remember in
                        UserDefaults.standard.set(transport.rawValue, forKey: "myteam.desktop.mode." + profile.id.uuidString)
                        if let login {
                            session.connect(profile, login: login, remember: remember, compact: transport == .compact,
                                            video: transport == .video, localPointer: localPointer)
                        } else {
                            session.reconnect(profile, compact: transport == .compact, video: transport == .video,
                                              localPointer: localPointer)
                        }
                    }.id(profile.id)
                    if let error = session.error { Text(error).foregroundStyle(alertOrange).fixedSize(horizontal: false, vertical: true) }
                    setupNote
                }.frame(maxWidth: 520).padding(18)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct DesktopPassword: View {
    let profile: DesktopProfile
    let session: DesktopSession
    let connect: (DesktopCredentials?, Bool) -> Void
    private enum Login { case same, separate, key }
    @State private var method: Login = .same
    @State private var password = ""
    @State private var ssh = ""
    @State private var remember = true
    @State private var saved = false
    @State private var editing = false
    @State private var confirming = false
    @State private var revealed = false
    @State private var message = ""
    @State private var reading = false
    @State private var request: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if saved {
                HStack {
                    Label("已记住此电脑的密码", systemImage: "key.fill")
                    Spacer()
                    Menu("管理密码") {
                        Button(editing ? "使用已存密码" : "更换密码") { editing.toggle() }
                        Button("忘记密码…", role: .destructive) { confirming = true }
                    }.fixedSize()
                }
            }
            if !saved || editing {
                Picker("SSH 登录", selection: $method) {
                    Text("与 VNC 同密码").tag(Login.same)
                    Text("分别输入").tag(Login.separate)
                    Text("SSH 密钥").tag(Login.key)
                }.pickerStyle(.segmented)
                HStack {
                    Text(method == .same ? "VNC 和 SSH 密码" : "远程桌面密码（VNC）").fontWeight(.medium)
                    Spacer()
                    Button(action: fill) {
                        Label(reading ? "正在读取…" : "从旧钥匙串填入", systemImage: "key")
                    }.disabled(reading)
                }
                HStack {
                    Group {
                        if revealed { TextField("输入或粘贴密码", text: $password) }
                        else { SecureField("输入或粘贴密码", text: $password) }
                    }.textFieldStyle(.roundedBorder).onSubmit(submit)
                    Button { revealed.toggle() } label: {
                        Label(revealed ? "隐藏密码" : "显示密码", systemImage: revealed ? "eye.slash" : "eye").labelStyle(.iconOnly)
                    }.help(revealed ? "隐藏密码" : "显示密码")
                }
                if method == .separate {
                    SecureField("SSH 登录密码", text: $ssh).textFieldStyle(.roundedBorder).onSubmit(submit)
                }
                Toggle(saved ? "更新本机钥匙串中的密码" : "记住密码，下次直连", isOn: $remember)
            }
            if !message.isEmpty { Text(message).font(.caption).foregroundStyle(alertOrange) }
            Button(saved && !editing ? "直接连接" : "连接并查看", action: submit)
                .buttonStyle(SoftButton(strong: true)).disabled(!ready)
        }
        .task {
            saved = await DesktopKeychain.shared.has(profile)
            let failedSSH = session.error?.contains("SSH 登录失败") == true
            editing = failedSSH || session.error?.contains("VNC 验证失败") == true
            if failedSSH { method = .separate }
        }
        .alert("忘记这台电脑的连接密码？", isPresented: $confirming) {
            Button("取消", role: .cancel) {}
            Button("忘记密码", role: .destructive) {
                Task {
                    do {
                        try await DesktopKeychain.shared.forget(profile)
                        saved = false
                        password = ""
                        ssh = ""
                    } catch { message = error.localizedDescription }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in revealed = false }
        .onDisappear { request = nil; revealed = false }
    }

    private var ready: Bool {
        (saved && !editing) || (!password.isEmpty && (method != .separate || !ssh.isEmpty))
    }

    private func submit() {
        guard ready else { return }
        if saved && !editing { connect(nil, false); return }
        let secret: String? = switch method {
        case .same: password
        case .separate: ssh
        case .key: nil
        }
        connect(DesktopCredentials(vnc: password, ssh: secret), remember)
    }

    private func fill() {
        let token = UUID(), initial = password, device = profile
        request = token
        revealed = false
        reading = true
        message = ""
        Task {
            let value = await Task.detached { Self.lookup(device) }.value
            guard request == token else { return }
            reading = false
            guard password == initial else { return }
            if let value {
                password = value
                if method == .same { method = .separate }
            }
            else { message = "未能读取「Myteam VNC - \(device.name)」，请在钥匙串访问中核对或手动输入。" }
        }
    }

    nonisolated static func lookup(_ device: DesktopProfile) -> String? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: "Myteam VNC - \(device.name)",
            kSecAttrAccount: "\(device.user)@\(device.host)", kSecAttrSynchronizable: false,
            kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let bytes = result as? Data, (1...8).contains(bytes.count),
              bytes.allSatisfy({ (32...126).contains($0) }) else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }
}

/// Sample independently of frame arrival so a static desktop settles back to zero.
private struct DesktopRates: View {
    let session: DesktopSession
    @State private var label = ""
    @State private var details = ""

    var body: some View {
        Text(label).monospacedDigit().lineLimit(1)
            .help("每秒解码的帧数和接收数据量，可能包含重复画面。" + details)
            .task(id: ObjectIdentifier(session)) {
                var time = ProcessInfo.processInfo.systemUptime
                var frames = session.receivedFrames, bytes = session.receivedBytes
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                    let now = ProcessInfo.processInfo.systemUptime
                    let elapsed = max(0.001, now-time)
                    let fps = Double(session.receivedFrames-frames)/elapsed
                    let mbps = Double(session.receivedBytes-bytes)*8e-6/elapsed
                    label = String(format: "%.1f FPS · %.2f Mbps", fps, mbps)
                    if let link = session.videoLink {
                        details = String(format: "\n连接时 SSH 往返 %.1f ms · 目标 %d Mbps", link.roundTripMS, link.bitrate)
                            + (link.localPointer ? " · 本地指针" : " · 远端指针")
                            + "\n已跳过 \(session.skippedSurfaces) 帧过时画面"
                    } else if case .video = session.frame {
                        details = "\n旧版共享组件使用远端指针。更新 Windows 组件后可启用本地指针和连接测速。"
                    }
                    time = now
                    frames = session.receivedFrames
                    bytes = session.receivedBytes
                }
            }
    }
}

private struct DesktopEditor: View {
    let store: DemoStore
    @State var profile: DesktopProfile
    let save: (DesktopProfile) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var message = ""
    @State private var ssh = ""
    @State private var vnc = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("工作电脑").font(.title2.bold())
            Form {
                TextField("名称", text: $profile.name, prompt: Text("例如 设计工作站"))
                if !store.devices.cards.isEmpty {
                    Menu("从设备卡片填入地址") {
                        ForEach(store.devices.cards.filter { !$0.places.isEmpty }) { card in
                            Button(card.name) {
                                guard let place = card.places.first else { return }
                                let parts = place.split(separator: ":")
                                profile.name = card.name
                                profile.host = String(parts.first ?? "")
                                ssh = parts.count == 2 ? String(parts[1]) : "22"
                            }
                        }
                    }
                }
                TextField("主机地址", text: $profile.host, prompt: Text("IPv4 或主机名"))
                TextField("SSH 用户", text: $profile.user)
                TextField("SSH 端口", text: $ssh)
                TextField("VNC 端口", text: $vnc)
                Picker("绑定员工", selection: $profile.member) {
                    Text("不绑定").tag(nil as String?)
                    ForEach(store.workspace.employees) { role in Text(role.title).tag(Optional(role.id)) }
                }
            }.textFieldStyle(.roundedBorder)
            Text("员工入口将指向这台电脑。绑定不会改变 Agent 运行位置。").font(.callout).foregroundStyle(Palette.fine)
            if !message.isEmpty { Text(message).foregroundStyle(alertOrange) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    profile.sshPort = Int(ssh) ?? 0
                    profile.vncPort = Int(vnc) ?? 0
                    profile.host = profile.host.trimmingCharacters(in: .whitespacesAndNewlines)
                    profile.user = profile.user.trimmingCharacters(in: .whitespacesAndNewlines)
                    profile.name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    if profile.name.isEmpty { profile.name = profile.host }
                    do { _ = try profile.sshArguments(); save(profile) }
                    catch { message = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width: 440).background(Palette.paper)
        .onAppear { ssh = String(profile.sshPort); vnc = String(profile.vncPort) }
    }
}

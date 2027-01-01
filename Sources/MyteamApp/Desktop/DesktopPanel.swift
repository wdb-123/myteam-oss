import SwiftUI
import MyteamCore
import MyteamDesktop
import Security

/// The visible panel owns the connection. It is never mounted as a retained, hidden page.
struct DesktopPanel: View {
    let store: AppStore
    @AppStorage("myteam.desktop.profiles.v1") private var data = Data()
    @State private var session: DesktopSession
    @State private var selected: DesktopProfile?
    @State private var editing: DesktopProfile?
    @State private var removing: DesktopProfile?
    @State private var loginNotice: String?
    @State private var transport: DesktopTransport = .automatic
    @AppStorage("myteam.desktop.localPointer") private var localPointer = false
    @State private var confirmation = false
    @Environment(DesktopPresentation.self) private var presentation
    @State private var showingControls = false
    @State private var sshManager = false
    @State private var pairing: DesktopProfile?
    @State private var unpairing: DesktopProfile?
    @State private var thumbnails: DesktopThumbnails
    /// In-memory cards for benchmarks. Never written to the user's settings.
    static var fixture: [DesktopProfile]?

    init(store: AppStore, session: DesktopSession = DesktopSession(), selected: DesktopProfile? = nil,
         thumbnails: DesktopThumbnails = DesktopThumbnails()) {
        self.store = store
        _session = State(initialValue: session)
        _selected = State(initialValue: selected)
        _thumbnails = State(initialValue: thumbnails)
    }

    private var profiles: [DesktopProfile] {
        Self.fixture ?? (try? JSONDecoder().decode([DesktopProfile].self, from: data)) ?? []
    }
    private func save(_ list: [DesktopProfile]) {
        guard Self.fixture == nil else { return }
        if let encoded = try? JSONEncoder().encode(list) { data = encoded }
    }
    private func paired(_ profile: DesktopProfile) -> Bool {
        Self.fixture != nil ? profile.os != nil : DesktopPairingFlow.isPaired(profile)
    }
    /// One computer per employee: assigning it here clears that employee's previous computer.
    private func keep(_ updated: DesktopProfile, replacing old: DesktopProfile?) {
        var list = profiles.filter { $0.id != updated.id }
        if let member = updated.member {
            for index in list.indices where list[index].member == member { list[index].member = nil }
        }
        if let old, DesktopKeychain.account(old) != DesktopKeychain.account(updated) {
            forget(old)
        }
        let position = profiles.firstIndex { $0.id == updated.id } ?? list.count
        list.insert(updated, at: min(position, list.count))
        save(list)
    }
    private func add() {
        var profile = DesktopProfile()
        profile.member = store.desktopMember?.id
        pairing = profile
    }
    private func choose(_ profile: DesktopProfile?, direct: Bool = false) {
        session.disconnect()
        loginNotice = nil
        selected = profile
        let fresh = DesktopSession()
        session = fresh
        if let profile {
            let mode = DesktopTransport.load(profile)
            transport = mode
            if direct {
                fresh.reconnect(profile, mode: mode, localPointer: localPointer)
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if !presentation.active {
                header
                if let warning = loginNotice ?? session.credentialNotice {
                    Text(warning).foregroundStyle(alertOrange).scaledFont(.caption)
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
            // Only a paired computer connects on its own; nothing here may open a password or Keychain window.
            if selected == nil, let member = store.desktopMember,
               let profile = profiles.first(where: { $0.member == member.id }), paired(profile) {
                choose(profile, direct: true)
            }
        }
        .sheet(isPresented: $sshManager) {
            SSHManagerSheet(projects: Set(store.workspace.active.compactMap { store.workspace.roles[$0]?.directory }).sorted())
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
                keep(updated, replacing: profile)
                editing = nil
                choose(updated)
            }
        }
        .sheet(item: $pairing) { profile in
            DesktopPairingSheet(store: store, profile: profile) { updated in
                keep(updated, replacing: profiles.first { $0.id == updated.id })
            }
        }
        .alert("撤销「\(unpairing?.name ?? "")」的配对？", isPresented: Binding(get: { unpairing != nil }, set: { if !$0 { unpairing = nil } })) {
            Button("取消", role: .cancel) {}
            Button("撤销配对", role: .destructive) {
                guard let profile = unpairing else { return }
                Task {
                    let remote = await DesktopPairingFlow.unpair(profile)
                    loginNotice = remote ? "已撤销「\(profile.name)」的配对，对方电脑上的授权也已删除。"
                        : "已删除本机密钥。对方离线，请对方在 authorized_keys 中删除含 Myteam-Link 的那一行。"
                    var updated = profile
                    updated.os = nil
                    keep(updated, replacing: profile)
                }
            }
        } message: { Text("删除这台 Mac 的专用密钥，并请求对方电脑删除授权。之后需要重新配对才能免密连接。") }
        .alert("移除电脑？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("取消", role: .cancel) {}
            Button("移除", role: .destructive) {
                guard let profile = removing else { return }
                forget(profile)
                UserDefaults.standard.removeObject(forKey: "myteam.desktop.mode." + profile.id.uuidString)
                save(profiles.filter { $0.id != profile.id })
                if paired(profile) { Task { _ = await DesktopPairingFlow.unpair(profile) } }
            }
        } message: { Text("移除此 Mac 上保存的连接资料、直连密码和配对密钥。对方在线时会一并删除对方电脑上的授权。") }
        .alert("接管 \(selected?.name ?? "") 的键盘和鼠标？", isPresented: $confirmation) {
            Button("取消", role: .cancel) {}
            Button("接管") { session.takeControl() }
        } message: {
            Text("请确认远端用户和自动化程序已停止操作。按 Esc 或离开窗口即可结束接管。")
        }
    }

    private func forget(_ profile: DesktopProfile) {
        UserDefaults.standard.removeObject(forKey: "myteam.desktop.transport." + DesktopKeychain.account(profile))
        DesktopVault.forget(profile)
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
                } else {
                    Button { sshManager = true } label: { Label("SSH 主机", systemImage: "terminal") }
                        .help("管理项目 SSH 主机、远程读写与终端权限")
                    if !profiles.isEmpty {
                        Button(action: add) { Label("添加电脑", systemImage: "plus") }.buttonStyle(SoftButton(strong: true))
                    }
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
                Label("工作桌面", systemImage: "desktopcomputer").scaledFont(.headline).foregroundStyle(Palette.ink)
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 8) {
            Label(session.control ? "正在接管" : "仅查看", systemImage: session.control ? "cursorarrow" : "eye")
                .foregroundStyle(session.control ? alertOrange : Palette.blue)
            if session.control {
                Button("结束接管") { session.releaseControl() }.buttonStyle(SoftButton(strong: true))
            } else if session.mayControl {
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
                    Text(session.control ? "Esc 结束接管" : "Esc 退出全屏").scaledFont(.caption).foregroundStyle(Palette.fine)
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
                        Image(systemName: "display.2").scaledFont(.system(size: 44)).foregroundStyle(Palette.blue)
                        Text("连接工作电脑").scaledFont(.title2.bold())
                        Text("Windows、macOS、Linux 都可以。对方运行一条命令确认一次，以后免密连接，卡片上显示实时画面。")
                        Button("添加第一台电脑", action: add).buttonStyle(SoftButton(strong: true))
                    }.frame(maxWidth: .infinity).multilineTextAlignment(.center).padding(.vertical, 38)
                } else {
                    let list = profiles
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 12)], spacing: 12) {
                        ForEach(list) { profile in
                            let isPaired = paired(profile)
                            DesktopCard(profile: profile,
                                        owner: store.workspace.employees.first(where: { $0.id == profile.member })?.title,
                                        paired: isPaired,
                                        image: thumbnails.images[profile.id],
                                        status: thumbnails.status(profile.id),
                                        open: { choose(profile, direct: true) },
                                        pair: { pairing = profile },
                                        options: { choose(profile) },
                                        edit: { editing = profile },
                                        unpair: { unpairing = profile },
                                        remove: { removing = profile })
                        }
                    }
                    .task(id: list.filter(paired).map(\.id)) { await thumbnails.run(list) }
                }
            }.padding(18)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var setupNote: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label("首次连接", systemImage: "lock.shield").fontWeight(.semibold)
            Text("登录后自动识别 Windows、Linux 或 macOS。首次信任前请核对 SSH 指纹。")
            Text("Linux 可请求安装高速共享组件。使用 VNC 时需在远端开启标准密码认证，桌面端口仅允许远端本机访问。默认仅查看。")
        }.scaledFont(.callout).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true).card()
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
                        if let host = session.detected { Text(host.system.rawValue) }
                        DesktopRates(session: session)
                        Spacer()
                        if case .video = image { Text(session.videoLabel) }
                        Text(session.control ? "Esc 结束接管" : "SSH 加密连接")
                    }.scaledFont(.caption).padding(9)
                }
            }
        } else if session.connecting {
            VStack(spacing: 16) {
                ProgressView()
                Text(session.phase)
                Button("取消连接") { session.disconnect() }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Label("\(profile.user)@\(profile.host) · SSH \(String(profile.sshPort))", systemImage: "lock.fill")
                    DesktopPassword(profile: profile, session: session, mode: $transport, localPointer: $localPointer)
                        .id(profile.id)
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
    @Binding var mode: DesktopTransport
    @Binding var localPointer: Bool
    private enum Action { case initial, verify, pair, owner, install, reuse, legacy }
    @State private var sameComputer: DesktopProfile?
    @State private var action: Action? = .initial
    @State private var host: DesktopHost?
    @State private var ssh = ""
    @State private var password = ""
    @State private var remember = true
    @State private var saved = false
    @State private var editing = false
    @State private var confirming = false
    @State private var pairing = false
    @State private var pairingOwner = false
    @State private var installing = false
    @State private var revealed = false
    @State private var message = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if saved {
                HStack {
                    Label("已记住此电脑的登录信息", systemImage: "key.fill")
                    Spacer()
                    Menu("管理登录") {
                        Button(editing ? "使用已存密码" : "重新验证") {
                            editing.toggle()
                            reset()
                        }
                        Button("忘记密码", role: .destructive) { confirming = true }
                    }.fixedSize()
                }
            }
            if let action {
                HStack {
                    ProgressView().controlSize(.small)
                    switch action {
                    case .reuse, .legacy:
                        Text("SSH 已登录。正在读取 Mac 钥匙串，如有提示请在系统窗口授权。")
                            .fixedSize(horizontal: false, vertical: true)
                    case .install: Text("等待对方同意安装，随后自动校验…")
                    case .pair, .owner: Text("正在配置并验证专用密钥…")
                    case .initial: Text("正在检查登录方式…")
                    case .verify: Text("正在验证 SSH 并识别系统…")
                    }
                    Button(action == .reuse || action == .legacy ? "改为手动输入" : "取消") { self.action = nil }
                }
            } else if saved && !editing {
                options
                Button("直接连接") {
                    mode.save(profile)
                    session.reconnect(profile, mode: mode, localPointer: localPointer)
                }.buttonStyle(SoftButton(strong: true))
            } else if let host {
                HStack {
                    Label("\(host.system.rawValue) · \(ssh.isEmpty ? "SSH 密钥已验证" : "SSH 已登录")", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(Palette.blue)
                    Spacer()
                    Button("更换登录方式", action: reset).buttonStyle(.plain)
                }
                if !ssh.isEmpty && host.linux == .ready {
                    Button("配对我的电脑…") { pairingOwner = true }
                } else if !ssh.isEmpty && (host.system == .linux || host.system == .mac) {
                    Button("为这台 Mac 开启 SSH 免密…") { pairing = true }
                }
                if let linux = host.linux {
                    Text(linux.explanation).scaledFont(.callout).fixedSize(horizontal: false, vertical: true)
                    if linux == .missing || linux == .apt {
                        Button("请求安装 Linux 高速组件…") { installing = true }.buttonStyle(SoftButton(strong: true))
                    }
                }
                options
                if host.system == .linux && host.resolve(mode, port: profile.vncPort) == .video {
                    if host.linux != .paired {
                        Toggle(ssh.isEmpty ? "下次直接请求共享" : "连接成功后将 SSH 密码存入本机钥匙串", isOn: $remember)
                    }
                    Button(host.linux == .paired ? "直连桌面" : "请求共享桌面") {
                        mode.save(profile)
                        let login = DesktopCredentials(vnc: "", ssh: ssh.isEmpty ? nil : ssh, linuxVideo: true)
                        session.connect(profile, login: login, remember: remember && host.linux != .paired, mode: mode, host: host, localPointer: false)
                    }.buttonStyle(SoftButton(strong: true))
                } else {
                    desktopLogin
                }
            } else {
                Text("SSH 登录").fontWeight(.semibold)
                SecureField("输入 SSH 密码，使用已有密钥请留空", text: $ssh)
                    .textFieldStyle(.roundedBorder).onSubmit { action = .verify }
                Text("只验证这台电脑。SSH 密码与桌面密码可以不同。").scaledFont(.caption).foregroundStyle(Palette.fine)
                Button("验证并继续") { action = .verify }.buttonStyle(SoftButton(strong: true))
            }
            if !message.isEmpty { Text(message).scaledFont(.callout).foregroundStyle(alertOrange).fixedSize(horizontal: false, vertical: true) }
        }
        .task(id: action) { if let action { await perform(action) } }
        .alert("向 Linux 桌面发出安装请求？", isPresented: $installing) {
            Button("取消", role: .cancel) {}
            Button("发送请求") { action = .install }
        } message: {
            Text("目标 \(profile.user)@\(profile.host)。对方在桌面同意后才上传并安装到 ~/.local/share/myteam-desktop/host.py。不会改显卡驱动或设置开机自启。")
        }
        .alert("这是你自己的 Linux 电脑吗？", isPresented: $pairingOwner) {
            Button("取消", role: .cancel) {}
            Button("配对并验证") { action = .owner }
        } message: {
            Text("为 \(profile.user)@\(profile.host) 添加这台 Mac 的专用公钥。以后无需现场确认即可查看和接管已解锁的桌面。密钥不允许终端或端口转发。在 Linux 顶栏「共享中」可随时撤销。")
        }
        .alert("允许这台 Mac 免密连接？", isPresented: $pairing) {
            Button("取消", role: .cancel) {}
            Button("添加并验证公钥") { action = .pair }
        } message: {
            Text("将为 \(profile.user)@\(profile.host) 生成专用密钥，只把公钥追加到该用户的 ~/.ssh/authorized_keys。限系统识别、桌面转发及请求共享，私钥留在本机。VNC 仍需独立认证。移除电脑不会撤销远端公钥。")
        }
        .alert("忘记这台电脑的连接密码？", isPresented: $confirming) {
            Button("取消", role: .cancel) {}
            Button("忘记密码", role: .destructive) {
                Task {
                    do {
                        try await DesktopKeychain.shared.forget(profile)
                        DesktopVault.forget(profile)
                        saved = false
                        reset()
                    } catch { message = error.localizedDescription }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in revealed = false }
        .onDisappear { revealed = false }
    }

    @ViewBuilder private var options: some View {
        let info = host ?? session.detected
        let selected = info?.resolve(mode, port: profile.vncPort)
        HStack {
            Text("传输方式")
            Spacer()
            Picker("传输方式", selection: $mode) {
                ForEach(DesktopTransport.allCases, id: \.self) { option in
                    if option != .video || info?.linux == .ready || info?.linux == .paired || (profile.vncPort == 5900 && info?.system != .linux && info?.system != .mac) {
                        Text(option == .video && info?.system == .linux ? "高速 · H.264" : option.rawValue).tag(option)
                    }
                }
            }.labelsHidden().fixedSize()
        }
        if let selected {
            Text(selected == .video ? (info?.system == .linux ? "Linux · H.264，优先使用 NVIDIA 硬件编码" : "Windows · 硬件编码，连接远端本机端口 5901") :
                 "\(selected.rawValue) · 通过 SSH 连接远端本机端口 \(profile.vncPort)")
                .scaledFont(.callout).foregroundStyle(Palette.fine)
        } else if mode == .automatic {
            Text("优先使用可用的高速组件，其他情况选择 VNC。")
                .scaledFont(.caption).foregroundStyle(Palette.fine)
        }
        if info?.system != .linux && (selected == .video || (selected == nil && mode == .video)) {
            Toggle("使用 Mac 本地指针 · 节省带宽", isOn: $localPointer)
        }
    }

    @ViewBuilder private var desktopLogin: some View {
        HStack {
            Text(host?.system == .windows ? "TightVNC 密码" : "桌面密码（VNC）").fontWeight(.medium)
            Spacer()
            if let sameComputer {
                Button(sameComputer == profile ? "使用已保存的桌面密码连接" : "用「\(sameComputer.name)」的桌面密码连接") { action = .reuse }
                    .buttonStyle(SoftButton(strong: true))
            } else {
                Button("从旧钥匙串填入") { revealed = false; action = .legacy }
            }
        }
        if let sameComputer, sameComputer != profile {
            Text("与「\(sameComputer.name)」的 SSH 主机指纹、账号和端口一致。可直接使用已保存的桌面密码。")
                .scaledFont(.caption).foregroundStyle(Palette.fine)
        }
        if ssh.isEmpty && DesktopSSH.hasOwnerKey(profile) {
            Text("已配对。macOS 屏幕共享和 Windows VNC 还会核对自己的桌面密码：只需输入这一次，Myteam 记在本机，以后不再询问。")
                .scaledFont(.caption).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            Group {
                if revealed { TextField("输入桌面密码", text: $password) }
                else { SecureField("输入桌面密码", text: $password) }
            }.textFieldStyle(.roundedBorder).onSubmit(submit)
            Button { revealed.toggle() } label: {
                Label(revealed ? "隐藏密码" : "显示密码", systemImage: revealed ? "eye.slash" : "eye").labelStyle(.iconOnly)
            }
        }
        if !password.isEmpty && (password.utf8.count > 8 || !password.utf8.allSatisfy({ (32...126).contains($0) })) {
            Text("这里填远端设置的 VNC 桌面密码，最多 8 位。SSH 已登录，无需重复填写系统密码。")
                .foregroundStyle(alertOrange).scaledFont(.callout)
        }
        if !ssh.isEmpty && ssh.utf8.count <= 8 {
            Button("与 SSH 密码相同") { revealed = false; password = ssh }
        }
        Toggle(ssh.isEmpty ? "记住桌面密码，下次直连" : "登录成功后用 Mac 钥匙串记住两个密码", isOn: $remember)
        Button("连接并查看", action: submit).buttonStyle(SoftButton(strong: true)).disabled(password.isEmpty)
    }

    private func reset() {
        host = nil
        sameComputer = nil
        ssh = ""
        password = ""
        message = ""
        revealed = false
        session.clearError()
    }

    private func perform(_ task: Action) async {
        defer { if !Task.isCancelled { action = nil } }
        message = ""
        if task == .initial {
            saved = DesktopSSH.hasOwnerKey(profile) ? DesktopVault.load(profile) != nil : await DesktopKeychain.shared.has(profile)
            guard !Task.isCancelled else { return }
            if session.error != nil { editing = true; return }
            if saved { return }
        }
        session.clearError()
        do {
            if task == .legacy {
                let device = profile
                let value = try await DesktopKeychainReader.shared.read { Self.lookup(device) }
                try Task.checkCancellation()
                guard action == task else { return }
                if let value { password = value }
                else { message = "未能读取旧钥匙串，请手动输入桌面密码。" }
            } else if task == .reuse, let sameComputer, let host, host.system == .windows {
                let desktop = try await DesktopKeychain.shared.desktopPassword(from: sameComputer, for: profile)
                try Task.checkCancellation()
                guard action == task else { return }
                let login = DesktopCredentials(vnc: desktop, ssh: ssh.isEmpty ? nil : ssh)
                mode.save(profile)
                session.connect(profile, login: login, remember: remember, mode: mode, host: host, localPointer: localPointer)
            } else if task == .install, var info = host, info.linux == .missing || info.linux == .apt {
                info.linux = try await LinuxDesktopPackage().install(profile, password: ssh.isEmpty ? nil : ssh)
                try Task.checkCancellation()
                host = info
                mode = .automatic
            } else if (task == .pair || task == .owner), var info = host {
                try await DesktopSSH.pair(profile, system: info.system, password: ssh, owner: task == .owner)
                try Task.checkCancellation()
                ssh = ""
                if task == .owner {
                    info.linux = .paired
                    host = info
                    mode = .automatic
                    mode.save(profile)
                }
            } else {
                let result = try await DesktopSSH.inspect(profile, password: ssh.isEmpty ? nil : ssh, interactive: task == .verify)
                let match = result.system == .windows ? await DesktopKeychain.shared.matchingDesktop(profile) : nil
                try Task.checkCancellation()
                sameComputer = match
                if mode == .video && result.resolve(mode, port: profile.vncPort) != .video { mode = .automatic }
                host = result
                if task == .verify, let tight = result.tight { open(result, tight) }
            }
        } catch {
            guard !Task.isCancelled else { return }
            if task == .initial && error.localizedDescription.contains("SSH 登录失败") {
                message = "未找到可直接登录的密钥。请先输入一次 SSH 密码，或留空解锁已有密钥。"
            } else if task == .pair {
                message = "未能确认免密登录，可继续用密码连接。\(error.localizedDescription)"
            } else { message = error.localizedDescription }
        }
    }

    /// Windows: SSH already proved who the user is, so use TightVNC's own password instead of asking for it.
    private func open(_ result: DesktopHost, _ tight: DesktopHost.TightVNC) {
        switch tight {
        case .password(let secret):
            password = secret
            submit()
        case .loopbackBlocked(let secret):
            if let secret { password = secret }
            message = "TightVNC 不允许本机回环连接，Myteam 经 SSH 过来的连接会被拒绝。这个 SSH 账户没有权限修改：请在 Windows 托盘 TightVNC → 设置 → Access Control 勾选「Allow loopback connections」，或用管理员账户登录 SSH 后重新验证。"
        case .missing:
            message = "这台 Windows 没有找到 TightVNC。请先安装 TightVNC 2.x（服务方式），再重新验证。"
        case .noPassword:
            message = "TightVNC 还没有设置主密码，或这个 SSH 账户读不到。请在 Windows 托盘 TightVNC → 设置 → Server → Primary password 设置一个，再填在下面。"
        case .noAuth:
            message = "TightVNC 关闭了密码认证，Myteam 需要开启它。请在 TightVNC → 设置 → Server 勾选「Require VNC authentication」并设置主密码。"
        }
    }

    private func submit() {
        guard let host, !password.isEmpty else { return }
        let login = DesktopCredentials(vnc: password, ssh: ssh.isEmpty ? nil : ssh)
        do { try login.validate() } catch { message = error.localizedDescription; return }
        mode.save(profile)
        session.connect(profile, login: login, remember: remember, mode: mode, host: host, localPointer: localPointer)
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
                    } else if case .video = session.frame, session.detected?.system == .windows {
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
    let store: AppStore
    @State var profile: DesktopProfile
    let save: (DesktopProfile) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var message = ""
    @State private var ssh = ""
    @State private var vnc = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("工作电脑").scaledFont(.title2.bold())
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
                TextField("SSH 用户", text: $profile.user, prompt: Text("远端登录名，例如 alex"))
                TextField("SSH 端口", text: $ssh)
                TextField("VNC 端口", text: $vnc)
                Picker("绑定员工", selection: $profile.member) {
                    Text("不绑定").tag(nil as String?)
                    ForEach(store.workspace.employees) { role in Text(role.title).tag(Optional(role.id)) }
                }
            }.textFieldStyle(.roundedBorder)
            Text("员工入口将指向这台电脑。绑定不会改变 Agent 运行位置。").scaledFont(.callout).foregroundStyle(Palette.fine)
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

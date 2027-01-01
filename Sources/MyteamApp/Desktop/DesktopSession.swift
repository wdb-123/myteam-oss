import AppKit
import CoreMedia
import MyteamCore
import MyteamDesktop
import Observation

/// SSH_ASKPASS launches this same signed executable. No password is passed in arguments or environment.
@MainActor func desktopPasswordPrompt() {
    let parent = getppid()
    var path = [CChar](repeating: 0, count: 4096)
    guard proc_pidpath(parent, &path, UInt32(path.count)) > 0,
          path.withUnsafeBufferPointer({ String(cString: $0.baseAddress!) }) == "/usr/bin/ssh" else { exit(1) }
    let env = ProcessInfo.processInfo.environment
    guard let login = env["MYTEAM_DESKTOP_LOGIN"], let prompt = CommandLine.arguments.last else { exit(1) }
    if DesktopAskpass.matches(prompt, login: login) {
        guard let path = env[DesktopAskpass.variable], let data = DesktopAskpass.receive(path),
              getppid() == parent else { exit(1) }
        FileHandle.standardOutput.write(data)
        return
    }
    // OpenSSH requests host confirmation separately. Never send a credential here.
    if let port = env["MYTEAM_DESKTOP_TRUST"],
       let fingerprint = DesktopAskpass.hostFingerprint(prompt) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let alert = NSAlert()
        alert.messageText = "首次连接，核对 SSH 主机指纹"
        alert.informativeText = "\(login) · 端口 \(port)\n\n\(fingerprint)\n\n请与远端管理员或主机控制台核对。信任后将写入本机 SSH 已知主机列表。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "指纹一致，信任")
        app.activate(ignoringOtherApps: true)
        let timer = Timer(timeInterval: 0.5, repeats: true) { _ in if getppid() != parent { exit(1) } }
        RunLoop.main.add(timer, forMode: .modalPanel)
        defer { timer.invalidate() }
        guard alert.runModal() == .alertSecondButtonReturn, getppid() == parent else { exit(1) }
        FileHandle.standardOutput.write(Data("yes\n".utf8))
        return
    }
    guard prompt.hasPrefix("Enter passphrase for key "), env[DesktopAskpass.variable] == nil else { exit(1) }
    let application = NSApplication.shared
    application.setActivationPolicy(.accessory)
    let alert = NSAlert()
    alert.messageText = "Myteam · 解锁 SSH 私钥"
    alert.informativeText = "连接 " + login
    let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 26))
    field.placeholderString = "私钥口令，仅用于这次连接"
    alert.accessoryView = field
    alert.window.initialFirstResponder = field
    alert.addButton(withTitle: "连接")
    alert.addButton(withTitle: "取消")
    application.activate(ignoringOtherApps: true)
    let timer = Timer(timeInterval: 0.5, repeats: true) { _ in
        if getppid() != parent { exit(1) }
    }
    RunLoop.main.add(timer, forMode: .modalPanel)
    defer { timer.invalidate() }
    guard alert.runModal() == .alertFirstButtonReturn, getppid() == parent else { exit(1) }
    FileHandle.standardOutput.write(Data((field.stringValue + "\n").utf8))
}

@MainActor @Observable final class DesktopSession {
    private(set) var frame: DesktopImage?
    private(set) var connecting = false
    private(set) var detected: DesktopHost?
    private(set) var phase = ""
    func clearError() { error = nil }
    private(set) var error: String?
    private(set) var control = false
    private(set) var mayControl = true
    private(set) var videoLabel = ""
    private(set) var credentialNotice: String?
    @ObservationIgnored private var askpass: DispatchSourceRead?
    @ObservationIgnored private var pendingSave: (DesktopProfile, DesktopCredentials)?
    @ObservationIgnored private var lookup: Task<Void, Never>?
    private(set) var receivedFrames = 0
    private(set) var receivedBytes = 0
    @ObservationIgnored private(set) var latestVideo: VideoSurface?
    @ObservationIgnored private(set) var videoLink: DesktopLink?
    @ObservationIgnored private(set) var skippedSurfaces = 0
    @ObservationIgnored weak var screen: RemoteScreen?
    @ObservationIgnored private var ssh: Process?
    @ObservationIgnored private var writer: FileHandle?
    @ObservationIgnored private let output = DispatchQueue(label: "Myteam.desktop.write")
    @ObservationIgnored private var timeout: Task<Void, Never>?
    @ObservationIgnored private var pressed = Set<UInt32>()
    @ObservationIgnored private var pointer = (0,0)
    @ObservationIgnored private var buttons: UInt8 = 0

    /// Only installed on a separate, view-only phone session.
    @ObservationIgnored var forwardVideo: DesktopChannel?

    init(frame: DesktopImage? = nil) { self.frame = frame }

    func reconnect(_ profile: DesktopProfile, mode: DesktopTransport, localPointer: Bool, viewer: Bool = false) {
        disconnect()
        error = nil
        connecting = true
        phase = "正在检查登录方式…"
        lookup = Task { [weak self] in
            do {
                if DesktopSSH.hasOwnerKey(profile) {
                    let info = try await DesktopSSH.inspect(profile, password: nil, interactive: false, viewer: viewer)
                    try Task.checkCancellation()
                    if info.linux == .paired, mode == .automatic || mode == .video {
                        self?.connect(profile, login: .init(vnc: "", ssh: nil, linuxVideo: true),
                                      remember: false, mode: mode, host: info, localPointer: false)
                        return
                    }
                    if info.system == .linux, info.linux != .ready, info.linux != .paired, mode == .video {
                        throw ClientError(info.linux?.explanation ?? "无法验证配对，请重新配对。")
                    }
                    // macOS, Windows and VNC: the paired key opens SSH; the desktop service still checks
                    // its own password, which is asked once in Myteam and then read from the vault.
                    // Never read the Keychain here: macOS may show its approval window even for a "no UI" query.
                    if viewer, info.system == .linux, let status = info.linux, status != .paired {
                        throw ClientError(status.explanation)
                    }
                    let vnc = DesktopVault.load(profile)
                    try Task.checkCancellation()
                    guard let self, let vnc else {
                        self?.detected = info
                        self?.connecting = false
                        return
                    }
                    self.connect(profile, login: .init(vnc: vnc, ssh: nil), remember: false,
                                 mode: mode, host: info, localPointer: localPointer)
                    return
                }
                guard !viewer else { throw ClientError("请在 Mac 工作桌面重新配对这台电脑。") }
                self?.phase = "正在读取已保存的登录信息…"
                let login = try await DesktopKeychain.shared.load(profile)
                guard let self, !Task.isCancelled else { return }
                guard let login else { self.connecting = false; return }
                self.phase = "正在识别远端系统…"
                let info = try await DesktopSSH.inspect(profile, password: login.ssh, interactive: false)
                try Task.checkCancellation()
                self.connect(profile, login: login, remember: false, mode: mode, host: info, localPointer: localPointer)
            } catch {
                guard !Task.isCancelled else { return }
                self?.connecting = false
                self?.error = error.localizedDescription
            }
        }
    }

    private func authenticated() {
        askpass?.cancel()
        askpass = nil
        guard let (profile, login) = pendingSave else { return }
        pendingSave = nil
        if DesktopSSH.hasOwnerKey(profile), login.ssh == nil, login.linuxVideo != true {
            // Paired: only the desktop password is left to remember, and it never goes to the Keychain.
            do { try DesktopVault.save(login.vnc, for: profile) }
            catch { credentialNotice = error.localizedDescription }
            return
        }
        Task {
            do { try await DesktopKeychain.shared.save(login, for: profile) }
            catch { credentialNotice = error.localizedDescription }
        }
    }

    func connect(_ profile: DesktopProfile, login: DesktopCredentials, remember: Bool,
                 mode: DesktopTransport, host: DesktopHost, localPointer: Bool) {
        let resolved = host.resolve(mode, port: profile.vncPort)
        let video = resolved == .video, compact = resolved == .compact
        let linux = video && host.system == .linux
        disconnect()
        error = nil
        credentialNotice = nil
        detected = host
        phase = host.linux == .paired ? "正在连接已配对的 Linux 桌面…" :
            (linux ? "正在等待 Linux 桌面用户确认共享…" : "\(host.system.rawValue) · 正在连接\(resolved.rawValue)…")
        do {
            try login.validate()
            if !linux && login.linuxVideo == true { throw ClientError("当前未使用 Linux 高速组件，请重新验证并输入 VNC 密码。") }
            let password = login.vnc
            let process = Process(), input = Pipe(), screen = Pipe(), diagnostics = Pipe()
            let args = try linux ? profile.sshOptions() + [profile.host, LinuxDesktopPackage.launch] : profile.sshArguments(video: video)
            process.arguments = DesktopSSH.authentication(profile, password: login.ssh) + args
            process.standardInput = input
            process.standardOutput = screen
            process.standardError = diagnostics
            let write = input.fileHandleForWriting, queue = output
            _ = fcntl(write.fileDescriptor, F_SETNOSIGPIPE, 1)
            askpass = try DesktopSSH.start(process, profile: profile, password: login.ssh)
            if remember { pendingSave = (profile, login) }
            mayControl = !linux
            videoLabel = video ? "H.264 · GPU" : ""
            ssh = process
            writer = write
            connecting = true
            timeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(linux ? 80 : 60))
                guard let self, !Task.isCancelled, self.ssh === process, self.connecting else { return }
                self.disconnect()
                self.error = video ? "GPU 画面超时，请尝试 VNC 流畅。" : "未收到桌面画面，请检查远端 VNC 服务。"
            }
            let reader = screen.fileHandleForReading, stderr = diagnostics.fileHandleForReading
            let forward = forwardVideo
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                var chunk = [UInt8](repeating: 0, count: 65536)
                let stream = DesktopStream(receive: {
                    let count = Darwin.read(reader.fileDescriptor, &chunk, chunk.count)
                    guard count > 0 else { return Data() }
                    return chunk.withUnsafeBytes { Data(bytes: $0.baseAddress!, count: count) }
                }, send: { message in
                    try queue.sync { try write.write(contentsOf: message) }
                })
                do {
                    if linux {
                        let capabilities = try stream.startLinux()
                        DispatchQueue.main.async { [weak self] in
                            guard let self, self.ssh === process else { return }
                            self.mayControl = capabilities.mayControl
                            self.videoLabel = capabilities.gpu ? "H.264 · NVENC" : "H.264 · CPU"
                        }
                    } else {
                        try stream.start(password: password, compact: compact, video: video, localPointer: localPointer)
                    }
                    if let forward {
                        guard video else { throw ClientError("该设备仅提供预览。") }
                        try stream.startVideo()
                        var configured = false
                        defer { forward.cancel() }
                        while process.isRunning {
                            let packet = try stream.videoPacket()
                            if packet.configuration {
                                let size = CMVideoFormatDescriptionGetDimensions(try DesktopChannel.format(packet.data))
                                guard size.width == stream.desktopSize.width, size.height == stream.desktopSize.height else {
                                    throw ClientError("视频尺寸不匹配。")
                                }
                                if !configured {
                                    DispatchQueue.main.async { [weak self] in
                                        guard let self, self.ssh === process else { return }
                                        self.timeout?.cancel()
                                        self.connecting = false
                                        self.receivedFrames = 1
                                    }
                                    configured = true
                                }
                            }
                            guard configured else { throw ClientError("缺少视频配置。") }
                            forward.send(packet.configuration ? .avc : .picture, packet.data)
                        }
                        throw ClientError("视频已断开。")
                    }
                    let decoder = video ? try DesktopVideo(stream) : nil
                    let link = stream.link
                    let slot = DesktopPresentationSlot<(VideoSurface, Int, Int)>()
                    var count = 0
                    while process.isRunning {
                        if let decoder {
                            let surface = try decoder.next()
                            count += 1
                            guard slot.offer((surface, stream.bytesReceived, count)) else { continue }
                            DispatchQueue.main.async { [weak self] in
                                guard let (latest, bytes, index) = slot.take(), let self, self.ssh === process else { return }
                                if self.frame == nil {
                                    self.authenticated()
                                    self.connecting = false
                                    self.timeout?.cancel()
                                    self.videoLink = link
                                    self.frame = .video(latest)
                                }
                                self.latestVideo = latest
                                self.skippedSurfaces += index - self.receivedFrames - 1
                                self.receivedFrames = index
                                self.receivedBytes = bytes
                                self.screen?.present(latest)
                            }
                            continue
                        }
                        let image = DesktopImage.bitmap(try stream.nextFrame())
                        let received = stream.bytesReceived
                        let current = DispatchQueue.main.sync { [weak self] in
                            guard let self, self.ssh === process else { return false }
                            self.connecting = false
                            self.timeout?.cancel()
                            self.frame = image
                            self.receivedFrames += 1
                            self.receivedBytes = received
                            return true
                        }
                        guard current else { break }
                    }
                    throw ClientError("远程连接已结束。")
                } catch {
                    if process.isRunning { process.terminate() }
                    let details = String(decoding: (try? stderr.readToEnd()) ?? Data(), as: UTF8.self)
                    let forwarding = Self.forwardingFailed(details)
                    let message = Self.explain(details, fallback: error.localizedDescription, video: video, host: host, port: profile.vncPort)
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.ssh === process else { return }
                        if forward == nil && mode == .automatic && video && !linux && forwarding && self.connecting {
                            self.connect(profile, login: login, remember: remember, mode: .fast,
                                         host: host, localPointer: localPointer)
                            self.credentialNotice = "GPU 服务已停止，已切换到 VNC。"
                            return
                        }
                        self.disconnect()
                        self.error = message
                    }
                }
            }
        } catch { self.error = error.localizedDescription }
    }

    nonisolated static func forwardingFailed(_ text: String) -> Bool {
        !text.contains("administratively prohibited") &&
        (text.contains("stdio forwarding failed") || text.contains("open failed"))
    }

    nonisolated static func explain(_ text: String, fallback: String, video: Bool = false,
                                    host: DesktopHost = .init(system: .unknown), port: Int = 5900) -> String {
        if text.contains("REMOTE HOST IDENTIFICATION") || text.contains("has changed") {
            return "SSH 主机指纹已变更，已停止连接。请独立核实后再更新本机信任记录。"
        }
        if text.contains("Host key verification failed") {
            return "尚未信任主机。请点「验证并继续」核对 SSH 指纹。"
        }
        if text.contains("Permission denied") { return "SSH 登录失败，请核对用户名、SSH 密码或密钥。" }
        if text.contains("administratively prohibited") { return "这台主机未允许 SSH 端口转发。" }
        if forwardingFailed(text) {
            return video ? "SSH 已连通，但 Windows 极速服务 5901 不可用。请选择自动或 VNC。" : host.unavailable(port)
        }
        if text.contains("connect to host") || text.contains("Could not resolve") { return "无法连接 SSH 主机，请检查地址、端口和网络。" }
        return fallback
    }

    func disconnect() {
        releaseControl()
        lookup?.cancel()
        lookup = nil
        askpass?.cancel()
        askpass = nil
        pendingSave = nil
        timeout?.cancel()
        timeout = nil
        let old = ssh
        ssh = nil
        connecting = false
        frame = nil
        latestVideo = nil
        videoLink = nil
        skippedSurfaces = 0
        screen = nil
        receivedFrames = 0
        receivedBytes = 0
        writer = nil
        if let old, old.isRunning {
            // Flush releases before closing; do not wait on the UI thread for a blocked pipe.
            output.async { if old.isRunning { old.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) {
                if old.isRunning { old.terminate() }
            }
        }
    }

    func takeControl() { if frame != nil && mayControl { control = true } }
    func releaseControl() {
        guard control else { return }
        for symbol in pressed { send(RemoteInput.key(symbol, down: false)) }
        if buttons != 0 { send(RemoteInput.pointer(x: pointer.0, y: pointer.1, mask: 0)) }
        pressed.removeAll()
        buttons = 0
        control = false
    }
    func isPressed(_ symbol: UInt32) -> Bool { pressed.contains(symbol) }
    func key(_ symbol: UInt32, _ down: Bool) {
        guard control else { return }
        if down { pressed.insert(symbol) } else if pressed.remove(symbol) == nil { return }
        send(RemoteInput.key(symbol, down: down))
    }
    func move(_ x: Int, _ y: Int, mask: UInt8) {
        guard control, let frame, x >= 0, y >= 0, x < frame.width, y < frame.height else { return }
        pointer = (x,y)
        buttons = mask
        send(RemoteInput.pointer(x: x, y: y, mask: mask))
    }
    /// Set while the remote operator runs. The owner's first click or key on the view calls it.
    @ObservationIgnored var ownerTouched: (() -> Void)?
    /// The operator writes only while the channel allows control and the owner is not controlling.
    var operatorMayAct: Bool { frame != nil && mayControl && !control && ssh?.isRunning == true }
    var operatorBlocker: String? {
        if frame == nil || ssh?.isRunning != true { return "远程画面还没连上。连上后点「继续让 AI 做」。" }
        if !mayControl { return "远端只允许查看，AI 不能操作。请用配对直连，并确认远端装了 libXtst。" }
        if control { return "你正在操作远程电脑。交还后点「继续让 AI 做」。" }
        return nil
    }
    func operatorSend(_ data: Data) -> Bool {
        guard operatorMayAct else { return false }
        send(data)
        return true
    }
    private func send(_ data: Data) {
        guard let writer, let ssh else { return }
        output.async { if ssh.isRunning { try? writer.write(contentsOf: data) } }
    }
}

import AppKit
import MyteamCore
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
    // Never use the account password for private keys, password changes or host trust.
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
    private(set) var error: String?
    private(set) var control = false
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

    init(frame: DesktopImage? = nil) { self.frame = frame }

    func reconnect(_ profile: DesktopProfile, compact: Bool, video: Bool, localPointer: Bool) {
        disconnect()
        error = nil
        connecting = true
        lookup = Task { [weak self] in
            do {
                let login = try await DesktopKeychain.shared.load(profile)
                guard let self, !Task.isCancelled else { return }
                self.connecting = false
                guard let login else { return }
                self.connect(profile, login: login, remember: false, compact: compact,
                             video: video, localPointer: localPointer)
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
        Task {
            do { try await DesktopKeychain.shared.save(login, for: profile) }
            catch { credentialNotice = error.localizedDescription }
        }
    }

    func connect(_ profile: DesktopProfile, login: DesktopCredentials, remember: Bool,
                 compact: Bool = false, video: Bool = false, localPointer: Bool = false) {
        disconnect()
        error = nil
        credentialNotice = nil
        do {
            try login.validate()
            let password = login.vnc
            let process = Process(), input = Pipe(), screen = Pipe(), diagnostics = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
            let args = try profile.sshArguments(video: video)
            process.arguments = login.ssh == nil ? ["-o", "PasswordAuthentication=no"] + args : args
            var env = ProcessInfo.processInfo.environment
            env["SSH_ASKPASS"] = Bundle.main.executablePath
            env["SSH_ASKPASS_REQUIRE"] = "force"
            env["MYTEAM_DESKTOP_LOGIN"] = "\(profile.user)@\(profile.host.lowercased())"
            let endpoint = try login.ssh.map { _ in try DesktopAskpass.listen() }
            env[DesktopAskpass.variable] = endpoint?.path
            env["LC_ALL"] = "C"
            process.environment = env
            process.standardInput = input
            process.standardOutput = screen
            process.standardError = diagnostics
            let write = input.fileHandleForWriting, queue = output
            _ = fcntl(write.fileDescriptor, F_SETNOSIGPIPE, 1)
            do { try process.run() } catch {
                if let endpoint { close(endpoint.socket); unlink(endpoint.path) }
                throw error
            }
            if let endpoint, let secret = login.ssh {
                askpass = DesktopAskpass.serve(endpoint, ssh: process.processIdentifier, password: secret)
            }
            if remember { pendingSave = (profile, login) }
            ssh = process
            writer = write
            connecting = true
            timeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(60))
                guard let self, !Task.isCancelled, self.ssh === process, self.connecting else { return }
                self.disconnect()
                self.error = "未收到桌面画面，请检查 SSH 登录及 VNC 服务。"
            }
            let reader = screen.fileHandleForReading, stderr = diagnostics.fileHandleForReading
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
                    try stream.start(password: password, compact: compact, video: video, localPointer: localPointer)
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.ssh === process else { return }
                        self.authenticated()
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
                    let reason = Self.explain(details, fallback: error.localizedDescription)
                    let message = video ? reason + " 请确认 Windows 已打开 MyteamVideoHost，或切换到 VNC。" : reason
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.ssh === process else { return }
                        self.disconnect()
                        self.error = message
                    }
                }
            }
        } catch { self.error = error.localizedDescription }
    }

    nonisolated static func explain(_ text: String, fallback: String) -> String {
        if text.contains("Host key verification failed") || text.contains("REMOTE HOST IDENTIFICATION") {
            return "未信任主机或主机密钥已变更。请先在终端核实 SSH 指纹。"
        }
        if text.contains("Permission denied") { return "SSH 登录失败，请核对用户名。如果两处密码不同，请选择「分别输入」。" }
        if text.contains("administratively prohibited") { return "这台主机未允许 SSH 端口转发。" }
        if text.contains("stdio forwarding failed") || text.contains("open failed") {
            return "SSH 已连通，但远端本机 VNC 服务不可用，请检查服务及端口。"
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

    func takeControl() { if frame != nil { control = true } }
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
    private func send(_ data: Data) {
        guard let writer, let ssh else { return }
        output.async { if ssh.isRunning { try? writer.write(contentsOf: data) } }
    }
}

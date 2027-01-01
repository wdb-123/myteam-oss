import SwiftUI
import MyteamCore
import MyteamDesktop

/// Exercise the local window and input state without a network connection or changing Spaces.
@MainActor private final class DesktopTestWindow: NSWindow {
    var changes = 0
    var full = false
    override var styleMask: NSWindow.StyleMask {
        get { full ? super.styleMask.union(.fullScreen) : super.styleMask }
        set { super.styleMask = newValue }
    }
    override func toggleFullScreen(_ sender: Any?) {
        full.toggle()
        changes += 1
    }
}

@MainActor func verifyDesktopPresentation() async {
    verifyDesktopCredentials()
    await verifyDesktopKeychainWait()
    try! verifyDesktopSetup()
    try! verifyPhoneImage()
    let window = DesktopTestWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 460),
                                   styleMask: .borderless, backing: .buffered, defer: false)
    let mode = DesktopPresentation()
    let idle = DesktopSession()
    mode.enter(window, session: idle)
    precondition(!mode.active && window.changes == 0)
    var data = Data("RFB 003.008\n".utf8) + Data([1, 2]) + Data(0...15)
    data += Data([0,0,0,0, 0,2,0,2]) + Data(count: 20)
    data += Data([0,0,0,1, 0,0,0,0, 0,2,0,2]) + Data(count: 20)
    let stream = DesktopStream(receive: { defer { data.removeAll() }; return data }, send: { _ in })
    try! stream.start(password: "test")
    let session = DesktopSession(frame: .bitmap(try! stream.nextFrame()))
    let store = AppStore(storage: nil)
    var profile = DesktopProfile()
    profile.name = "Windows 工作站 · 远程测试电脑"
    let panel = DesktopPanel(store: store, session: session, selected: profile).environment(mode)
        .scaledFont(.system(size: 13)).foregroundStyle(Palette.ink).environment(\.colorScheme, .light)
    let host = NSHostingView(rootView: panel)
    window.contentView = host
    window.ignoresMouseEvents = true
    window.alphaValue = 0
    window.orderFrontRegardless()
    defer { window.orderOut(nil) }

    @MainActor func layout(_ width: CGFloat, _ name: String) async {
        window.setContentSize(NSSize(width: width, height: 460))
        try? await Task.sleep(for: .milliseconds(100))
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        print("Desktop", name, "host", host.bounds.size, "screen", session.screen?.bounds.size as Any, "insets", host.safeAreaInsets)
        fflush(stdout)
        if let path = ProcessInfo.processInfo.environment["MYTEAM_DESKTOP_PREVIEWS"],
           let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path).appendingPathComponent(name + ".png"))
        }
    }
    await layout(820, "view")
    guard let screen = session.screen else { preconditionFailure("missing remote viewport") }
    session.takeControl()
    await layout(510, "control")
    precondition(screen.bounds.height >= 365, "only one toolbar and one status bar should occupy space")
    mode.enter(window, session: session)
    await layout(820, "fullscreen")
    precondition(mode.active && window.full && session.control)
    precondition(screen === session.screen && screen.bounds.size == host.bounds.size)

    mode.escape(session)
    precondition(mode.active && !session.control)
    mode.escape(session)
    await layout(820, "restore")
    precondition(!mode.active && !window.full && window.changes == 2 && session.frame != nil)
    precondition(screen === session.screen && screen.bounds.height < host.bounds.height)
    window.full = true
    mode.enter(window, session: session)
    mode.exit()
    precondition(!mode.active && window.full && window.changes == 2)
    window.full = false
    mode.enter(window, session: session)
    window.full = false
    mode.didExit(window)
    precondition(!mode.active && window.changes == 3)
    print("PASS: desktop fullscreen preserves session, Esc releases control first, native exit and existing fullscreen")
}

private func verifyDesktopKeychainWait() async {
    let reader = DesktopKeychainReader()
    let gate = DispatchSemaphore(value: 0)
    defer { gate.signal() }
    do {
        _ = try await reader.read(timeout: .milliseconds(40)) {
            _ = gate.wait(timeout: .now() + 2)
            return "late"
        }
        preconditionFailure("blocked reader did not time out")
    } catch { precondition(error.localizedDescription.contains("超时")) }
    do {
        _ = try await reader.read { 2 }
        preconditionFailure("stacked a second prompt")
    } catch { precondition(error.localizedDescription.contains("上一次")) }
    gate.signal()
    for _ in 0..<100 {
        if let next = try? await reader.read(timeout: .seconds(1), { 3 }) {
            precondition(next == 3)
            let missing: String? = try! await reader.read { nil as String? }
            precondition(missing == nil)
            print("PASS: keychain timeout, no duplicate reads, late result ignored and retry")
            return
        }
        try? await Task.sleep(for: .milliseconds(5))
    }
    preconditionFailure("reader still blocked")
}

private func verifyDesktopCredentials() {
    var p = DesktopProfile()
    p.user = "tester"
    p.host = "Desk.local"
    let original = DesktopKeychain.account(p)
    p.name = "改名"
    p.host = "desk.local"
    precondition(DesktopKeychain.account(p) == original)
    for change: (inout DesktopProfile) -> Void in [
        { $0.host = "other.local" }, { $0.user = "other" }, { $0.sshPort += 1 },
        { $0.vncPort += 1 }, { $0.id = UUID() }
    ] {
        var other = p
        change(&other)
        precondition(DesktopKeychain.account(other) != original)
    }
    for (check, sample, expected) in [
        ("验证登录", "host\\tester\r\n", "通过"),
        ("系统负载", "load average: 1.20, 0.32, 0.04", "1.20"),
        ("磁盘空间", "Filesystem Size Used Avail Use% Mounted on\n/dev/test 100G 30G 70G 30% /", "30%"),
        ("显卡状态", "0, NVIDIA A800, 100 MiB, 81920 MiB, 1 %", "100/81920")
    ] {
        let request = DeviceRequest(question: "设备检查 tester@desk.local " + check)!
        let result = ApprovedSSH.report(request, data: Data(("untrusted banner\n" + sample).utf8), password: "fixture-only")
        precondition(result?.contains(expected) == true && result?.contains("banner") == false)
        precondition(ApprovedSSH.report(request, data: Data(("fixture-only\n" + sample).utf8), password: "fixture-only") == nil)
        precondition(ApprovedSSH.report(request, data: Data("unexpected output".utf8), password: "fixture-only") == nil)
    }
    let login = "tester@desk.local"
    precondition(DesktopAskpass.matches("tester@desk.local's password: ", login: login))
    for prompt in ["other@desk.local's password:", "Enter passphrase for key 'key':", "Enter tester@desk.local's new password:", "confirm"] {
        precondition(!DesktopAskpass.matches(prompt, login: login))
    }
    for ssh in [nil, "test", "different password"] {
        try! DesktopCredentials(vnc: "test", ssh: ssh).validate()
    }
    for invalid in [DesktopCredentials(vnc: "123456789", ssh: nil), DesktopCredentials(vnc: "test", ssh: "a\nb")] {
        precondition((try? invalid.validate()) == nil)
    }
    print("PASS: desktop credential scoping, one-field, separate and key logins, SSH prompt isolation")
}


@MainActor private func verifyPhoneImage() throws {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2400, pixelsHigh: 1500,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    NSColor.white.setFill()
    NSRect(x: 0, y: 0, width: 2400, height: 1500).fill()
    for row in 0..<56 {
        let line = String(repeating: "Myteam   项目进度  \(row)   1234567890     ", count: 6)
        (line as NSString).draw(at: NSPoint(x: 10, y: 26 * row), withAttributes:
            [.font: NSFont.systemFont(ofSize: 18), .foregroundColor: NSColor.black])
    }
    NSGraphicsContext.restoreGraphicsState()
    let image = CIImage(cgImage: bitmap.cgImage!)
    let before = try PhoneDesktop.compress(image, hd: false)
    let after = try PhoneDesktop.compress(image, hd: true)
    let small = CIImage(data: before)!.extent.width
    let large = CIImage(data: after)!.extent.width
    print("Phone desktop: \(small) px / \(before.count) bytes -> \(large) px / \(after.count) bytes")
    precondition(large >= 1600 && large > small && before.count <= 34000 && after.count <= RemotePacket.screenLimit)
    // Android still: JPEG only (its WebView has no HEIF), about 1280 px, sent in sealed parts.
    let still = try PhoneDesktop.compress(image, hd: true, jpeg: true)
    let stillWidth = CIImage(data: still)!.extent.width
    print("Phone still: \(stillWidth) px / \(still.count) bytes JPEG")
    precondition(still.starts(with: [0xFF, 0xD8]) && stillWidth >= 960 && stillWidth <= 1280 && still.count <= RemotePacket.screenLimit)
}

@MainActor private func verifyDesktopSetup() throws {
    let linux = DesktopHost.identify("welcome\r\nLinux\r\n")
    let mac = DesktopHost.identify("Darwin\n")
    let windows = DesktopHost.identify("Myteam-Windows")
    let gpu = DesktopHost.identify("Myteam-Windows-GPU\r\n")
    precondition(linux.system == .linux && mac.system == .mac && windows.system == .windows)
    for host in [linux, mac, windows, DesktopHost.identify("unknown")] {
        precondition(host.resolve(.automatic, port: 5900) == .fast)
        precondition(host.resolve(.compact, port: 5900) == .compact)
    }
    precondition(linux.resolve(.video, port: 5900) == .fast)
    precondition(gpu.resolve(.automatic, port: 5900) == .video)
    // TightVNC password read over SSH: obfuscation round-trips, and parsing covers each state.
    let hex = TightVNCPassword.obfuscate("ab12CD!x")!
    precondition(TightVNCPassword.reveal(hex: hex) == "ab12CD!x" && TightVNCPassword.reveal(hex: "zz") == nil)
    precondition(TightVNCPassword.reveal(hex: TightVNCPassword.obfuscate("pw")!) == "pw")
    let read = DesktopHost.identify("MYTEAM-LOOP fixed\r\nMYTEAM-VNC \(hex)\r\nMyteam-Windows-GPU\r\n")
    precondition(read.system == .windows && read.videoReady && read.tight == .password("ab12CD!x"))
    precondition(DesktopHost.identify("MYTEAM-LOOP blocked\nMYTEAM-VNC \(hex)\nMyteam-Windows").tight == .loopbackBlocked("ab12CD!x"))
    precondition(DesktopHost.identify("MYTEAM-VNC missing\nMyteam-Windows").tight == .missing)
    precondition(DesktopHost.identify("MYTEAM-LOOP ok\nMYTEAM-VNC none\nMyteam-Windows").tight == .noPassword)
    precondition(DesktopHost.identify("MYTEAM-LOOP ok\nMYTEAM-VNC open\nMyteam-Windows").tight == .noAuth)
    precondition(windows.tight == nil && DesktopSSH.windows.hasPrefix("powershell.exe -NoLogo -NoProfile"))
    precondition(gpu.resolve(.automatic, port: 5902) == .fast)
    precondition(gpu.resolve(.fast, port: 5900) == .fast)
    var ready = linux
    ready.linux = LinuxReadiness.response("MYTEAM-READY\n")
    precondition(ready.resolve(.automatic, port: 5900) == .video)
    precondition(ready.resolve(.compact, port: 5900) == .compact)
    precondition(LinuxReadiness.response("MYTEAM-READY junk") == .failed)
    let failed = "channel 0: open failed: connect failed: Connection refused"
    let vnc = DesktopSession.explain(failed, fallback: "", host: linux, port: 5999)
    precondition(vnc.contains("5999") && vnc.contains("Linux") && !vnc.contains("Windows"))
    precondition(DesktopSession.explain(failed, fallback: "", video: true).contains("5901"))
    precondition(!DesktopSession.forwardingFailed("open failed: administratively prohibited"))
    let digest = "SHA256:" + String(repeating: "X", count: 43)
    let hostRow = "# Host desktop found: line 1\ndesktop ED25519 \(digest)\n"
    precondition(DesktopKeychain.singleHostKey(hostRow) == digest)
    precondition(DesktopKeychain.singleHostKey(hostRow + hostRow) == nil)
    precondition(DesktopKeychain.singleHostKey("desktop ED25519 SHA256:") == nil)
    var sourceCard = DesktopProfile()
    sourceCard.user = "alice"
    sourceCard.host = "home"
    var wgCard = sourceCard
    wgCard.id = UUID()
    wgCard.host = "wg"
    precondition(DesktopKeychain.compatible(sourceCard, wgCard))
    wgCard.vncPort += 1
    precondition(!DesktopKeychain.compatible(sourceCard, wgCard))
    wgCard.vncPort = sourceCard.vncPort
    wgCard.user = "other"
    precondition(!DesktopKeychain.compatible(sourceCard, wgCard))
    let prompt = "The authenticity of host 'desk' can't be established.\nED25519 key fingerprint is \(digest).\nAre you sure you want to continue connecting (yes/no/[fingerprint])? "
    precondition(DesktopAskpass.hostFingerprint(prompt) == digest)
    precondition(DesktopAskpass.hostFingerprint("REMOTE HOST IDENTIFICATION HAS CHANGED") == nil)
    precondition(DesktopAskpass.hostFingerprint("tester@desk's password:") == nil)
    precondition((try? DesktopCredentials(vnc: "", ssh: nil).validate()) == nil)
    try DesktopCredentials(vnc: "", ssh: nil, linuxVideo: true).validate()
    let pkg = try LinuxDesktopPackage()
    precondition(pkg.payload.count > 1024 && pkg.digest.count == 64)
    precondition(!pkg.command(install: true).contains("XTestFakeKeyEvent"))
    precondition(pkg.command(install: false).hasSuffix("check " + pkg.digest))
    let pub = "ssh-ed25519 " + Data([0,0,0,11] + Array("ssh-ed25519".utf8) + [0,0,0,32] + Array(repeating: UInt8(1), count: 32)).base64EncodedString()
    let install = try DesktopSSH.installCommand(publicKey: pub, port: 5900, linux: true)
    precondition(install.contains("restrict,port-forwarding,permitopen=\"127.0.0.1:5900\""))
    precondition((try? DesktopSSH.installCommand(publicKey: "ssh-ed25519 $(bad)", port: 5900, linux: false)) == nil)
    let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    let auth = home.appendingPathComponent(".ssh/authorized_keys")
    try FileManager.default.createDirectory(at: auth.deletingLastPathComponent(), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: home) }
    try Data("existing".utf8).write(to: auth)
    for _ in 0..<2 {
        let sh = Process()
        sh.executableURL = URL(fileURLWithPath: "/bin/sh")
        sh.arguments = ["-c", install]
        sh.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
        try sh.run()
        sh.waitUntilExit()
        precondition(sh.terminationStatus == 0)
    }
    let installed = try String(contentsOf: auth, encoding: .utf8)
    precondition(installed.hasPrefix("existing\n") && installed.components(separatedBy: pub).count == 2)
    let ownerPub = "ssh-ed25519 " + Data([0,0,0,11] + Array("ssh-ed25519".utf8) + [0,0,0,32] + Array(repeating: UInt8(2), count: 32)).base64EncodedString()
    let owner = try DesktopSSH.installCommand(publicKey: ownerPub, port: 5900, linux: true, owner: true)
    precondition(owner.contains("restrict,command=") && !owner.contains("port-forwarding"))
    let folder = home.appendingPathComponent(".local/share/myteam-desktop")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try pkg.payload.write(to: folder.appendingPathComponent("host.py"))
    for _ in 0..<2 {
        let sh = Process()
        sh.executableURL = URL(fileURLWithPath: "/bin/sh")
        sh.arguments = ["-c", owner]
        sh.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
        try sh.run()
        sh.waitUntilExit()
        precondition(sh.terminationStatus == 0)
    }
    let paired = try String(contentsOf: auth, encoding: .utf8)
    let grants = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix("paired-") }
    precondition(paired.hasPrefix(installed) && paired.components(separatedBy: ownerPub).count == 2 && grants.count == 1)
    precondition(DesktopHost(system: .linux, linux: .paired).resolve(.automatic, port: 5900) == .video)
    print("PASS: desktop OS and transport selection, SSH host approval, scoped pairing, Linux installer packaging")
    try checkDesktopVault()
}

/// A paired computer's desktop password lives in a private file, never the Keychain.
@MainActor func checkDesktopVault() throws {
    let fm = FileManager.default
    // /var is a symlink on macOS; the vault refuses symlinked paths, so use the resolved folder.
    let made = fm.temporaryDirectory.appendingPathComponent("myteam-vault-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: made, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let root = made.resolvingSymlinksInPath()
    DesktopVault.root = root
    defer { DesktopVault.root = nil; try? fm.removeItem(at: root) }
    var card = DesktopProfile()
    card.host = "10.0.0.8"
    card.user = "alex"
    precondition(DesktopVault.load(card) == nil)
    precondition((try? DesktopVault.save("toolongpassword", for: card)) == nil)
    try DesktopVault.save("abc12345", for: card)
    precondition(DesktopVault.load(card) == "abc12345")
    let file = DesktopVault.url(card)
    let mode = try fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
    precondition(mode == 0o600 && file.deletingLastPathComponent().path == root.path)
    try DesktopVault.save("second", for: card)
    let entries = try fm.contentsOfDirectory(atPath: root.path)
    precondition(DesktopVault.load(card) == "second" && entries.count == 1)
    try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
    precondition(DesktopVault.load(card) == nil, "readable by others")
    DesktopVault.forget(card)
    let elsewhere = root.appendingPathComponent("elsewhere")
    try Data("secret".utf8).write(to: elsewhere)
    try fm.createSymbolicLink(at: file, withDestinationURL: elsewhere)
    precondition(DesktopVault.load(card) == nil && (try? DesktopVault.save("x", for: card)) == nil)
    try fm.removeItem(at: file)
    var other = card
    other.id = UUID()
    try DesktopVault.save("mine", for: card)
    precondition(DesktopVault.load(other) == nil)
    print("PASS: desktop vault private file, 1-8 ASCII, replace, refuses shared mode and symlinks, per card")
}

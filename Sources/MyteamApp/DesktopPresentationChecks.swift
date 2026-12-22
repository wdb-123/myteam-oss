import SwiftUI
import MyteamCore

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
    let store = DemoStore(storage: nil)
    var profile = DesktopProfile()
    profile.name = "Windows 工作站 · 远程测试电脑"
    let panel = DesktopPanel(store: store, session: session, selected: profile).environment(mode)
        .font(.system(size: 13)).foregroundStyle(Palette.ink).environment(\.colorScheme, .light)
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

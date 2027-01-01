import AppKit
import SwiftUI
import MyteamCore
import FreefallMac

/// Runs inside the signed app, never the model process. A turn cannot grant itself new apps.
@MainActor enum FreefallDesktop {
    static let grant = "freefall.mac.applications"
    static var enabled: Bool { UserDefaults.standard.bool(forKey: FreefallPort.setting) }
    static var approved: [String] { UserDefaults.standard.stringArray(forKey:grant) ?? [] }
    static let wechat = "com.tencent.xinWeChat"
    static let denied = [wechat, "local.myteam.staff", "com.apple.systempreferences",
                         "com.apple.SecurityAgent", "com.apple.keychainaccess", "com.apple.Passwords"]
    static func install() {
        guard Bundle.main.bundleIdentifier == "local.myteam.staff" else { return }
        FreefallPort.install { command, roots, live in
            try await run(command, roots:roots, live:live)
        }
    }
    static func run(_ command: FreefallPort.Input, roots: Set<String>, live: @escaping @Sendable () -> Bool) async throws -> String {
        guard enabled, live() else { throw ClientError("桌面授权已关闭。") }
        if command.action == "status" {
            return "Freefall 0.3.0 · 辅助功能\(AXPermission.trusted ? "已授权" : "待授权") · 屏幕读取\(CGPreflightScreenCaptureAccess() ? "已授权" : "待授权") · 微信仅限文件传输助手 · 已添加应用 \(approved.joined(separator:", "))"
        }
        guard AXPermission.trusted else { throw ClientError("请在「系统设置 → 隐私与安全性 → 辅助功能」允许 Myteam。") }
        if command.action == "wechat_file" {
            guard let path = command.path else { throw ClientError("请提供项目中的实际文件。") }
            let file = try MacProjectFiles(roots:roots).deliveryFile(path)
            return try await WeChatDelivery.send(file, live:live)
        }
        guard let id = command.app, approved.contains(id), !denied.contains(id),
              let app = Apps.frontmost, app.bundleIdentifier == id, app.isActive else {
            throw ClientError("请在连接设置添加该应用并让它位于前台。微信只能使用 wechat_file。")
        }
        let pid = app.processIdentifier
        let target = AXNode.application(pid:pid)
        AXUIElementSetMessagingTimeout(target.element, 0.4)
        guard let window = target.windows.first, window.pid == pid, target.focused?.isSecure != true else {
            throw ClientError("未找到可操作的普通窗口。")
        }
        if command.action == "key" {
            guard let key = command.key, ["up","down","left","right","tab","escape","pageup","pagedown"].contains(key) else {
                throw ClientError("只支持方向键、tab、escape、pageup、pagedown。")
            }
            try post(key, to:app)
            return "已发送导航键，请重新 inspect 核对。"
        }
        var stack = [window], items = [[String:String]]()
        let start = Date()
        var count = 0
        while let node = stack.popLast(), count < 800, items.count < 100, Date().timeIntervalSince(start) < 2 {
            count += 1
            guard !node.isSecure, node.pid == pid else { continue }
            if node.isText || node.isPressable || node.role == "AXStaticText" {
                var info = node.summary
                // AX identity changes on a replacement control, even with the same title.
                let token = "\(pid)-\(CFHash(window.element))-\(CFHash(node.element))"
                info["element"] = token
                items.append(info.mapValues { String($0.prefix(240)) })
                if command.action != "inspect", command.element == token {
                    guard live(), enabled, app.isActive, node.enabled, !node.isSecure,
                          target.windows.first.map({ CFEqual(window.element,$0.element) }) == true else { break }
                    if command.action == "press", node.isPressable, node.perform(kAXPressAction) { return "已点击，请核对结果。" }
                    if command.action == "set", node.isText, let value = command.text, node.isSettable(kAXValueAttribute),
                       node.set(kAXValueAttribute, value as CFString), node.value == value { return "已写入并回读。" }
                    throw ClientError("目标控件未确认操作，请重新 inspect。")
                }
            }
            stack.append(contentsOf: node.children.reversed())
        }
        guard command.action == "inspect" else { throw ClientError("控件已变化，请重新 inspect。") }
        return String(decoding:try JSONEncoder().encode(items),as:UTF8.self)
    }

    static func post(_ key:String, command:Bool = false, to app:NSRunningApplication) throws {
        guard app.isActive, !app.isTerminated, enabled else { throw ClientError("焦点已变化，已停止。") }
        let poster = CGEventPoster()
        let flags = command ? CGEventFlags.maskCommand.rawValue : 0
        for kind in [OSEvent.Kind.keyDown,.keyUp] {
            try poster.post(OSEvent(kind,key:key,flags:flags),to:.process(app.processIdentifier))
        }
    }
}

struct DesktopGrantView: View {
    @AppStorage(FreefallPort.setting) private var enabled = false
    @State private var apps = FreefallDesktop.approved
    @State private var ax = AXPermission.trusted
    @State private var screen = CGPreflightScreenCaptureAccess()
    var body: some View {
        VStack(alignment:.leading,spacing:5) {
            HStack {
                Toggle("全员共用 Mac 桌面 · Freefall", isOn:$enabled).fontWeight(.semibold)
                Spacer()
                if enabled {
                    Menu("应用范围（\(apps.count + 1)）") {
                        Text("微信 · 仅文件传输助手")
                        ForEach(apps,id:\.self) { id in
                            Button("移除 \(id)") { apps.removeAll { $0 == id }; save() }
                        }
                        Divider()
                        Button("添加应用…") {
                            let panel = NSOpenPanel()
                            panel.directoryURL = URL(fileURLWithPath:"/Applications")
                            panel.allowedContentTypes = [.applicationBundle]
                            panel.allowsMultipleSelection = true
                            if panel.runModal() == .OK {
                                for url in panel.urls {
                                    if let id = Bundle(url:url)?.bundleIdentifier, !FreefallDesktop.denied.contains(id), !apps.contains(id) { apps.append(id) }
                                }
                                save()
                            }
                        }
                    }.fixedSize()
                }
            }
            Text("员工可将项目文件发到自己的微信文件传输助手。其他已添加应用的前台控件文字会交给所选 AI，可点击和输入。").scaledFont(.callout).foregroundStyle(Palette.fine).fixedSize(horizontal:false,vertical:true)
            if enabled && (!ax || !screen) {
                HStack {
                    if !ax { Button("允许辅助功能") { _ = AXPermission.check(prompt:true); privacy("Accessibility") } }
                    if !screen { Button("允许屏幕读取") { _ = CGRequestScreenCaptureAccess(); privacy("ScreenCapture") } }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in
            ax = AXPermission.trusted; screen = CGPreflightScreenCaptureAccess()
        }
    }
    private func save() { UserDefaults.standard.set(apps,forKey:FreefallDesktop.grant) }
    private func privacy(_ section:String) {
        if let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_\(section)") { NSWorkspace.shared.open(url) }
    }
}

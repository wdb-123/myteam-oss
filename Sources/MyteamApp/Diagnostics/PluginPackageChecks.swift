import AppKit
import MyteamCore
import MyteamPlugins
import SwiftUI
import WebKit

/// Installed packages in the real window: page, bridge, tools, uninstall.
@MainActor enum PluginPackageChecks {
    /// The repository's sample, found from the program in `.build`. A `#filePath` would put this Mac's folders into the release.
    static var sample: URL {
        var folder = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
        while folder.path != "/" {
            let found = folder.appendingPathComponent("examples/plugins/quick-notes")
            if FileManager.default.fileExists(atPath: found.path) { return found }
            folder.deleteLastPathComponent()
        }
        return folder
    }

    static func page(in root: NSView) -> WKWebView? {
        if let web = root as? WKWebView { return web }
        for child in root.subviews { if let found = page(in: child) { return found } }
        return nil
    }

    /// A small page for the navigation benchmark.
    static func bench(_ folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder.appendingPathComponent(".claude-plugin"), withIntermediateDirectories: true)
        try #"{"name":"bench","version":"1.0.0","description":"benchmark","mcpServers":{"main":{"command":"python3","args":["server.py"]}}}"#
            .write(to: folder.appendingPathComponent(".claude-plugin/plugin.json"), atomically: true, encoding: .utf8)
        try """
        import json, sys
        answers = {"tools/list": {"tools": [{"name": "panel", "title": "测试", "inputSchema": {"type": "object"}, "_meta": {"ui": {"resourceUri": "ui://bench/panel"}}}]},
                   "resources/read": {"contents": [{"uri": "ui://bench/panel", "mimeType": "text/html;profile=mcp-app", "text": "<!doctype html><p>benchmark</p>"}]}}
        for line in sys.stdin:
            m = json.loads(line)
            if "id" in m: print(json.dumps({"jsonrpc": "2.0", "id": m["id"], "result": answers.get(m["method"], {})}), flush=True)
        """.write(to: folder.appendingPathComponent("server.py"), atomically: true, encoding: .utf8)
        return folder
    }

    /// MYTEAM_PLUGIN_SHOTS=folder keeps pictures of what was checked.
    private static let shots = ProcessInfo.processInfo.environment["MYTEAM_PLUGIN_SHOTS"].map { URL(fileURLWithPath: $0) }
    private static func write(_ image: NSBitmapImageRep, _ name: String) throws {
        guard let shots else { return }
        try image.representation(using: .png, properties: [:])?.write(to: shots.appendingPathComponent(name + ".png"))
    }
    private static func shoot(_ view: NSView, _ name: String) throws {
        guard shots != nil else { return }
        if view.window == nil { view.frame = NSRect(origin: .zero, size: view.fittingSize) }
        view.layoutSubtreeIfNeeded()
        guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: image)
        try write(image, name)
    }

    static func verify(in dir: URL) async {
        let store = AppStore(storage: dir.appendingPathComponent("packages/team.sqlite3"))
        store.snapshotDevices(dir.appendingPathComponent("packages/fixture"))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: WorkbenchWindow(store: store).environment(\.colorScheme, .light))
        window.alphaValue = 0
        window.orderFrontRegardless()
        defer { window.close() }
        // Built-in plugins are folders in the same format, and their skills come and go with them.
        for plugin in PluginCatalog.all { precondition(plugin.manifest.package?.name == plugin.manifest.id && !plugin.manifest.description.isEmpty, "built-in folder \(plugin.manifest.id)") }
        precondition(store.skillPackages.flatMap { item in item.skills.map { item.name + ":" + $0.name } }.sorted() == ["company-info:recall", "computers:check"], "built-in skills")
        store.uninstallPlugin(CompanyInfoPlugin.id)
        precondition(!store.skillPackages.contains { $0.name == CompanyInfoPlugin.id }, "an uninstalled plugin offers no skill")
        store.installPlugin(CompanyInfoPlugin.id)
        do {
            try await store.pluginHost.review(sample)
            try shoot(NSHostingView(rootView: PluginReview(store: store, staged: store.pluginHost.reviewing!)), "review")
            precondition(store.pluginHost.reviewing != nil && store.plugin("quick-notes") == nil, "review before install")
            store.installReviewed()
            func opened() async {
                for _ in 0..<150 where store.activePage != .package { try? await Task.sleep(for: .milliseconds(100)) }
                precondition(store.activePage == .package && store.plugin("quick-notes")?.pages.map(\.title) == ["随手记"] && store.warning == nil,
                             "installed page opens: \(store.pluginHost.trouble) \(store.warning ?? "")")
            }
            await opened()
            func js(_ code: String) async -> String {
                guard let web = window.contentView.flatMap(page(in:)) else { return "no page" }
                return (try? await web.callAsyncJavaScript(code, arguments: [:], in: nil, contentWorld: .page)) as? String ?? "failed"
            }
            func wait(_ expected: String, _ code: String) async {
                var last = ""
                for _ in 0..<150 {
                    last = await js(code)
                    if last.contains(expected) { return }
                    try? await Task.sleep(for: .milliseconds(100))
                }
                preconditionFailure("plugin page: expected \(expected), got \(last)")
            }
            await wait("还没有笔记", "return document.getElementById('status').textContent")
            _ = await js("document.getElementById('text').value = '从页面保存'; document.getElementById('form').requestSubmit(); return 'ok'")
            await wait("从页面保存", "return document.getElementById('list').textContent")
            if shots != nil, let web = page(in: window.contentView!), let image = try? await web.takeSnapshot(configuration: nil) { try write(NSBitmapImageRep(data: image.tiffRepresentation!)!, "page") }
            let theme = await js("return getComputedStyle(document.documentElement).getPropertyValue('--color-text-primary')")
            precondition(theme.hasPrefix("#"), "theme reaches the page")
            // Each of these must fail.
            let out = await js("""
                const open = [];
                try { await fetch('https://example.com'); open.push('fetch'); } catch {}
                try { await fetch('.claude-plugin/plugin.json'); open.push('package'); } catch {}
                try { new Function('return 1')(); open.push('eval'); } catch {}
                if (window.webkit?.messageHandlers?.plugin) open.push('handler');
                if (typeof RTCPeerConnection !== 'undefined') open.push('rtc');
                return open.length ? open.join() : 'closed';
                """)
            precondition(out == "closed", "page limits: \(out)")
            _ = await js("location.href = 'https://example.com'; return 'ok'")
            try? await Task.sleep(for: .milliseconds(300))
            await wait("从页面保存", "return document.getElementById('list').textContent")
            if shots != nil {
                store.showMarket()
                try? await Task.sleep(for: .milliseconds(500))
                try shoot(window.contentView!, "market")
                store.plugin("quick-notes")?.pages[0].open(store)
            }
            precondition(store.uninstallPlugin("quick-notes") && store.onDesk && store.plugin("quick-notes") == nil && store.pluginHost.packages.isEmpty, "uninstall package")
            try await store.pluginHost.review(sample)
            store.installReviewed()
            await opened()
            await wait("从页面保存", "return document.getElementById('list').textContent")
            // A skill called by name reaches the task with its text and the user's words, and no other message does.
            let calls = try store.pluginHost.skills(calledIn: "/quick-notes:tidy 明天买牛奶", among: store.skillPackages)
            precondition(calls.map(\.name) == ["quick-notes:tidy"] && calls[0].text.contains("要整理的内容：明天买牛奶") && !calls[0].text.contains("description:"), "skill text")
            let plain = try store.pluginHost.skills(calledIn: "整理 quick-notes:tidy", among: store.skillPackages)
            precondition(plain.isEmpty, "skills are only used when called")
            store.draft = "/tid"
            precondition(store.slashCommandCandidates.map(\.label) == ["/quick-notes:tidy"], "skill in the slash menu")
            store.draft = ""
            store.uninstallPlugin("quick-notes")
        } catch { preconditionFailure("plugin package: \(error.localizedDescription)") }
        print("PASS: plugin package review, page, tools, limits, uninstall and kept records")
    }
}

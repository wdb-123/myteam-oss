import AppKit
import MyteamCore
import MyteamPlugins
import SwiftUI
import WebKit

/// Shows the page at once and adds the web view after that: the first one of a session makes macOS start WebKit,
/// which holds the main thread for 150 ms and more.
struct PackagePage: View {
    let store: AppStore
    let package: PluginPackage
    let view: PluginView
    let visible: Bool
    @State private var document: PluginView.Document?
    @State private var problem: String?
    @State private var attempt = 0

    var body: some View {
        ZStack {
            if let document { PackageView(store: store, package: package, view: view, document: document, visible: visible) }
            else if let problem {
                VStack(spacing: 10) {
                    Text("「\(view.title)」没有打开").fontWeight(.semibold)
                    Text(problem).foregroundStyle(Palette.fine).multilineTextAlignment(.center).textSelection(.enabled)
                    HStack {
                        Button("重试") { self.problem = nil; attempt += 1 }.buttonStyle(SoftButton(strong: true))
                        Button("插件设置") { store.showMarket(package.name) }.buttonStyle(SoftButton())
                    }
                }.frame(maxWidth: 420)
            } else { ProgressView().controlSize(.small).accessibilityLabel("正在打开\(view.title)") }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: "\(visible) \(attempt)") {
            guard visible, document == nil, problem == nil else { return }
            // Long enough for the page switch to reach the screen. Leaving before that starts nothing.
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            do { document = try await store.pluginHost.document(view, of: package) }
            catch { if !Task.isCancelled { problem = error.localizedDescription } }
        }
    }
}

/// A package's page by the MCP Apps rules. It talks only to Myteam, through the bridge below.
struct PackageView: NSViewRepresentable {
    let store: AppStore
    let package: PluginPackage
    let view: PluginView
    let document: PluginView.Document
    let visible: Bool

    func makeCoordinator() -> PackageBridge { PackageBridge(store: store, package: package, view: view, document: document) }
    func makeNSView(context: Context) -> WKWebView { context.coordinator.makeView() }
    func updateNSView(_ web: WKWebView, context: Context) { context.coordinator.visible = visible }
    static func dismantleNSView(_ web: WKWebView, coordinator: PackageBridge) { coordinator.close() }
}

@MainActor final class PackageBridge: NSObject, WKNavigationDelegate {
    static let scheme = "myteam-plugin"
    private let store: AppStore
    private let package: PluginPackage
    private let view: PluginView
    private let document: PluginView.Document
    private(set) weak var web: WKWebView?
    var visible = true
    private var crashes = 0
    /// The page got its first result. A reload starts over.
    private var started = false

    init(store: AppStore, package: PluginPackage, view: PluginView, document: PluginView.Document) {
        (self.store, self.package, self.view, self.document) = (store, package, view, document)
    }

    /// A page normally sits in a frame and talks to `window.parent`. Here it is the top window, which is its own parent:
    /// what it sends is taken out before its own listener sees it, and answers are posted back the same way.
    private static let bridge = """
    const notes = ["ui/notifications/initialized", "ui/notifications/size-changed", "ui/notifications/request-teardown", "notifications/message"];
    window.addEventListener("message", (event) => {
      const m = event.data;
      if (!m || m.jsonrpc !== "2.0" || typeof m.method !== "string" || m.method === "ui/resource-teardown") return;
      if (m.id === undefined || m.id === null ? !notes.includes(m.method) : false) return;
      event.stopImmediatePropagation();
      window.webkit.messageHandlers.plugin.postMessage(JSON.stringify(m));
    }, true);
    """
    /// The page rules below do not cover peer connections.
    private static let limits = "for (const name of ['RTCPeerConnection', 'webkitRTCPeerConnection', 'WebTransport']) { try { delete window[name]; } catch {} }"

    func makeView() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.setURLSchemeHandler(PackagePageFile(document), forURLScheme: Self.scheme)
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        let world = WKContentWorld.world(name: "myteam")
        config.userContentController.addUserScript(WKUserScript(source: Self.limits, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        config.userContentController.addUserScript(WKUserScript(source: Self.bridge, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: world))
        config.userContentController.add(Inlet(self), contentWorld: world, name: "plugin")
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = self
        web.setAccessibilityIdentifier("plugin-page-\(package.name)")
        self.web = web
        load()
        return web
    }

    private func load() { started = false; web?.load(URLRequest(url: URL(string: "\(Self.scheme)://page/")!)) }

    func close() {
        post(["jsonrpc": "2.0", "id": "teardown", "method": "ui/resource-teardown", "params": ["reason": "closed"]])
        guard let web else { return }
        self.web = nil
        // A moment for the page to save what it holds.
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            web.stopLoading()
            web.configuration.userContentController.removeAllScriptMessageHandlers()
        }
    }

    // MARK: Requests

    /// The controller holds its handlers strongly.
    private final class Inlet: NSObject, WKScriptMessageHandler {
        weak var owner: PackageBridge?
        init(_ owner: PackageBridge) { self.owner = owner }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, let text = message.body as? String else { return }
            owner?.receive(text)
        }
    }

    private func receive(_ text: String) {
        guard text.utf8.count <= 1_000_000, let message = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let method = message["method"] as? String else { return }
        guard let id = message["id"], id is String || id is NSNumber else {
            if method == "ui/notifications/initialized" { start() }
            return
        }
        let params = PluginProcess.json(message["params"] as? [String: Any] ?? [:])
        let reply: ([String: Any]) -> Void = { [weak self] body in self?.post(["jsonrpc": "2.0", "id": id].merging(body) { $1 }) }
        Task { @MainActor in
            do { reply(["result": try await self.answer(method, (try? JSONSerialization.jsonObject(with: params) as? [String: Any]) ?? [:])]) }
            catch { reply(["error": ["code": error is Unknown ? -32601 : -32000, "message": error.localizedDescription]]) }
        }
    }

    private func answer(_ method: String, _ params: [String: Any]) async throws -> [String: Any] {
        let host = store.pluginHost
        func text(_ key: String, max: Int) throws -> String {
            guard let value = params[key] as? String, !value.isEmpty, value.utf8.count <= max else { throw ClientError("参数 \(key) 无效。") }
            return value
        }
        switch method {
        case "ui/initialize":
            let tool = try await host.tool(view, of: package).flatMap { try? JSONSerialization.jsonObject(with: $0) }
            return ["protocolVersion": "2026-01-26", "hostInfo": ["name": "myteam", "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"],
                    "hostCapabilities": ["openLinks": [String: Any](), "serverTools": [String: Any](), "serverResources": [String: Any](), "logging": [String: Any]()],
                    "hostContext": ["theme": "light", "styles": ["variables": Self.colors], "displayMode": "fullscreen", "availableDisplayModes": ["fullscreen"],
                                    "locale": "zh-CN", "timeZone": TimeZone.current.identifier, "platform": "desktop", "userAgent": "myteam",
                                    "toolInfo": ["tool": tool ?? ["name": view.tool]]] as [String: Any]]
        case "ping": return [:]
        case "tools/list": return ["tools": try await host.tools(view, of: package).compactMap { try? JSONSerialization.jsonObject(with: $0) }]
        case "tools/call":
            let name = try text("name", max: 200)
            let result = try await host.call(name, PluginProcess.json(params["arguments"] as? [String: Any] ?? [:]), from: view, of: package)
            return (try? JSONSerialization.jsonObject(with: result) as? [String: Any]) ?? [:]
        case "resources/read":
            let result = try await host.read(text("uri", max: 2_000), view, of: package)
            return (try? JSONSerialization.jsonObject(with: result) as? [String: Any]) ?? [:]
        case "ui/request-display-mode": return ["mode": "fullscreen"]
        case "ui/open-link":
            guard visible, let window = web?.window, let url = URL(string: try text("url", max: 4_000)), url.scheme == "https", let name = url.host, url.user == nil else { throw ClientError("只能打开 https 网址。") }
            let alert = NSAlert()
            alert.messageText = "在浏览器打开 \(name)？"
            alert.informativeText = "「\(package.displayName)」要打开：\n\(PluginPackage.line(url.absoluteString, max: 500))"
            alert.addButton(withTitle: "打开")
            alert.addButton(withTitle: "取消")
            guard await alert.beginSheetModal(for: window) == .alertFirstButtonReturn else { throw ClientError("用户没有同意打开。") }
            NSWorkspace.shared.open(url)
            return [:]
        default: throw Unknown(method: method)
        }
    }

    private struct Unknown: LocalizedError {
        let method: String
        var errorDescription: String? { "不支持 \(method)。" }
    }

    /// The page is ready: call its tool and hand over the result.
    private func start() {
        guard !started else { return }
        started = true
        post(["jsonrpc": "2.0", "method": "ui/notifications/tool-input", "params": ["arguments": [String: Any]()]])
        Task {
            do {
                let result = try await store.pluginHost.call(view.tool, PluginProcess.json([:]), from: view, of: package)
                post(["jsonrpc": "2.0", "method": "ui/notifications/tool-result", "params": (try? JSONSerialization.jsonObject(with: result)) ?? [String: Any]()])
            } catch {
                post(["jsonrpc": "2.0", "method": "ui/notifications/tool-result", "params": ["isError": true, "content": [["type": "text", "text": error.localizedDescription]]] as [String: Any]])
            }
        }
    }

    private func post(_ message: [String: Any]) {
        let text = String(decoding: PluginProcess.json(message), as: UTF8.self)
        web?.callAsyncJavaScript("window.postMessage(JSON.parse(text), '*')", arguments: ["text": text], in: nil, in: .page) { _ in }
    }

    /// The names MCP Apps defines for a host's colors.
    private static let colors: [String: String] = {
        func hex(_ color: Color) -> String {
            let c = NSColor(color).usingColorSpace(.sRGB)!
            return String(format: "#%02x%02x%02x", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
        }
        let (ink, fine, blue, page, paper, tan) = (hex(Palette.ink), hex(Palette.fine), hex(Palette.blue), hex(Palette.page), hex(Palette.paper), hex(Palette.tan))
        return ["--color-background-primary": paper, "--color-background-secondary": page, "--color-background-tertiary": tan, "--color-background-inverse": ink,
                "--color-text-primary": ink, "--color-text-secondary": fine, "--color-text-tertiary": fine, "--color-text-inverse": paper,
                "--color-text-info": blue, "--color-text-danger": "#b3261e", "--color-text-success": "#2f7d4f",
                "--color-border-primary": "#d9cbb5", "--color-border-secondary": "#d9cbb5", "--color-ring-primary": blue,
                "--font-sans": "-apple-system, BlinkMacSystemFont, sans-serif", "--font-mono": "ui-monospace, Menlo, monospace"]
    }()

    // MARK: Navigation

    func webView(_ web: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        let url = action.request.url
        return url?.scheme == Self.scheme && url?.host == "page" && action.targetFrame?.isMainFrame == true ? .allow : .cancel
    }
    func webViewWebContentProcessDidTerminate(_ web: WKWebView) {
        crashes += 1
        if crashes <= 3 { load() }
    }
}

/// Serves the one document, with rules that keep the page off the network unless the user allowed it.
private final class PackagePageFile: NSObject, WKURLSchemeHandler {
    private let document: PluginView.Document
    init(_ document: PluginView.Document) { self.document = document }

    func webView(_ web: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url, url.host == "page", ["", "/"].contains(url.path) else { return task.didFailWithError(URLError(.fileDoesNotExist)) }
        task.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [
            "Content-Type": "text/html; charset=utf-8", "Content-Length": "\(document.html.count)", "Content-Security-Policy": document.rules,
            "X-Content-Type-Options": "nosniff", "Referrer-Policy": "no-referrer", "Cache-Control": "no-store"])!)
        task.didReceive(document.html)
        task.didFinish()
    }
    func webView(_ web: WKWebView, stop task: any WKURLSchemeTask) {}
}

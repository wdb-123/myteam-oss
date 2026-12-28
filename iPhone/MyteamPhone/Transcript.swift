import SwiftUI
import WebKit
import AVFoundation

/// One local document per transcript. Only the signed bundle supplies code.
/// Conversation strings cross the bridge as data, never as HTML or script.
struct Transcript: UIViewRepresentable {
    let model: PhoneModel
    var report: RemotePacket.Item? = nil
    @Environment(\.dynamicTypeSize) private var size

    struct Page: Encodable, Equatable {
        let recipient: String
        let items: [RemotePacket.Item]
        let more: Bool
        let empty: String
        let portraits: [String:String]
        var pending: [String] = []
    }

    func makeCoordinator() -> Coordinator { Coordinator(model) }
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let scripts = config.userContentController
        for resource in ["remote-math", "remote-markdown", "Transcript"] {
            if let url = Bundle.main.url(forResource: resource, withExtension: "js"),
               let code = try? String(contentsOf: url, encoding: .utf8) {
                scripts.addUserScript(WKUserScript(source: code, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
            }
        }
        scripts.add(context.coordinator, name: "historyPage")
        scripts.add(context.coordinator, name: "openDocument")
        scripts.add(context.coordinator, name: "openLink")
        scripts.add(context.coordinator, name: "copyText")
        scripts.add(context.coordinator, name: "media")
        let web = WKWebView(frame: .zero, configuration: config)
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        web.scrollView.keyboardDismissMode = .onDrag
        web.scrollView.panGestureRecognizer.addTarget(context.coordinator, action: #selector(Coordinator.drag(_:)))
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.dismissKeyboard))
        tap.cancelsTouchesInView = false
        tap.delegate = context.coordinator
        web.addGestureRecognizer(tap)
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.navigationDelegate = context.coordinator
        context.coordinator.load(web)
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        var portraits: [String:String] = [:]
        let rows = report.map { [$0] } ?? model.items
        for row in rows {
            guard let id = row.m, portraits[id] == nil else { continue }
            let index = model.members.first { $0.id == id }?.avatar ?? row.avatar
            portraits[id] = PhonePortrait.get(index)?.uri
        }
        let page = Page(recipient: report?.id ?? model.recipient, items: rows, more: report == nil && model.hasMore,
                        empty: model.loaded ? "暂无消息" : (model.online ? "同步对话…" : "等待 Mac 连接"),
                        portraits: portraits, pending: report == nil ? model.echoes(for: model.recipient) : [])
        context.coordinator.display(page, size: size, in: web)
    }

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        web.configuration.userContentController.removeScriptMessageHandler(forName: "historyPage")
        web.configuration.userContentController.removeScriptMessageHandler(forName: "openDocument")
        web.configuration.userContentController.removeScriptMessageHandler(forName: "openLink")
        web.configuration.userContentController.removeScriptMessageHandler(forName: "copyText")
        web.configuration.userContentController.removeScriptMessageHandler(forName: "media")
        web.navigationDelegate = nil
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler, UIGestureRecognizerDelegate {
        @objc func drag(_ gesture: UIPanGestureRecognizer) {
            if gesture.state == .began { dismissKeyboard() }
        }
        private func openLink(_ url: URL) {
            if let id = PaperLink.identifier(url) {
                model.preview = .init(id: "paper-arxiv-" + id, title: "arXiv · " + id)
            } else { UIApplication.shared.open(url) }
        }

        @objc func dismissKeyboard() { UIApplication.shared.endTyping() }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }

        private let model: PhoneModel
        private var latest: Page?
        private var size: DynamicTypeSize?
        private var ready = false
        init(_ model: PhoneModel) { self.model = model }

        private weak var web: WKWebView?
        private var thumbs: [String: String] = [:]
        private var loading: Set<String> = []
        private var wantsOpen: Set<String> = []

        func load(_ web: WKWebView) {
            self.web = web
            ready = false
            guard let url = Bundle.main.url(forResource: "Transcript", withExtension: "html"),
                  let html = try? String(contentsOf: url, encoding: .utf8) else { return }
            web.loadHTMLString(html, baseURL: nil)
        }

        func display(_ page: Page, size: DynamicTypeSize, in web: WKWebView) {
            guard latest != page || self.size != size else { return }
            latest = page
            self.size = size
            if ready { render(web) }
        }

        private func render(_ web: WKWebView) {
            guard let latest, let data = try? JSONEncoder().encode(latest) else { return }
            web.callAsyncJavaScript("window.updateChat(JSON.parse(payload))",
                                    arguments: ["payload":String(decoding: data, as: UTF8.self)],
                                    in: nil, in: .page) { [weak self] result in
                if case .failure = result { self?.model.notice = "对话排版加载失败，请重新打开手机端。" }
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            ready = true
            render(webView)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { load(webView) }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame else { return }
            if message.name == "media" {
                guard let body = message.body as? [String: Any], let id = body["id"] as? String,
                      let n = (body["n"] as? NSNumber)?.intValue,
                      let row = latest?.items.first(where: { $0.id == id }), let list = row.media, list.indices.contains(n) else { return }
                fetch(id: id, index: n, media: list[n], open: body["open"] as? Bool == true)
                return
            }
            if message.name == "copyText" {
                guard let text = message.body as? String, !text.isEmpty else { return }
                UIPasteboard.general.string = String(text.prefix(200_000))
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                return
            }
            if message.name == "openLink" {
                guard let text = message.body as? String, let url = URL(string: text),
                      ["https", "http"].contains(url.scheme?.lowercased() ?? "") else { return }
                dismissKeyboard()
                openLink(url)
                return
            }
            if message.name == "openDocument" {
                guard let key = message.body as? String, let row = model.items.first(where: { $0.document == key }) else { return }
                dismissKeyboard()
                model.preview = .init(id: key, title: (row.who ?? "团队") + " · 资料")
                return
            }
            guard model.hasMore, let first = model.items.first else { return }
            model.requestHistory(before: first.id)
        }

        private func call(_ script: String, _ arguments: [String: Any]) {
            web?.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .page, completionHandler: nil)
        }

        private func fetch(id: String, index: Int, media: RemotePacket.Media, open: Bool) {
            let key = id + ":" + String(index)
            if open { wantsOpen.insert(key); dismissKeyboard() }
            if !open, let uri = thumbs[key] { call("window.showMedia(key, uri)", ["key": key, "uri": uri]); return }
            guard loading.insert(key).inserted else { return }
            let video = media.k == "video"
            if video { call("window.mediaState(key, text)", ["key": key, "text": "正在从 Mac 取…"]) }
            Task { @MainActor [weak self] in
                guard let self else { return }
                defer { self.loading.remove(key) }
                do {
                    let content = try await self.model.media(id, index: index) { [weak self] part in
                        if video { self?.call("window.mediaState(key, text)", ["key": key, "text": "下载中 \(Int(part * 100))%"]) }
                    }
                    // Inline pictures do not need a file. Materialize only for Quick Look or AVFoundation.
                    let movie = video ? try Self.store(content, key: key, video: true) : nil
                    if self.thumbs[key] == nil, let cover = await Self.cover(content.data, movie: movie) {
                        let uri = "data:image/jpeg;base64," + cover.base64EncodedString()
                        self.thumbs[key] = uri
                        self.call("window.showMedia(key, uri)", ["key": key, "uri": uri])
                    }
                    if video { self.call("window.mediaState(key, text)", ["key": key, "text": media.name]) }
                    if self.wantsOpen.contains(key) {
                        self.model.quickLook = try movie ?? Self.store(content, key: key, video: false)
                        self.wantsOpen.remove(key)
                    }
                } catch {
                    self.call("window.mediaState(key, text)", ["key": key, "text": "没取到，点按重试"])
                    if self.wantsOpen.remove(key) != nil { self.model.notice = error.localizedDescription }
                }
            }
        }

        /// Keep one copy per message attachment in the app's temporary folder for Quick Look.
        private static func store(_ content: PhoneModel.Content, key: String, video: Bool) throws -> URL {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Myteam-media", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var ext = ((content.name ?? "") as NSString).pathExtension.lowercased()
            if ext.isEmpty || ext.count > 5 { ext = video ? "mp4" : "jpg" }
            let safe = key.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? String($0) : "-" }.joined()
            let url = folder.appendingPathComponent(safe + "." + ext)
            try content.data.write(to: url, options: .atomic)
            return url
        }

        private static func cover(_ data: Data, movie: URL?) async -> Data? {
            let image: UIImage?
            if let file = movie {
                let generator = AVAssetImageGenerator(asset: AVURLAsset(url: file))
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 640, height: 640)
                image = (try? await generator.image(at: .zero).image).map { UIImage(cgImage: $0) }
            } else {
                image = UIImage(data: data)
            }
            return image.flatMap { PickedMedia.shrink($0, edge: 640) }?.jpegData(compressionQuality: 0.72)
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if action.request.url?.absoluteString == "about:blank" { decisionHandler(.allow); return }
            decisionHandler(.cancel)
            if action.navigationType == .linkActivated, let url = action.request.url,
               ["https", "http"].contains(url.scheme?.lowercased() ?? "") {
                openLink(url)
            }
        }
    }
}

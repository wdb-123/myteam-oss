import SwiftUI
import WebKit
import AVFoundation

/// One local document per transcript. Only the signed bundle supplies code.
/// Conversation strings cross the bridge as data, never as HTML or script.
struct Transcript: UIViewRepresentable {
    let model: PhoneModel
    var report: RemotePacket.Item? = nil
    /// The conversation is on screen and the app in front. New messages that arrive otherwise get a divider.
    var active = true
    @Environment(\.dynamicTypeSize) private var size

    struct Page: Encodable, Equatable {
        let recipient: String
        let items: [RemotePacket.Item]
        let more: Bool
        let empty: String
        var pending: [String] = []
        var active = true
        var lastRead: String?
    }
    /// A reply still being written. Sent on its own so a growing draft never re-sends the page.
    struct Live: Encodable, Equatable {
        let id: String
        let m: String
        let who: String
        let x: String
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
        scripts.add(context.coordinator, name: "read")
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
        var portraits: [String:Int] = [:]
        let rows = report.map { [$0] } ?? model.items
        let live = report == nil ? model.liveDrafts(for: model.recipient).map { draft in
            Live(id: PhoneModel.draftKey(draft.id, draft.member), m: draft.member, who: model.members.first { $0.id == draft.member }?.name ?? "员工", x: draft.text)
        } : []
        for (id, avatar) in rows.compactMap({ row in row.m.map { ($0, row.avatar) } }) + live.map({ ($0.m, nil) })
        where portraits[id] == nil {
            if let index = model.members.first(where: { $0.id == id })?.avatar ?? avatar { portraits[id] = index }
        }
        let page = Page(recipient: report?.id ?? model.recipient, items: rows, more: report == nil && model.hasMore,
                        empty: model.loaded ? "暂无消息" : (model.online ? "同步对话…" : "等待 Mac 连接"),
                        pending: report == nil ? model.echoes(for: model.recipient) : [],
                        active: report != nil || active, lastRead: report == nil ? model.lastRead(model.recipient) : nil)
        context.coordinator.display(page, live: live, portraits: portraits, size: size, in: web)
    }

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        web.configuration.userContentController.removeScriptMessageHandler(forName: "historyPage")
        web.configuration.userContentController.removeScriptMessageHandler(forName: "openDocument")
        web.configuration.userContentController.removeScriptMessageHandler(forName: "openLink")
        web.configuration.userContentController.removeScriptMessageHandler(forName: "copyText")
        web.configuration.userContentController.removeScriptMessageHandler(forName: "media")
        web.configuration.userContentController.removeScriptMessageHandler(forName: "read")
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
        private var live: [Live] = []
        private var rendered: (page: Page, live: [Live])?
        /// Portraits the page already holds, by member. Each is sent once, not with every update.
        private var portraits: [String: Int] = [:]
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

        func display(_ page: Page, live: [Live], portraits: [String: Int], size: DynamicTypeSize, in web: WKWebView) {
            guard latest != page || self.live != live || self.size != size || wanted != portraits else { return }
            latest = page
            self.live = live
            self.size = size
            wanted = portraits
            guard ready else { return }
            send(wanted, to: web)
            render(web)
        }
        private var wanted: [String: Int] = [:]

        private func send(_ wanted: [String: Int], to web: WKWebView) {
            let fresh = wanted.filter { portraits[$0.key] != $0.value }
            guard !fresh.isEmpty else { return }
            var uris: [String: String] = [:]
            for (id, index) in fresh { if let uri = PhonePortrait.get(index)?.uri { uris[id] = uri } }
            portraits.merge(fresh) { $1 }
            guard !uris.isEmpty else { return }
            web.callAsyncJavaScript("window.setPortraits(map)", arguments: ["map": uris], in: nil, in: .page, completionHandler: nil)
        }

        private func render(_ web: WKWebView) {
            guard let latest else { return }
            // A draft that grew while the page stayed the same is a small update of its own.
            if let rendered, rendered.page == latest, rendered.live != live, let data = try? JSONEncoder().encode(live) {
                self.rendered = (latest, live)
                web.callAsyncJavaScript("window.updateDrafts(JSON.parse(payload))",
                                        arguments: ["payload": String(decoding: data, as: UTF8.self)], in: nil, in: .page, completionHandler: nil)
                return
            }
            rendered = (latest, live)
            renderPage(web)
        }

        private func renderPage(_ web: WKWebView) {
            #if DEBUG
            let began = Date()
            #endif
            guard let latest, let data = try? JSONEncoder().encode(latest), let drafts = try? JSONEncoder().encode(live) else { return }
            #if DEBUG
            TranscriptStats.shared.web = web
            let encoded = Date().timeIntervalSince(began)
            #endif
            web.callAsyncJavaScript("window.updateChat(JSON.parse(payload), JSON.parse(drafts))",
                                    arguments: ["payload":String(decoding: data, as: UTF8.self), "drafts": String(decoding: drafts, as: UTF8.self)],
                                    in: nil, in: .page) { [weak self] result in
                #if DEBUG
                TranscriptStats.shared.add(bytes: data.count, encode: encoded, total: Date().timeIntervalSince(began))
                #endif
                if case .failure = result { self?.model.notice = "对话排版加载失败，请重新打开手机端。" }
                #if DEBUG
                if case .success = result, latest.items == [MyteamPhone.sample],
                   ProcessInfo.processInfo.environment["MYTEAM_CHECK_FIGURES"] == "1" {
                    web.takeSnapshot(with: nil) { image, _ in
                        try? image?.pngData()?.write(to: MyteamPhone.sampleURL, options: .atomic)
                    }
                }
                #endif
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            ready = true
            portraits = [:]
            rendered = nil
            send(wanted, to: webView)
            render(webView)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { load(webView) }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame else { return }
            if message.name == "read" {
                guard let body = message.body as? [String: Any], let recipient = body["recipient"] as? String,
                      let id = body["id"] as? String, id.count <= 64 else { return }
                model.markRead(recipient, id: id)
                return
            }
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

#if DEBUG
/// Bench-only counters for transcript updates.
@MainActor final class TranscriptStats {
    static let shared = TranscriptStats()
    weak var web: WKWebView?
    private(set) var renders = 0
    private(set) var bytes = 0
    private(set) var encode: TimeInterval = 0
    private(set) var total: TimeInterval = 0
    private(set) var slowest: TimeInterval = 0
    func add(bytes: Int, encode: TimeInterval, total: TimeInterval) {
        renders += 1; self.bytes += bytes; self.encode += encode; self.total += total; slowest = max(slowest, total)
    }
    func reset() { renders = 0; bytes = 0; encode = 0; total = 0; slowest = 0 }
    var summary: String {
        guard renders > 0 else { return "renders=0" }
        return String(format: "renders=%d avgKB=%.1f avgEncodeMs=%.1f avgRenderMs=%.1f maxRenderMs=%.1f",
                      renders, Double(bytes) / Double(renders) / 1024, encode / Double(renders) * 1000,
                      total / Double(renders) * 1000, slowest * 1000)
    }
}
#endif

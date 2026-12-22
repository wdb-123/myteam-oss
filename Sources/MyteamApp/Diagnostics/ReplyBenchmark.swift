import SwiftUI
import MyteamCore

/// Exercise the real chat views with heavy entries that may be outside the most recent page.
/// Only aggregate dimensions, counts and timings leave the window.
@MainActor enum ReplyBenchmark {
    struct Item {
        let body: String
        let directory: String?
        let separators: Int
    }

    static func run(copy: URL) {
        guard copy.resolvingSymlinksInPath().standardizedFileURL != DemoStore.localFile.resolvingSymlinksInPath().standardizedFileURL,
              FileManager.default.fileExists(atPath: copy.path) else { exit(2) }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let store = DemoStore(storage: copy)
        guard store.live && !store.locked else { exit(2) }
        var images = [ChatAttachment]()
        func collect(_ files: [ChatAttachment]?) {
            for file in files ?? [] where file.image && images.count < 12 && !images.contains(file) { images.append(file) }
        }
        var replies = [Item]()
        for event in store.workspace.events {
            switch event.kind {
            case .report(let role, let message, let file):
                let body = file?.fullReply(for: message) ?? message
                let separators = body.utf8.reduce(0) { $0 + ($1 == 124 ? 1 : 0) }
                replies.append(Item(body: body, directory: store.workspace.roles[role]?.directory, separators: separators))
            case .dispatch(let tasks): tasks.forEach { collect($0.attachments) }
            default: break
            }
        }
        for turn in store.business.secretaryTurns ?? [] { collect(turn.attachments) }
        let longest = Array(replies.sorted { $0.body.count > $1.body.count }.prefix(1))
        let tables = Array(replies.filter { $0.separators > 0 && $0.body != longest.first?.body }
            .sorted { $0.separators > $1.separators }.prefix(2))
        guard !longest.isEmpty, !tables.isEmpty, !images.isEmpty else { print("Missing long, table or image samples"); exit(2) }
        print("sample longest=\(longest[0].body.count) tableReplies=\(tables.count) images=\(images.count)")
        let frame = NSRect(x: 0, y: 0, width: 920, height: 720)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        let host = NSHostingView(rootView: AnyView(EmptyView()))
        window.contentView = host
        window.orderFrontRegardless()
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "Reply benchmark")
        Task { @MainActor in
            defer { ProcessInfo.processInfo.endActivity(activity) }
            @MainActor func scrollView(_ view: NSView) -> NSScrollView? {
                if let scroll = view as? NSScrollView { return scroll }
                for child in view.subviews { if let scroll = scrollView(child) { return scroll } }
                return nil
            }
            var failed = false
            for round in 1...3 {
                for (name, items) in [("long", longest), ("tables", tables), ("images", [Item]())] {
                    let start = ContinuousClock.now
                    host.rootView = AnyView(ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(items.indices, id: \.self) { i in
                                ChatReply(source: items[i].body, directory: items[i].directory).equatable()
                            }
                            if items.isEmpty {
                                ForEach(images) { item in ReplyPicture(attachment: item, store: store, reuse: {}) }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
                    }.id(name).frame(width: frame.width, height: frame.height))
                    try? await Task.sleep(for: .milliseconds(3))
                    window.layoutIfNeeded()
                    window.displayIfNeeded()
                    let open = milliseconds(start)
                    try? await Task.sleep(for: .milliseconds(350))
                    if round == 1 && name == "tables" {
                        let counts = tables.map { item in
                            ReplyDocument.parse(item.body).blocks.reduce(0) { n, block in
                                if case .table(_, let rows) = block.content { return n + rows.count }
                                return n
                            }
                        }
                        guard counts.allSatisfy({ $0 > 0 }) else { print("No Markdown table in sample"); exit(2) }
                        print("table rows including headers", counts.reduce(0, +))
                    }
                    if items.isEmpty && !images.allSatisfy({ ReplyPicture.thumbnail($0, store) != nil }) {
                        print("Missing image previews after settling"); exit(2)
                    }
                    guard let scroll = scrollView(host), let doc = scroll.documentView else { exit(2) }
                    let end = max(0, doc.frame.height - scroll.contentSize.height)
                    guard end > 0 else { print("Sample did not scroll", name); exit(2) }
                    var times = [Double]()
                    for i in 0...80 {
                        let before = ContinuousClock.now
                        scroll.contentView.scroll(to: NSPoint(x: 0, y: end * CGFloat(40 - abs(40 - i)) / 40))
                        scroll.reflectScrolledClipView(scroll.contentView)
                        window.layoutIfNeeded()
                        window.displayIfNeeded()
                        try? await Task.sleep(for: .milliseconds(16))
                        times.append(max(0, milliseconds(before) - 16))
                    }
                    times.sort()
                    print(name, round, "range", Int(end), String(format: "open %.1f scroll-delay-p95 %.1f max %.1f ms", open, times[76], times.last!))
                    if open > 250 || times.last! > 250 { failed = true }
                }
            }
            if !failed { print("PASS: 3 reply samples, 3 rounds") }
            exit(failed ? 1 : 0)
        }
        app.run()
    }

    private static func milliseconds(_ start: ContinuousClock.Instant) -> Double {
        let dt = start.duration(to: .now).components
        return Double(dt.seconds) * 1000 + Double(dt.attoseconds) / 1e15
    }
}

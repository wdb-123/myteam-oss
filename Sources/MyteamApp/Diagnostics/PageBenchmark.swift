import MyteamNavigation
import SwiftUI
import MyteamCore
import MyteamDesktop

/// The transparent navigation fixture must never accept the user's keyboard
/// input. The composer can still become first responder inside its window.
private final class NavigationBenchmarkWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Measure navigation through the real SwiftUI hierarchy. Use a disposable SQLite backup only.
@MainActor enum PageBenchmark {
    /// A clean machine and a developer machine exercise the same local workload.
    /// Workspace.submit/finish record events only. No model, login or outbound request.
    private static func seed(_ url: URL) throws {
        precondition(ChatReply.preview("短回复") == nil)
        precondition(ChatReply.preview(String(repeating: "长", count: 901))?.count == 381)
        precondition(ChatReply.preview(String(repeating: "行\n", count: 20)) != nil)
        let demo = AppStore()
        demo.snapshotOperations(summary: "性能测试")
        demo.snapshotProject(running: false)
        var archive = Archive()
        archive.live = true
        archive.projects = demo.workspace
        archive.business = demo.business
        archive.customers = demo.customers
        var radar = Radar()
        radar.keywords = ["求推荐 CRM", "客户管理工具"]
        radar.leads = (0..<60).map { index in
            Lead(link: "https://www.zhihu.com/question/\(index)", name: "公开昵称 \(index)", excerpt: String(repeating: "有没有好用的客户管理工具？", count: 1 + index % 4),
                 score: 30 + index % 70, reason: "在找同类工具", company: index % 9 == 0, contact: index % 9 == 0 ? "https://example.com/contact" : nil)
        }
        archive.business?.radar = radar
        // A library of a year of daily paper reports, each with a long reading.
        let topics = ["VLA", "JEPA", "世界模型", "AI4S", "机器人", "触觉/力控"]
        let section = "| 任务 | 基线 | 方法 |\n|---|---:|---:|\n| 插接 | 40% | 80% |\n\n本地演示解读，核对实验配置与结论。"
        var papers: [Paper] = []
        for index in 0..<240 {
            let sections: [String] = (1...(index == 0 ? 40 : 6)).map { (n: Int) -> String in "## 第 \(n) 节\n\n" + section }
            let id = String(format: "26%02d.%05d", 1 + index % 12, 10_000 + index)
            let tags = [topics[index % topics.count], topics[(index + 2) % topics.count]]
            let added = Date(timeIntervalSince1970: 1_790_000_000 + Double(index) * 3_600)
            papers.append(Paper(title: "Benchmark Paper \(index): Robust Policies for Bimanual Manipulation", authors: ["作者 \(index)"], year: 2026,
                                arxiv: id, tags: tags, reading: sections.joined(separator: "\n\n"), added: added, task: "你搜 VLA 的模型最新论文"))
        }
        archive.papers = papers
        archive.business?.secretaryTurns = (0..<8).map { index in
            var turn = SecretaryTurn("整理第 \(index) 次讨论", model: demo.secretaryModel)
            turn.response.result = String(repeating: "### 讨论要点\n\n请与负责人核对日期、交付范围和后续计划。\n\n", count: 180)
            return turn
        }
        let team = archive.projects.active
        precondition(team.count >= 6)
        archive.tokenArchive = TokenArchive()
        for index in 0..<192 {
            let role = team[index % team.count]
            let request = "请核对第 \(index) 份交付记录" + (index == 191 ? String(repeating: "长文档内容", count: 800) : "")
            let tasks = archive.projects.submit(request, to: role)
            precondition(tasks.count == 1)
            let count = index == 191 ? 400 : (index % 3 == 0 ? 36 : 2)
            let body = (1...count).map { "## 交付 \(index) · \($0)\n\n**检查结果** 本地演示记录已核对。" }.joined(separator: "\n\n")
            archive.projects.finish(tasks[0], summary: body)
            archive.tokenArchive?.append(TokenReceipt(message: tasks[0].id, role: role, engine: Engine.allCases[index % 3],
                model: nil, activity: "员工任务", usage: TokenUsage(input: 4000 + index, cached: 3000, output: 350), failed: false))
        }
        try TeamDatabase(url: url).save(archive)
    }

    /// Eight computers, five paired with frames, kept in memory. No SSH connection is opened.
    static func desktopFixture() {
        DesktopThumbnails.live = false
        let systems: [DesktopOS?] = [.mac, .windows, .linux, .windows, .linux, nil, nil, nil]
        let cards = systems.enumerated().map { index, os in
            var card = DesktopProfile()
            card.name = "工作电脑 \(index + 1)"
            card.host = "192.0.2.\(20 + index)"
            card.user = "member\(index)"
            card.os = os
            return card
        }
        let frame = NSImage(size: NSSize(width: 480, height: 300), flipped: false) { rect in
            NSColor(calibratedRed: 0.16, green: 0.3, blue: 0.5, alpha: 1).setFill()
            rect.fill()
            NSColor.white.withAlphaComponent(0.8).setFill()
            NSRect(x: 24, y: 220, width: 300, height: 40).fill()
            return true
        }
        DesktopThumbnails.seed = Dictionary(uniqueKeysWithValues: cards.prefix(5).map { ($0.id, frame) })
        DesktopPanel.fixture = cards
    }

    static func run(copy: URL) {
        let options = ProcessInfo.processInfo.environment
        let fixture = options["MYTEAM_PERF_SEED"] == "1"
        guard copy.resolvingSymlinksInPath().path != AppStore.localFile.resolvingSymlinksInPath().path,
              FileManager.default.fileExists(atPath: copy.path) != fixture else { exit(2) }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        if fixture {
            do { try seed(copy) } catch { print("FAIL: cannot seed benchmark"); exit(2) }
        }
        let store = AppStore(storage: copy)
        guard store.live, store.savingError == nil else { exit(2) }
        desktopFixture()
        store.classic = options["MYTEAM_SIMPLE"] == nil
        store.loadCatalog()
        store.openChat(nil)
        let draft = "性能测试草稿，不发送"
        store.draft = draft
        let members = store.active
        let rounds = max(3, min(30, Int(options["MYTEAM_ROUNDS"] ?? "") ?? 6))
        let limits = options["MYTEAM_PERF_GATE"] == "1"
        let window = NavigationBenchmarkWindow(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: WorkbenchWindow(store: store).environment(\.colorScheme, .light).environment(\.scenePhase, .active))
        window.ignoresMouseEvents = true
        window.alphaValue = 0
        window.orderFrontRegardless()
        let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "Page benchmark")
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            @MainActor func editor(in view: NSView) -> MessageView? {
                if let editor = view as? MessageView { return editor }
                for child in view.subviews {
                    if let found = editor(in: child) { return found }
                }
                return nil
            }
            do {
                try await store.pluginHost.review(PluginPackageChecks.bench(copy.deletingLastPathComponent().appendingPathComponent("bench-plugin")))
                if let package = try store.pluginHost.install() { await store.pluginHost.listViews(of: package) }
            } catch { print("FAIL: cannot install benchmark plugin: \(error.localizedDescription)"); exit(2) }
            guard let original = editor(in: window.contentView!) else { preconditionFailure("missing chat input") }
            var samples: [String: [Double]] = [:]
            var stalls: [String: Double] = [:]
            @MainActor func measure(_ name: String, returning: Bool = false, recipient: Role? = nil, _ change: () -> Void) async {
                let start = ContinuousClock.now
                change()
                // Let SwiftUI commit the state change and flush the AppKit hierarchy.
                try? await Task.sleep(for: .milliseconds(3))
                window.layoutIfNeeded()
                window.displayIfNeeded()
                let dt = start.duration(to: .now).components
                samples[name, default: []].append(Double(dt.seconds) * 1000 + Double(dt.attoseconds) / 1e15)
                if returning {
                    // Report the failed invariant without logging any chat or draft text.
                    let checks = [
                        ("desk", store.onDesk), ("chat", store.showingChat),
                        ("recipient", store.groupFilter == recipient), ("draft", store.draft == draft),
                        ("editable", original.isEditable), ("same editor", editor(in: window.contentView!) === original),
                        ("editor text", original.string == draft), ("isolated keyboard", !window.isKeyWindow)
                    ]
                    for (key, valid) in checks where !valid {
                        FileHandle.standardError.write(Data("FAIL: \(name) round \(samples[name]?.count ?? 0) changed \(key)\n".utf8))
                        exit(1)
                    }
                } else {
                    precondition(!original.isEditable, "hidden chat input still editable")
                }
                // Include the delayed history pass and detect stalls after the first layout.
                let deadline = ContinuousClock.now + .milliseconds(90)
                repeat {
                    let before = ContinuousClock.now
                    try? await Task.sleep(for: .milliseconds(5))
                    let delta = before.duration(to: .now).components
                    let wait = Double(delta.seconds) * 1000 + Double(delta.attoseconds) / 1e15 - 5
                    stalls[name] = max(stalls[name] ?? 0, wait)
                } while ContinuousClock.now < deadline
            }
            for _ in 0..<rounds {
                for (i, role) in members.enumerated() {
                    await measure("chat-\(i)", returning: true, recipient: role) { store.openChat(role) }
                }
                await measure("member-group", returning: true) { store.openChat(nil) }
                await measure("secretary", returning: true, recipient: .secretary) { store.openChat(.secretary) }
                await measure("group", returning: true) { store.openChat(nil) }
                await measure("notifications", returning: true) { store.classicRails.notificationsOpen.toggle() }
                await measure("focus", returning: true) { store.classicRails.focused = true }
                await measure("unfocus", returning: true) { store.classicRails.focused = false }
                await measure("left-rail", returning: true) { store.classicRails.toggle(left: true) }
                await measure("right-rail", returning: true) { store.classicRails.toggle(left: false) }
                await measure("restore-rails", returning: true) {
                    store.classicRails.leftCollapsed = false
                    store.classicRails.rightCollapsed = false
                }
                await measure("plugins") { store.showMarket() }
                precondition(store.activePage == .plugins)
                await measure("return-plugins", returning: true) { store.returnToChat() }
                await measure("package") { store.navigation.openPackage("bench/main/panel") }
                precondition(store.activePage == .package && store.plugin("bench")?.pages.contains(where: store.isOpen) == true)
                await measure("return-package", returning: true) { store.returnToChat() }
                await measure("memory") { store.infoTab = "access"; store.navigate(to: .memory) }
                // Shared memory, then the three raw records, then access.
                for tab in ["notes", "resources", "talks", "runs", "access"] {
                    await measure(tab) { store.infoTab = tab }
                    precondition(store.activePage == .memory && store.infoTab == tab)
                    if tab == "notes" {
                        await measure("return-notes", returning: true) { store.returnToChat() }
                        await measure("reopen-notes") { store.navigate(to: .memory) }
                        precondition(store.activePage == .memory && store.infoTab == tab)
                    }
                }
                await measure("desk", returning: true) { store.returnToChat() }
                await measure("board") { store.openBoard() }
                await measure("return-board", returning: true) { store.returnToChat() }
                await measure("desktop") { store.openDesktop() }
                precondition(store.activePage == .desktops && DesktopPanel.fixture?.count == 8)
                await measure("return-desktop", returning: true) { store.returnToChat() }
                // Pairing changes the computers page: an empty page, then the live card grid again.
                await measure("desktop-empty") { DesktopPanel.fixture = []; store.openDesktop() }
                precondition(store.activePage == .desktops)
                await measure("return-desktop-empty", returning: true) { store.returnToChat() }
                await measure("desktop-cards") { desktopFixture(); store.openDesktop() }
                precondition(store.activePage == .desktops && DesktopPanel.fixture?.count == 8)
                await measure("return-desktop-cards", returning: true) { store.returnToChat() }
                // Device cards moved from the memory page to the computers page.
                await measure("devices") { store.showDevices() }
                precondition(store.activePage == .desktops && store.navigation.showingDevices)
                await measure("return-devices", returning: true) { store.returnToChat() }
                await measure("desktop-after-devices") { store.openDesktop() }
                precondition(store.activePage == .desktops && !store.navigation.showingDevices)
                await measure("return-desktop-after-devices", returning: true) { store.returnToChat() }
                // `/desktop`: the picker, one computer's full-width viewer, then back. No SSH or VNC connection.
                RemoteDesktopMode.offline = true
                await measure("remote-desktop-picker") { store.toggleRemoteDesktop("") }
                precondition(store.remoteDesktop != nil && store.remoteDesktop?.profile == nil)
                await measure("remote-desktop") {
                    if let card = DesktopPanel.fixture?.first(where: { $0.os == .linux }) { store.remoteDesktop?.open(card) }
                }
                precondition(store.remoteDesktop?.profile?.os == .linux)
                await measure("return-remote-desktop", returning: true) { store.toggleRemoteDesktop("") }
                precondition(store.remoteDesktop == nil)
                RemoteDesktopMode.offline = false
                // The radar is a switch inside the customers page.
                await measure("radar") { store.showRadar() }
                precondition(store.activePage == .customers && store.navigation.showingRadar)
                await measure("return-radar", returning: true) { store.returnToChat() }
                await measure("customers-after-radar") { store.navigation.showingRadar = false; store.navigate(to: .customers) }
                precondition(store.activePage == .customers && !store.navigation.showingRadar)
                // The research library: the page, then back to the chat with the draft kept.
                await measure("research") { store.showResearch() }
                precondition(store.activePage == .research && (!fixture || store.papers.count == 240))
                await measure("return-research", returning: true) { store.returnToChat() }
                for page in [Page.projects, .research, .customers, .books] {
                    await measure(page.rawValue) { store.navigate(to: page) }
                }
                await measure("tokens") { store.operationsSection = .tokens }
                precondition(store.activePage == .books && store.operationsSection == .tokens)
                if fixture {
                    precondition(store.tokenBook.rows.count == 192)
                    let query = RemotePacket("tokenUsage", n: 0)
                    let summary = store.phoneTokenUsage(query)
                    precondition(summary.usageTotal?.count == 192 && summary.usageRows?.isEmpty == false)
                    if let member = summary.usageRows?.first {
                        let detail = store.phoneTokenUsage(.init("tokenUsage", member: member.id, n: 0))
                        precondition(detail.usageTotal?.input == member.input && detail.usageRows?.first?.date != nil)
                    }
                }
                await measure("return-tokens", returning: true) { store.returnToChat() }
                await measure("reopen-tokens") { store.navigate(to: .books) }
                precondition(store.activePage == .books && store.operationsSection == .tokens)
                await measure("overview") { store.operationsSection = .overview }
                if let studio = Page(rawValue: "studio") {
                    await measure("studio") { store.navigate(to: studio) }
                }
                await measure("return", returning: true) { store.returnToChat() }
            }
            print("events=\(store.workspace.events.count) catalog=\(store.catalog.count) runs=\(store.workspace.runs.count)")
            var failures = 0
            for key in samples.keys.sorted() {
                let times = samples[key]!
                let warm = times.dropFirst().sorted()
                let median = (warm[(warm.count - 1) / 2] + warm[warm.count / 2]) / 2
                let p95 = warm[Int(ceil(Double(warm.count) * 0.95)) - 1]
                let late = stalls[key] ?? 0
                let worst = max(times.max()!, late)
                let slow = worst > 250 || median > 150
                if slow { failures += 1 }
                print(key, String(format: "first %.1f repeat-median %.1f p95 %.1f max %.1f stall %.1f ms", times[0], median, p95, times.max()!, late), slow ? "SLOW" : "OK")
            }
            let rails = store.classicRails
            rails.measuring = true
            rails.focused = true
            try? await Task.sleep(for: .milliseconds(250))
            precondition(rails.measuredCenterWidth == 920, "focus width")
            store.openDesktop()
            try? await Task.sleep(for: .milliseconds(250))
            precondition(!original.isEditable && rails.measuredCenterWidth > 920, "focused desktop")
            store.returnToChat()
            try? await Task.sleep(for: .milliseconds(250))
            precondition(original.isEditable && editor(in: window.contentView!) === original && rails.measuredCenterWidth == 920)
            rails.focused = false
            try? await Task.sleep(for: .milliseconds(250))
            precondition(abs(rails.measuredCenterWidth - rails.centerWidth(window.contentView!.bounds.width - 20)) < 1, "restore rails")
            ProcessInfo.processInfo.endActivity(awake)
            window.orderOut(nil)
            print("scenarios=\(samples.count) rounds=\(rounds) slow=\(failures)")
            exit(limits && failures > 0 ? 1 : 0)
        }
        app.run()
    }
}

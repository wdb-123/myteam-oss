import SwiftUI
import MyteamCore
import MyteamNavigation
import os

extension LaunchMyteam {
    /// Resize, filter and scroll a *copy* of a real conversation. Fails when the window stops responding.
    @MainActor static func stressChat(_ database: URL) {
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        let store = DemoStore(storage: database)
        guard store.live, store.savingError == nil else { fatalError("cannot open copy") }
        store.navigate(to: .desk)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: WorkbenchWindow(store: store).environment(\.colorScheme, .light).environment(\.scenePhase, .active))
        window.alphaValue = 0
        window.orderFrontRegardless()
        // A hidden window would be put to sleep by App Nap and look slow.
        let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "stress check")
        defer { ProcessInfo.processInfo.endActivity(awake) }
        let beat = OSAllocatedUnfairLock(initialState: (Date(), "start"))
        Thread.detachNewThread {
            while true {
                Thread.sleep(forTimeInterval: 0.5)
                let (last, step) = beat.withLock { $0 }
                if Date().timeIntervalSince(last) > 12 { print("FAIL: window frozen at \(step)"); exit(1) }
            }
        }
        Task { @MainActor in
            var slowest = 0.0
            var busy = 0.0
            var slowName = ""
            var slowSteps = 0
            @MainActor func settle(_ name: String) async {
                let began = Date()
                beat.withLock { $0 = (began, name) }
                try? await Task.sleep(for: .milliseconds(12))
                window.layoutIfNeeded()
                var usage = rusage()
                getrusage(RUSAGE_SELF, &usage)
                let cpu = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
                let took = cpu - busy
                busy = cpu
                if took > 0.25 { slowSteps += 1 }
                if took > slowest { (slowest, slowName) = (took, name) }
            }
            @MainActor func scrollers(_ view: NSView) -> [NSScrollView] {
                if let found = view as? NSScrollView { return [found] }
                return view.subviews.flatMap { scrollers($0) }
            }
            await settle("open")
            let opened = slowest
            (slowest, slowSteps) = (0, 0)
            let words = store.draft
            for i in 0..<40 { store.draft += "字"; await settle("key \(i)") }
            print("open \(Int(opened * 1000)) ms, slowest key \(Int(slowest * 1000)) ms")
            store.draft = words
            for page in [Page.books, .projects, .customers, .memory, .desk] { store.navigate(to: page); await settle("page \(page.rawValue)") }
            let filters: [Role?] = [nil] + store.active.map(Optional.some) + [.secretary, nil]
            for (i, filter) in filters.enumerated() {
                store.filterGroup(filter)
                await settle("filter \(i)")
                for size in [NSSize(width: 1800, height: 1098), NSSize(width: 1800, height: 1130), NSSize(width: 1440, height: 900),
                             NSSize(width: 1237, height: 777), NSSize(width: 1050, height: 690)] {
                    window.setContentSize(size)
                    await settle("filter \(i) size \(Int(size.width))x\(Int(size.height))")
                    // Wheel-sized steps up through the history and back, then a jump.
                    for step in 0..<90 {
                        for view in scrollers(window.contentView!) {
                            guard let document = view.documentView else { continue }
                            let end = max(0, document.frame.height - view.contentSize.height)
                            let now = view.contentView.bounds.origin.y
                            let y = step == 89 ? end : min(end, max(0, now + (step < 60 ? -137 : 211)))
                            view.contentView.scroll(to: NSPoint(x: 0, y: y))
                            view.reflectScrolledClipView(view.contentView)
                        }
                        await settle("filter \(i) size \(Int(size.width)) step \(step)")
                    }
                }
            }
            print("PASS: \(store.workspace.events.count) messages, slowest step \(Int(slowest * 1000)) ms of work (\(slowName)), \(slowSteps) over 250 ms")
            exit(0)
        }
        application.run()
    }

    /// Members work and report in a *copy* of the real team while the user types, scrolls and changes pages.
    /// The window is really drawn (almost transparent), and the time the main thread cannot answer is measured.
    @MainActor static func workingChat(_ database: URL) {
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        let store = DemoStore(storage: database)
        guard store.live, store.savingError == nil else { fatalError("cannot open copy") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("myteam-live-\(UUID())")
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let long = store.workspace.artifacts.map(\.body).max { $0.count < $1.count } ?? sampleReply
        let event = try! JSONSerialization.data(withJSONObject: ["type": "result", "subtype": "success", "is_error": false, "session_id": UUID().uuidString.lowercased(), "result": String(long.prefix(12_000))] as [String: Any])
        try! event.write(to: dir.appendingPathComponent("reply"))
        // A stand-in that answers after two seconds. No real tool is started.
        let tool = dir.appendingPathComponent("claude")
        try! "#!/bin/sh\ncat > /dev/null\nsleep 2\ncat '\(dir.path)/reply'\necho\n".write(to: tool, atomically: true, encoding: .utf8)
        try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        store.locate = { $0 == .claude ? tool : nil }
        store.signedIn = { $0 == .claude }
        let members = store.active.filter { store.workspace.roles[$0]?.directory != nil }.prefix(2)
        for role in members { store.configure(role, .claude, reset: true) }
        for engine in Engine.allCases { store.status[engine] = engine == .claude ? "已登录" : "未登录" }
        store.classic = ProcessInfo.processInfo.environment["MYTEAM_CLASSIC"] != nil
        store.filterGroup(nil); store.draft = ""; store.navigate(to: .desk)
        let window = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 1440, height: 900), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: WorkbenchWindow(store: store).environment(\.colorScheme, .light).environment(\.scenePhase, .active))
        window.alphaValue = 0.02
        window.ignoresMouseEvents = true
        window.level = .floating
        window.orderFrontRegardless()
        let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "stress check")
        struct Wait { var name = "open"; var all: [String: [Double]] = [:] }
        let waits = OSAllocatedUnfairLock(initialState: Wait())
        Thread.detachNewThread {
            while true {
                let (began, done) = (Date(), DispatchSemaphore(value: 0))
                DispatchQueue.main.async { done.signal() }
                done.wait()
                let took = Date().timeIntervalSince(began) * 1000
                waits.withLock { $0.all[$0.name, default: []].append(took) }
                Thread.sleep(forTimeInterval: 0.004)
            }
        }
        @MainActor func phase(_ name: String) { waits.withLock { $0.name = name } }
        @MainActor func scrollers(_ view: NSView) -> [NSScrollView] {
            if let found = view as? NSScrollView { return [found] }
            return view.subviews.flatMap { scrollers($0) }
        }
        @MainActor func wheel(_ count: Int) async {
            guard let view = scrollers(window.contentView!).max(by: { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }), let document = view.documentView else { return }
            for step in 0..<count {
                let end = max(0, document.frame.height - view.contentSize.height)
                let y = min(end, max(0, view.contentView.bounds.origin.y + (step < count / 2 ? -60 : 60)))
                view.contentView.scroll(to: NSPoint(x: 0, y: y)); view.reflectScrolledClipView(view.contentView)
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            let saving = ContinuousClock().measure { for _ in 0..<20 { store.save() } }
            print("save \(Int(saving / .milliseconds(1)) / 20) ms")
            func spent() -> Double { var u = rusage(); getrusage(RUSAGE_SELF, &u); return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6 }
            let before = spent()
            phase("idle"); try? await Task.sleep(for: .seconds(3))
            // Includes the probe itself, which wakes 250 times a second.
            print("idle cpu \(Int((spent() - before) / 3 * 100))%")
            // Repeats one kind of change so that a profiler can see where the time goes.
            if let only = ProcessInfo.processInfo.environment["MYTEAM_REPEAT"] {
                for _ in 0..<25 {
                    if only == "filter" { for role in store.active { store.filterGroup(role); try? await Task.sleep(for: .milliseconds(120)) }; store.filterGroup(nil) }
                    else { store.navigate(to: Page(rawValue: only) ?? .memory); try? await Task.sleep(for: .milliseconds(250)); store.navigate(to: .desk) }
                    try? await Task.sleep(for: .milliseconds(150))
                }
                exit(0)
            }
            phase("scroll"); await wheel(240)
            for (i, role) in members.enumerated() {
                phase("send"); store.draft = "@\(role.title) 请检查第 \(i) 项"; store.send(); if let plan = store.plan { store.confirm(plan) }
                try? await Task.sleep(for: .milliseconds(200))
            }
            let sent = store.running
            phase("working, typing")
            for _ in 0..<60 { store.draft += "字"; try? await Task.sleep(for: .milliseconds(40)) }
            phase("working, scroll"); await wheel(120)
            phase("report"); for _ in 0..<600 where store.running { try? await Task.sleep(for: .milliseconds(50)) }
            try? await Task.sleep(for: .seconds(1))
            store.draft = ""
            for page in [Page.books, .projects, .customers, .memory, .desk] { phase("page \(page.rawValue)"); store.navigate(to: page); try? await Task.sleep(for: .milliseconds(700)) }
            for (i, role) in store.active.enumerated() { phase("filter \(i)"); store.filterGroup(role); try? await Task.sleep(for: .milliseconds(700)) }
            phase("filter all"); store.filterGroup(nil); try? await Task.sleep(for: .milliseconds(700))
            for (name, values) in waits.withLock({ $0.all }).sorted(by: { $0.key < $1.key }) {
                let late = values.filter { $0 > 33 }
                print(name.padding(toLength: 18, withPad: " ", startingAt: 0), "worst \(Int(values.max() ?? 0)) ms, \(late.count) waits over 33 ms, \(Int(late.reduce(0, +))) ms in all")
            }
            var usage = rusage(); getrusage(RUSAGE_SELF, &usage)
            print("sent \(sent), cpu \(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) s")
            ProcessInfo.processInfo.endActivity(awake)
            try? FileManager.default.removeItem(at: dir)
            exit(0)
        }
        application.run()
    }
}

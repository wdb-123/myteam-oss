import AppKit
import SwiftUI
import MyteamCore
import os

/// Measures actual SwiftUI layout and display in an accessory window on a
/// private database copy. No agents, network, or production writes are involved.
@MainActor enum RailBenchmark {
    static func run(database: URL) {
        precondition(database.standardizedFileURL.resolvingSymlinksInPath() != AppStore.localFile.standardizedFileURL.resolvingSymlinksInPath(), "Use a database copy")
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let store = AppStore(storage: database)
        guard store.live, store.savingError == nil else { fatalError("cannot open database copy") }
        store.classic = true; store.navigate(to: .desk)
        store.filterGroup(nil)
        let rails = store.classicRails
        rails.measuring = true
        rails.rightCollapsed = false
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: WorkbenchWindow(store: store).environment(\.scenePhase, .active).environment(\.colorScheme, .light))
        window.alphaValue = 0.02; window.ignoresMouseEvents = true; window.orderFrontRegardless()
        let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "rail layout benchmark")
        let watchdog = OSAllocatedUnfairLock(initialState: Date())
        Thread.detachNewThread {
            while true {
                Thread.sleep(forTimeInterval: 0.5)
                if Date().timeIntervalSince(watchdog.withLock { $0 }) > 10 { print("FAIL: rail layout froze"); exit(1) }
            }
        }
        Task { @MainActor in
            var measurements: [String: [Double]] = [:], cpu: [String: [Double]] = [:], mismatches = 0
            func cpuSeconds() -> Double {
                var u = rusage(); getrusage(RUSAGE_SELF, &u)
                return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
            }
            @MainActor func measure(left: Bool, warm: Bool = false) async {
                let key = (left ? "left" : "right") + ((left ? rails.leftCollapsed : rails.rightCollapsed) ? "-expand" : "-collapse")
                watchdog.withLock { $0 = Date() }
                let width = rails.measuredCenterWidth
                let begin = ContinuousClock.now, startCPU = cpuSeconds()
                rails.toggle(left: left)
                let expected = rails.centerWidth((window.contentView?.bounds.width ?? 1440) - 20)
                repeat {
                    try? await Task.sleep(for: .milliseconds(2))
                    window.layoutIfNeeded(); window.displayIfNeeded()
                } while abs(rails.measuredCenterWidth - width) < 1 && begin.duration(to: .now) < .milliseconds(600)
                let elapsed = begin.duration(to: .now).components
                let ms = Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15
                let used = (cpuSeconds() - startCPU) * 1_000
                if !warm {
                    measurements[key, default: []].append(ms); cpu[key, default: []].append(used)
                    if abs(rails.measuredCenterWidth - expected) > 2 { mismatches += 1 }
                }
                try? await Task.sleep(for: .milliseconds(25))
            }
            for size in [NSSize(width: 1440, height: 900), NSSize(width: 1800, height: 1050), NSSize(width: 1200, height: 760)] {
                watchdog.withLock { $0 = Date() }
                window.setContentSize(size)
                try? await Task.sleep(for: .milliseconds(500)); window.layoutIfNeeded(); window.displayIfNeeded()
                for left in [true, false, true, false] { await measure(left: left, warm: true) }
                // Also exercises both folded together and both restored.
                for _ in 0..<5 { for left in [true, false, true, false] { await measure(left: left) } }
                precondition(!rails.leftCollapsed && !rails.rightCollapsed)
            }
            func stats(_ values: [Double]) -> String {
                let sorted = values.sorted(), p95 = min(sorted.count - 1, Int(ceil(Double(sorted.count) * 0.95)) - 1)
                return String(format: "n=%d median=%.1f p95=%.1f max=%.1f ms", sorted.count, sorted[sorted.count / 2], sorted[p95], sorted.last!)
            }
            print("OPTIMIZED messages=\(store.workspace.events.count) employees=\(store.active.count) layout-mismatches=\(mismatches)")
            for key in measurements.keys.sorted() { print("\(key): \(stats(measurements[key]!)); CPU \(stats(cpu[key]!))") }
            print("ALL: \(stats(measurements.values.flatMap { $0 })); CPU \(stats(cpu.values.flatMap { $0 }))")
            ProcessInfo.processInfo.endActivity(awake)
            window.orderOut(nil)
            exit(mismatches > 0 ? 1 : 0)
        }
        app.run()
    }
}

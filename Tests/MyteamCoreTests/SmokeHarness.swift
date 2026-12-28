import Foundation

// Passed checks across the run. Checks that expect a throw add to it in their catch blocks.
@MainActor var checks = 0

struct SmokeFailure {
    let group: String
    let message: String
    let file: String
    let line: UInt
}

@MainActor var smokeFailures: [SmokeFailure] = []
@MainActor var currentSmokeGroup = "-"

/// A failed expectation is recorded and the group goes on, so one run reports every failure.
/// `precondition`, `fatalError` and crashes still stop the whole run.
@MainActor func expect(_ predicate: @autoclosure () -> Bool, _ label: String, file: StaticString = #fileID, line: UInt = #line) {
    guard predicate() else {
        let failure = SmokeFailure(group: currentSmokeGroup, message: label, file: "\(file)", line: line)
        smokeFailures.append(failure)
        print("FAIL: [\(failure.group)] \(label) (\(failure.file):\(line))")
        return
    }
    checks += 1
}

struct SmokeGroup {
    let name: String
    let summary: String
    let run: @MainActor () async throws -> Void
    init(_ name: String, _ summary: String, _ run: @escaping @MainActor () async throws -> Void) {
        (self.name, self.summary, self.run) = (name, summary, run)
    }
}

@MainActor func runSmokeGroups(_ groups: [SmokeGroup], arguments: [String]) async -> Never {
    var picked: [String] = []
    var rest = arguments[...]
    while let flag = rest.popFirst() {
        switch flag {
        case "--list-groups":
            for group in groups { print(group.name.padding(toLength: 14, withPad: " ", startingAt: 0) + group.summary) }
            exit(0)
        case "--group":
            guard let name = rest.popFirst() else { print("usage: --group <name> [--group <name> ...] | --list-groups"); exit(2) }
            picked += name.split(separator: ",").map(String.init)
        default:
            // Earlier versions ignored unknown arguments and ran everything; keep that unless groups were asked for.
            if arguments.contains("--group") { print("unknown argument \(flag)"); exit(2) }
        }
    }
    let unknown = picked.filter { name in !groups.contains { $0.name == name } }
    guard unknown.isEmpty else {
        print("unknown group: \(unknown.joined(separator: ", ")); known: \(groups.map(\.name).joined(separator: ", "))")
        exit(2)
    }
    let selected = picked.isEmpty ? groups : groups.filter { picked.contains($0.name) }
    let clock = ContinuousClock()
    var rows: [String] = []
    for group in selected {
        currentSmokeGroup = group.name
        let before = (checks, smokeFailures.count)
        let started = clock.now
        do { try await group.run() }
        catch {
            smokeFailures.append(SmokeFailure(group: group.name, message: "threw \(error)", file: "-", line: 0))
            print("FAIL: [\(group.name)] threw \(error)")
        }
        let seconds = (clock.now - started).components
        let time = String(format: "%.1fs", Double(seconds.seconds) + Double(seconds.attoseconds) / 1e18)
        let failed = smokeFailures.count - before.1
        rows.append("\(failed == 0 ? "PASS" : "FAIL") \(group.name): \(checks - before.0) checks\(failed == 0 ? "" : ", \(failed) failed") in \(time)")
    }
    currentSmokeGroup = "-"
    print("== groups")
    rows.forEach { print($0) }
    let scope = picked.isEmpty ? "" : " (groups: \(selected.map(\.name).joined(separator: ",")))"
    guard smokeFailures.isEmpty else {
        print("== failures")
        for failure in smokeFailures { print("[\(failure.group)] \(failure.message) (\(failure.file):\(failure.line))") }
        print("FAILED: \(smokeFailures.count) failures, \(checks) passed Myteam smoke checks\(scope)")
        exit(1)
    }
    print("PASS: \(checks) Myteam smoke checks\(scope)")
    exit(0)
}

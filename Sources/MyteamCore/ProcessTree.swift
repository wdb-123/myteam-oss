import Darwin
import Foundation

/// A stopped member must not leave the builds, tests or servers its tool started running in the background.
/// `Process.terminate` only signals the tool itself, so collect its descendants first: once the tool exits,
/// they belong to launchd and can no longer be found from it.
public enum ProcessTree {
    /// Every process below `root`, deepest first, so children stop before the parents that would restart them.
    public static func descendants(of root: pid_t) -> [pid_t] {
        var found: [pid_t] = [], queue = [root]
        while let parent = queue.popLast(), found.count < 4_096 {
            let children = self.children(of: parent).filter { $0 != root && !found.contains($0) }
            found += children
            queue += children
        }
        return found.reversed()
    }

    private static func children(of parent: pid_t) -> [pid_t] {
        var capacity = 64
        while capacity <= 16_384 {
            var buffer = [pid_t](repeating: 0, count: capacity)
            let result = buffer.withUnsafeMutableBytes { proc_listchildpids(parent, $0.baseAddress, Int32($0.count)) }
            guard result > 0 else { return [] }
            // Depending on the macOS release the result counts processes or bytes. Zeros mark the unused end.
            let pids = buffer.filter { $0 > 0 }
            if pids.count < capacity { return pids }
            capacity *= 4
        }
        return []
    }

    /// Ask the tool and everything it started to stop, then force whatever is left.
    /// Sleeps in short steps: this runs after cancellation, when `Task.sleep` would return at once,
    /// and `waitUntilExit` can hang when two members stop at once.
    public static func stop(_ process: Process) {
        guard process.isRunning else { return }
        let root = process.processIdentifier
        let family = descendants(of: root)
        for pid in family { kill(pid, SIGTERM) }
        process.terminate()
        for _ in 0..<20 where process.isRunning || family.contains(where: alive) { usleep(50_000) }
        for pid in family where alive(pid) { kill(pid, SIGKILL) }
        if process.isRunning { kill(root, SIGKILL) }
        for _ in 0..<40 where process.isRunning { usleep(50_000) }
    }

    private static func alive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 }
}

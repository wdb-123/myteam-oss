import Foundation

/// Uncommitted files of a Git project at one moment. Compare two to see what moved in between.
public struct FileSnapshot: Sendable {
    private let entries: [String: String]

    /// nil outside a Git repository, or when Git is missing or too slow.
    public static func capture(_ directory: String) async -> FileSnapshot? {
        await Task.detached(priority: .utility) { read(directory) }.value
    }

    public func changes(to later: FileSnapshot) -> [String] {
        Set(entries.keys).union(later.entries.keys).filter { entries[$0] != later.entries[$0] }.sorted()
    }

    private static func read(_ directory: String) -> FileSnapshot? {
        guard let prefixData = git(["rev-parse", "--show-prefix"], in: directory),
              let data = git(["status", "--porcelain=v1", "-z", "--no-renames", "--untracked-files=all", "--", "."], in: directory)
        else { return nil }
        let prefix = String(decoding: prefixData, as: UTF8.self).trimmingCharacters(in: .newlines)
        var entries: [String: String] = [:]
        for row in data.split(separator: 0) where row.count > 3 {
            let line = String(decoding: row, as: UTF8.self)
            var path = String(line.dropFirst(3))
            if path.hasPrefix(prefix) { path.removeFirst(prefix.count) }
            var info = stat()
            let found = lstat(directory + "/" + path, &info) == 0
            entries[path] = line.prefix(2) + (found ? "\(info.st_size).\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)" : "-")
        }
        return FileSnapshot(entries: entries)
    }

    private static func git(_ arguments: [String], in directory: String) -> Data? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard let tool = ["/opt/homebrew/bin/git", "/usr/local/bin/git", "/usr/bin/git", "\(home)/.local/bin/git"]
            .first(where: FileManager.default.isExecutableFile(atPath:)) else { return nil }
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: tool)
        // A project's own config must not launch a monitor program or take the index lock.
        process.arguments = ["-c", "core.fsmonitor=false", "-C", directory] + arguments
        var env = ProcessInfo.processInfo.environment
        env["GIT_OPTIONAL_LOCKS"] = "0"
        process.environment = env
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let timer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: timer)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        // waitUntilExit can hang when several programs end at once.
        while process.isRunning { usleep(5_000) }
        timer.cancel()
        return process.terminationStatus == 0 ? data : nil
    }
}

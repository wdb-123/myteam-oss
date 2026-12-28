import Darwin
import Foundation

/// Cursor exposes /usage in the interactive command menu, not in status --format json.
/// Never read login secrets, run in a project or submit a free-form prompt.
package enum CursorQuota {
    private static let unavailable = ClientError("Cursor 未返回套餐额度，请到官网查看")

    static func plain(_ terminal: String) -> String {
        terminal.replacingOccurrences(of: #"\x1B\][^\x07]*?(?:\x07|\x1B\\)"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\x1B\[[0-?]*[ -/]*[@-~]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "\r", with: "")
    }

    package static func hasUsageCommand(_ output: String) -> Bool {
        plain(output).range(of: #"(?m)^\h*[›❯▸▶→●◆]\h*/usage\h+Show plan and on-demand usage\h*$"#, options: .regularExpression) != nil
    }

    package static func readyForMenu(_ output: String) -> Bool {
        let text = plain(output)
        return text.contains("shortcuts") ||
            (text.contains("Cursor Agent") && text.contains("Ask (shift+tab to cycle)"))
    }

    package static func parse(_ terminal: String, now: Date = Date()) throws -> PlanQuota {
        let text = plain(terminal)
        guard text.contains("On-Demand") else { throw ClientError("Cursor 用量面板未返回，请重新检查") }
        var meters: [PlanQuota.Meter] = []
        for (field, title) in [("Included", "套餐总量"), ("Auto", "Auto"), ("API", "API")] {
            let pattern = "(?m)^[\\h│┃]*" + field + #"\h+[^\n%]*?([0-9]+(?:\.[0-9]+)?)%\h+used\b"#
            let regex = try NSRegularExpression(pattern: pattern)
            guard let match = regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).last,
                  let range = Range(match.range(at: 1), in: text),
                  let percent = Double(text[range]), (0...100).contains(percent) else { continue }
            meters.append(.init(name: title, used: percent))
        }
        guard meters.first?.name == "套餐总量" else {
            throw ClientError("暂时无法识别 Cursor 套餐数据")
        }
        // The CLI supplies a UTC month and day only. Do not invent an exact time.
        var detail: String?
        if let range = text.range(of: #"Resets (Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec) [0-9]{1,2}\b"#,
                                  options: [.regularExpression, .backwards]) {
            let parts = text[range].split(separator: " ")
            let months = ["Jan","Feb","Mar","Apr","May","Jun","Jul","Aug","Sep","Oct","Nov","Dec"]
            if let month = months.firstIndex(of: String(parts[1])), let day = Int(parts[2]), (1...31).contains(day) {
                detail = "\(month + 1)月\(day)日重置 (UTC)"
            }
        }
        return PlanQuota(meters: meters, observed: now, detail: detail)
    }

    package static func fetch() async throws -> PlanQuota {
        guard let executable = Engine.cursor.installed else { throw unavailable }
        let task = Task.detached(priority: .utility) { try readMenu(executable) }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    private static func readMenu(_ executable: URL) throws -> PlanQuota {
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent("Myteam-usage-\(UUID())")
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: scratch) }
        var master: Int32 = -1, slave: Int32 = -1
        var size = winsize(ws_row: 42, ws_col: 112, ws_xpixel: 0, ws_ypixel: 0)
        guard openpty(&master, &slave, nil, nil, &size) == 0 else { throw unavailable }
        let process = Process()
        let terminal = FileHandle(fileDescriptor: slave, closeOnDealloc: true)
        defer {
            // On macOS the slave can block at exit if the master is still open.
            close(master)
            try? terminal.close()
            if process.isRunning { ProcessTree.stop(process) }
        }
        guard fcntl(master, F_SETFL, O_NONBLOCK) == 0,
              fcntl(master, F_SETFD, FD_CLOEXEC) == 0 else { throw unavailable }
        process.executableURL = executable
        process.arguments = ["--trust", "--mode", "ask"]
        process.currentDirectoryURL = scratch
        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"
        env["LANG"] = "en_US.UTF-8"
        env["PATH"] = (env["PATH"] ?? "/usr/bin:/bin") + ":/opt/homebrew/bin:/usr/local/bin"
        process.environment = env
        process.standardInput = terminal
        process.standardOutput = terminal
        process.standardError = terminal
        try process.run()
        try terminal.close()
        var fd = pollfd(fd: master, events: Int16(POLLIN), revents: 0)
        var buffer = [UInt8](repeating: 0, count: 16384)
        func receive(_ seconds: Int, until done: (String) -> Bool) throws -> String {
            var data = Data()
            let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
            while ContinuousClock.now < deadline && process.isRunning {
                try Task.checkCancellation()
                let ready = poll(&fd, 1, 120)
                if ready == 0 || (ready < 0 && errno == EINTR) { continue }
                guard ready > 0 else { break }
                let count = buffer.withUnsafeMutableBytes { Darwin.read(master, $0.baseAddress, $0.count) }
                if count < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                guard count > 0, data.count + count <= 262144 else { throw unavailable }
                data.append(contentsOf: buffer.prefix(count))
                if done(String(decoding: data, as: UTF8.self)) { break }
            }
            try Task.checkCancellation()
            return String(decoding: data, as: UTF8.self)
        }
        // The new Ask footer is painted before slash commands are registered.
        // Keep draining the PTY during startup. Only the old shortcuts prompt
        // is a safe early exit; an echoed command is never enough to submit.
        var start = try receive(6) { plain($0).contains("shortcuts") }
        if !readyForMenu(start) {
            let prefix = start
            start += try receive(6) { readyForMenu(prefix + $0) }
        }
        guard process.isRunning, readyForMenu(start) else { throw ClientError("Cursor 用量菜单启动超时") }
        guard Darwin.write(master, "/usage", 6) == 6 else { throw ClientError("无法打开 Cursor 用量菜单") }
        let menu = try receive(12, until: hasUsageCommand)
        try Task.checkCancellation()
        guard process.isRunning, hasUsageCommand(menu), Darwin.write(master, "\r", 1) == 1 else {
            throw ClientError("当前 Cursor CLI 没有可确认的 /usage 菜单")
        }
        let result = try receive(30) { $0.contains("On-Demand") || $0.contains("not available for this plan") }
        return try parse(result)
    }
}

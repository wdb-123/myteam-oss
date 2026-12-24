import Foundation
import Darwin

public struct UsageWindow: Decodable, Sendable {
    public let usedPercent: Double
    public let windowDurationMins: Int?
    public let resetsAt: TimeInterval?

    public var label: String {
        guard let minutes = windowDurationMins, minutes > 0 else { return "周期" }
        if minutes == 10080 { return "周" }
        if minutes % 1440 == 0 { return "\(minutes / 1440)天" }
        if minutes % 60 == 0 { return "\(minutes / 60)h" }
        return "\(minutes)分"
    }
    public var remaining: String {
        let value = max(0,100 - usedPercent)
        if value > 0 && value < 0.1 { return "<0.1%" }
        return value.formatted(.number.precision(.fractionLength(0...1))) + "%"
    }
}

public struct CodexUsage: Sendable {
    public let windows: [UsageWindow]
    public let credits: String?
    public let checked: Date

    package func outdated(at now: Date) -> Bool {
        !(0..<900).contains(now.timeIntervalSince(checked))
    }

    package func activeWindows(at now: Date) -> Self? {
        let active = windows.filter { ($0.resetsAt ?? .infinity) > now.timeIntervalSince1970 }
        guard !active.isEmpty || credits == "不限" || (Double(credits ?? "") ?? 0) > 0 else { return nil }
        return Self(windows: active, credits: credits, checked: checked)
    }

    private struct Bucket: Decodable {
        let primary: UsageWindow?
        let secondary: UsageWindow?
        struct Credits: Decodable {
            let balance: String?
            let unlimited: Bool?
        }
        let credits: Credits?
    }
    private struct Reply: Decodable {
        let rateLimits: Bucket?
        let rateLimitsByLimitId: [String:Bucket]?
    }

    public static func parse(_ data: Data, now: Date = Date()) throws -> Self {
        let reply = try JSONDecoder().decode(Reply.self,from:data)
        guard let bucket = reply.rateLimitsByLimitId?["codex"] ?? reply.rateLimits else {
            throw ClientError("未返回 Codex 配额")
        }
        let windows = [bucket.primary,bucket.secondary].compactMap { $0 }.filter {
            $0.usedPercent >= 0 && ($0.resetsAt ?? .infinity) > now.timeIntervalSince1970
        }
        var balance: String?
        if bucket.credits?.unlimited == true { balance = "不限" }
        else if let value = bucket.credits?.balance, value.range(of:#"^-?\d+(\.\d+)?$"#,options:.regularExpression) != nil {
            balance = value
        }
        guard !windows.isEmpty || balance == "不限" || (Double(balance ?? "") ?? 0) > 0 else {
            throw ClientError("Codex 未返回有效的额度周期")
        }
        return Self(windows:windows,credits:balance,checked:now)
    }

    public static func fetch() async throws -> Self {
        guard let tool = Engine.codex.installed else { throw ClientError("未安装 Codex") }
        return try await retryTransient {
            try await Task.detached(priority:.utility) { try read(tool) }.value
        }
    }

    package enum ReadFailure: LocalizedError {
        case timeout, disconnected, temporary, limited, unauthorized, unavailable

        var transient: Bool {
            switch self {
            case .timeout, .disconnected, .temporary: true
            default: false
            }
        }
        package var errorDescription: String? {
            switch self {
            case .timeout: "Codex 额度查询超时"
            case .disconnected: "Codex 额度连接已断开"
            case .temporary: "Codex 额度服务暂时不可达"
            case .limited: "额度查询过于频繁，请稍后再试"
            case .unauthorized: "额度查询未获授权，请检查 Codex 登录"
            case .unavailable: "Codex 暂未返回额度，请稍后重新检查"
            }
        }

        // Never show raw server messages, which may contain account data.
        package static func server(_ message: String) -> Self {
            let text = message.lowercased()
            if text.contains("429") || text.contains("too many requests") { return .limited }
            if ["401", "403", "unauthorized", "forbidden", "not logged in"].contains(where: text.contains) { return .unauthorized }
            if ["timed out", "timeout"].contains(where: text.contains) { return .timeout }
            if ["502", "503", "504", "connection", "error sending request"].contains(where: text.contains) { return .temporary }
            return .unavailable
        }
    }

    package static func retryTransient(isolation: isolated (any Actor)? = #isolation, _ read: () async throws -> Self) async throws -> Self {
        try Task.checkCancellation()
        do { return try await read() }
        catch let failure as ReadFailure where failure.transient {
            try await Task.sleep(for: .seconds(1))
            return try await read()
        }
    }

    // One bounded, private stdio session. No thread/turn, credential files or HTTP proxy.
    private static func read(_ tool: URL) throws -> Self {
        let child = Process(), input = Pipe(), output = Pipe()
        child.executableURL = tool
        child.arguments = ["app-server","--listen","stdio://"]
        child.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        child.standardInput = input
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        try child.run()
        let writer = input.fileHandleForWriting
        _ = fcntl(writer.fileDescriptor,F_SETNOSIGPIPE,1)
        defer {
            try? writer.close()
            if child.isRunning { child.terminate() }
        }
        func send(_ line:String) throws {
            try writer.write(contentsOf:Data((line + "\n").utf8))
        }
        try send(#"{"method":"initialize","id":1,"params":{"clientInfo":{"name":"myteam","title":"Myteam","version":"0.4.12"}}}"#)
        let deadline = ProcessInfo.processInfo.systemUptime + 20
        let reader = output.fileHandleForReading
        var fd = pollfd(fd:reader.fileDescriptor,events:Int16(POLLIN),revents:0)
        var buffer = Data()
        var chunk = [UInt8](repeating:0,count:8192)
        while ProcessInfo.processInfo.systemUptime < deadline && buffer.count < 1_048_576 {
            let ready = poll(&fd,1,250)
            if ready == 0 || (ready < 0 && errno == EINTR) { continue }
            guard ready > 0 else { break }
            let count = chunk.withUnsafeMutableBytes { Darwin.read(fd.fd,$0.baseAddress,$0.count) }
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { break }
            buffer.append(contentsOf:chunk.prefix(count))
            while let end = buffer.firstIndex(of:10) {
                let line = buffer[..<end]
                buffer.removeSubrange(...end)
                guard let object = try? JSONSerialization.jsonObject(with:line) as? [String:Any],
                      let id = object["id"] as? Int, object["method"] == nil else { continue }
                guard let result = object["result"] as? [String:Any] else {
                    let error = object["error"] as? [String:Any]
                    throw ReadFailure.server(error?["message"] as? String ?? "")
                }
                if id == 1 {
                    try send(#"{"method":"initialized","params":{}}"#)
                    try send(#"{"method":"account/rateLimits/read","id":2}"#)
                } else if id == 2 {
                    return try parse(JSONSerialization.data(withJSONObject:result))
                }
            }
        }
        throw ProcessInfo.processInfo.systemUptime >= deadline ? ReadFailure.timeout : ReadFailure.disconnected
    }
}

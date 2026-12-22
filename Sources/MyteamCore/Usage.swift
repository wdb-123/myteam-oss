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
        guard !windows.isEmpty || balance != nil else { throw ClientError("当前账号未提供可用额度") }
        return Self(windows:windows,credits:balance,checked:now)
    }

    public static func fetch() async throws -> Self {
        guard let tool = Engine.codex.installed else { throw ClientError("未安装 Codex") }
        return try await Task.detached(priority:.utility) { try read(tool) }.value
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
        let deadline = ProcessInfo.processInfo.systemUptime + 12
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
                guard let result = object["result"] as? [String:Any] else { throw ClientError("服务未返回配额") }
                if id == 1 {
                    try send(#"{"method":"initialized","params":{}}"#)
                    try send(#"{"method":"account/rateLimits/read","id":2}"#)
                } else if id == 2 {
                    return try parse(JSONSerialization.data(withJSONObject:result))
                }
            }
        }
        throw ClientError("额度查询超时或已断开")
    }
}

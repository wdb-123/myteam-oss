import Foundation
import Darwin

public struct HistoryThread: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let directory: String
    public let title: String
    public let name: String?
    public let updated: Date

    public init?(record: [String: Any]) {
        guard let raw = record["id"] as? String, let id = UUID(uuidString: raw),
              let path = record["cwd"] as? String, path.hasPrefix("/"),
              let source = record["source"] as? String, ["cli","vscode","exec"].contains(source),
              record["ephemeral"] as? Bool != true, record["attachedToThreadId"] as? String == nil else { return nil }
        self.id = id
        directory = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.path
        let label = (record["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // Never substitute raw message previews for a title in a dispatch prompt.
        name = label.isEmpty ? nil : String(label.prefix(100)).components(separatedBy: .newlines).joined(separator: " ")
        let preview = (record["preview"] as? String)?.split(separator: "\n").first.map(String.init) ?? ""
        title = String((label.isEmpty ? (preview.isEmpty ? "未命名会话" : preview) : label).prefix(100))
        updated = Date(timeIntervalSince1970: record["updatedAt"] as? Double ?? 0)
    }
}

public struct HistoryMessage: Identifiable, Sendable, Encodable {
    public let id: String
    public let user: Bool
    public let text: String
}

public struct HistoryPage: Sendable {
    public let messages: [HistoryMessage]
    public let next: String?
    public init(result: [String: Any], finalOnly: Bool = false) throws {
        guard let turns = result["data"] as? [[String: Any]] else { throw ClientError("无法解析会话记录") }
        var rows: [HistoryMessage] = []
        for turn in turns.reversed() {
            for item in turn["items"] as? [[String: Any]] ?? [] {
                guard let id = item["id"] as? String, let type = item["type"] as? String else { continue }
                let text: String
                switch type {
                case "userMessage":
                    text = (item["content"] as? [[String: Any]] ?? []).compactMap { part -> String? in
                        switch part["type"] as? String {
                        case "text": return part["text"] as? String
                        case "image", "localImage": return "〔图片〕"
                        default: return nil
                        }
                    }.joined(separator: "\n")
                case "agentMessage":
                    if finalOnly, let phase = item["phase"] as? String, phase != "final_answer" { continue }
                    text = MemoryNotes.split(item["text"] as? String ?? "").text
                default: continue
                }
                if !text.isEmpty { rows.append(.init(id: id, user: type == "userMessage", text: text)) }
            }
        }
        messages = rows
        next = result["nextCursor"] as? String
    }
}

/// Short-lived read-only JSON-RPC client. Never starts/resumes a thread or accepts tool requests.
public enum CodexHistory {
    public static func reference(_ id: UUID) async throws -> HistoryThread {
        let session = try HistoryRPC()
        defer { session.close() }
        try session.initialize()
        let result = try session.request("thread/read", ["threadId": id.uuidString.lowercased(), "includeTurns": false])
        guard let row = result["thread"] as? [String:Any], let thread = HistoryThread(record: row), thread.id == id else {
            throw ClientError("未找到绑定的原对话，未派单。请检查 Codex 会话。")
        }
        return thread
    }

    public static func list() async throws -> [HistoryThread] {
        let session = try HistoryRPC()
        defer { session.close() }
        try session.initialize()
        var params: [String: Any] = ["archived":false, "sourceKinds":["vscode","cli","exec"], "limit":100]
        var seen = Set<UUID>(), pages = Set<String>(), threads: [HistoryThread] = []
        while true {
            try Task.checkCancellation()
            let result = try session.request("thread/list", params)
            guard let records = result["data"] as? [[String: Any]] else { throw ClientError("无法读取 Codex 工作区") }
            for record in records {
                if let thread = HistoryThread(record: record), seen.insert(thread.id).inserted { threads.append(thread) }
            }
            guard let cursor = result["nextCursor"] as? String, pages.insert(cursor).inserted else { break }
            params["cursor"] = cursor
        }
        return threads.sorted { $0.updated > $1.updated }
    }

    public static func read(_ id: UUID, cursor: String? = nil) async throws -> HistoryPage {
        let session = try HistoryRPC()
        defer { session.close() }
        try session.initialize()
        var params: [String: Any] = ["threadId": id.uuidString.lowercased(), "limit": 10, "sortDirection":"desc", "itemsView":"full"]
        if let cursor { params["cursor"] = cursor }
        return try HistoryPage(result: session.request("thread/turns/list", params))
    }
}

package final class HistoryRPC {
    let process = Process()
    let input = Pipe(), output = Pipe()
    var buffer = Data()
    var serial = 0

    package init(executable: URL? = Engine.codex.installed, options: [String] = []) throws {
        guard let cli = executable else { throw ClientError("未找到本机 Codex CLI") }
        process.executableURL = cli
        process.arguments = ["app-server", "--listen", "stdio://"] + options
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()
    }

    package func close() {
        try? input.fileHandleForWriting.close()
        try? output.fileHandleForReading.close()
        if process.isRunning { process.terminate() }
    }

    package func initialize() throws {
        _ = try request("initialize", ["clientInfo":["name":"myteam","version":"0.3.0"], "capabilities":["experimentalApi":true]])
        try send(["method":"initialized"])
    }

    func send(_ object: [String: Any]) throws {
        var line = try JSONSerialization.data(withJSONObject: object)
        line.append(10)
        try input.fileHandleForWriting.write(contentsOf: line)
    }

    package func request(_ method: String, _ params: [String: Any]) throws -> [String: Any] {
        serial += 1
        try send(["id":serial,"method":method,"params":params])
        let deadline = ContinuousClock.now.advanced(by: .seconds(20))
        var fd = pollfd(fd: output.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
        var offset = 0
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            if let end = buffer.dropFirst(offset).firstIndex(of: 10) {
                let line = Data(buffer[..<end])
                buffer.removeFirst(end - buffer.startIndex + 1)
                offset = 0
                guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                      object["method"] == nil, object["id"] as? Int == serial else { continue }
                guard let result = object["result"] as? [String: Any] else { throw ClientError("Codex 暂时无法读取这批记录（\(method)）") }
                return result
            }
            offset = buffer.count
            if poll(&fd, 1, 150) <= 0 { continue }
            let bytes = output.fileHandleForReading.availableData
            guard !bytes.isEmpty else { throw ClientError("Codex 历史服务已断开") }
            buffer.append(bytes)
            if buffer.count > 64 * 1024 * 1024 { throw ClientError("单页会话过大，暂时无法预览") }
        }
        throw ClientError("读取 Codex 历史超时，请重试")
    }
}

import Foundation
import Darwin

/// A nil id means the selected CLI's default. A nil choice on an assignment follows the employee.
public struct ModelChoice: Sendable, Codable, Hashable {
    public let engine: Engine
    public let id: String?
    public init(engine: Engine, id: String? = nil) {
        self.engine = engine
        self.id = id
    }
    public var label: String { engine.displayName + " · " + (id ?? "默认") }
}

public struct AgentModel: Identifiable, Equatable, Sendable {
    public let engine: Engine
    public let id: String
    public let name: String
    public let isCurrent: Bool
    public let isDefault: Bool
    public let acceptsImages: Bool?

    init?(_ engine: Engine, _ id: String?, _ label: String?, current: Bool = false, preferred: Bool = false, images: Bool? = nil) {
        guard let id, !id.isEmpty, id.utf8.count <= 256, !id.hasPrefix("-"),
              !id.contains(where: { $0.isWhitespace || $0.isNewline }),
              id.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        self.engine = engine
        isCurrent = current
        self.id = id
        name = label.flatMap { $0.isEmpty ? nil : $0 } ?? id
        isDefault = preferred
        acceptsImages = images
    }
}

public enum ModelCatalog {
    /// Only concrete lightweight IDs. A display name or "default" alias can change underneath a job.
    package static func lightTranslationModel(_ ids: [String], for engine: Engine) -> String? {
        let patterns: [String]
        let mini = #"^gpt-[0-9.]+(-codex)?-(mini|nano)(-[0-9-]+)?$"#
        let haiku = #"^(claude-)?haiku(-[0-9.]+)*$"#
        switch engine {
        case .codex: patterns = [mini]
        case .claude: patterns = [haiku]
        case .cursor: patterns = [#"^gemini-[0-9.]+-flash(-lite)?$"#, haiku, mini]
        }
        for pattern in patterns {
            if let id = ids.first(where: { $0.range(of: pattern, options: .regularExpression) != nil }) { return id }
        }
        return nil
    }

    /// Ask only for model metadata. No user message, project path, thread or generation.
    public static func load(_ engine: Engine, executable: URL) async throws -> [AgentModel] {
        // Never share a directory just to enumerate models.
        let cageFolder: URL?
        if engine == .claude && !AgentClient.offlineFixture {
            guard let runtime = CageRuntime.locate(), executable == runtime.cli else { throw ClientError("请在「设备管理」中配置 Cage。") }
            guard let folder = try await runtime.catalogDirectory() else {
                throw ClientError("请先在 Cage 共享一个 Git 项目，再刷新模型。")
            }
            cageFolder = folder
        } else {
            cageFolder = nil
        }
        let job = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            let models: [AgentModel]
            switch engine {
            case .codex:
                let rpc = try HistoryRPC(executable: executable)
                defer { rpc.close() }
                try rpc.initialize()
                var rows: [AgentModel] = [], cursors = Set<String>()
                var params: [String: Any] = ["limit": 100, "includeHidden": false]
                repeat {
                    let result = try rpc.request("model/list", params)
                    for item in result["data"] as? [[String: Any]] ?? [] where item["hidden"] as? Bool != true {
                        if let row = AgentModel(.codex, item["model"] as? String ?? item["id"] as? String,
                                                item["displayName"] as? String, preferred: item["isDefault"] as? Bool == true,
                                                images: (item["inputModalities"] as? [String])?.contains("image")) {
                            rows.append(row)
                        }
                    }
                    guard let cursor = result["nextCursor"] as? String, !cursor.isEmpty else { break }
                    guard cursors.insert(cursor).inserted, cursors.count <= 100 else { throw ClientError("模型列表分页异常") }
                    params["cursor"] = cursor
                } while true
                models = rows
            case .cursor:
                let data = try output(executable, arguments: ["--list-models"])
                models = String(decoding: data, as: UTF8.self)
                    .replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression)
                    .split(whereSeparator: \.isNewline).compactMap { raw in
                        let line = raw.trimmingCharacters(in: .whitespaces)
                        guard let split = line.range(of: " - ") else { return nil }
                        let title = String(line[split.upperBound...])
                        let suffix = title.range(of: #" \((current|default)(, (current|default))?\)$"#, options: .regularExpression)
                        let flags = suffix.map { String(title[$0]) } ?? ""
                        let clean = suffix.map { String(title[..<$0.lowerBound]) } ?? title
                        return AgentModel(.cursor, String(line[..<split.lowerBound]), clean,
                                          current: flags.contains("current"), preferred: flags.contains("default"))
                    }
            case .claude:
                let data = try output(executable, arguments: [
                    "--print", "--input-format", "stream-json", "--output-format", "stream-json",
                    "--verbose", "--no-session-persistence", "--strict-mcp-config", "--tools", "",
                    "--setting-sources", "", "--settings", #"{"disableAllHooks":true}"#
                ], cageFolder: cageFolder, input: #"{"type":"control_request","request_id":"models","request":{"subtype":"initialize"}}"#)
                var rows: [AgentModel] = []
                for line in data.split(separator: 10) {
                    guard let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                          object["type"] as? String == "control_response",
                          let response = object["response"] as? [String: Any], response["request_id"] as? String == "models",
                          let body = response["response"] as? [String: Any], let entries = body["models"] as? [[String: Any]] else { continue }
                    rows = entries.compactMap { item in
                        let id = item["value"] as? String
                        // The CLI accepts the alias, while the resolved name tells the user what it runs.
                        return AgentModel(.claude, id, item["resolvedModel"] as? String ?? item["displayName"] as? String, preferred: id == "default")
                    }
                    break
                }
                models = rows
            }
            guard !models.isEmpty else { throw ClientError("未返回模型，请检查登录或更新工具") }
            var seen = Set<String>()
            return models.filter { seen.insert($0.id).inserted }
        }
        return try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
    }

    /// Drain stdout while the CLI runs. A full pipe must not block exit. Discard diagnostics
    /// and unrelated initialization metadata, which can contain account information.
    private static func output(_ file: URL, arguments: [String], cageFolder: URL? = nil, input: String? = nil) throws -> Data {
        let child = Process(), stdin = Pipe(), stdout = Pipe()
        child.executableURL = file
        child.arguments = (cageFolder == nil ? [] : ["claude"]) + arguments
        child.currentDirectoryURL = cageFolder ?? FileManager.default.temporaryDirectory
        var environment = ProcessInfo.processInfo.environment
        environment["NO_COLOR"] = "1"
        environment["PATH"] = (environment["PATH"] ?? "/usr/bin:/bin") + ":/opt/homebrew/bin:/usr/local/bin"
        environment.removeValue(forKey: "CODEX_THREAD_ID")
        child.environment = cageFolder == nil ? environment : CageRuntime.environment
        child.standardError = FileHandle.nullDevice
        child.standardInput = stdin
        child.standardOutput = stdout
        try child.run()
        defer { if child.isRunning { child.terminate() } }
        let writer = stdin.fileHandleForWriting
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        if let input { try writer.write(contentsOf: Data((input + "\n").utf8)) }
        try writer.close()
        let reader = stdout.fileHandleForReading
        var fd = pollfd(fd: reader.fileDescriptor, events: Int16(POLLIN), revents: 0)
        var data = Data()
        let deadline = ContinuousClock.now.advanced(by: .seconds(18))
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            let ready = poll(&fd, 1, 150)
            if ready == 0 || (ready < 0 && errno == EINTR) { continue }
            guard ready > 0 else { break }
            let chunk = reader.availableData
            if chunk.isEmpty {
                while child.isRunning && ContinuousClock.now < deadline {
                    try Task.checkCancellation()
                    Thread.sleep(forTimeInterval: 0.02)
                }
                guard !child.isRunning, child.terminationStatus == 0 else { throw ClientError("读取失败，请检查登录或网络") }
                return data
            }
            data.append(chunk)
            guard data.count <= 4_194_304 else { throw ClientError("模型目录过大") }
        }
        throw ClientError("读取模型超时，请重试")
    }
}

import Foundation
import MyteamCore

/// One of a package's MCP servers: newline-delimited JSON-RPC over stdin and stdout, inside the sandbox.
package final class PluginProcess: @unchecked Sendable {
    package struct Tool: Sendable, Equatable {
        package let name: String
        /// Offered to pages. A tool may be for the model only.
        package let forView: Bool
        package let json: Data
        /// Set when the tool has a page of its own that can be opened without any input.
        package let view: PluginView?
    }

    private let server: String
    private let queue = DispatchQueue(label: "myteam.plugin.process")
    private let writing = DispatchQueue(label: "myteam.plugin.input")
    private let process = Process()
    private let input = Pipe(), output = Pipe(), errors = Pipe()
    // Only touched on `queue`.
    private var buffer = Data(), log = Data()
    private var nextID = 0
    private var waiting: [Int: CheckedContinuation<Data, any Error>] = [:]
    private var closed = false
    private static let maxLine = 8_000_000

    package init(package: PluginPackage, server: PluginPackage.Server, data: URL, settings: [String: String] = [:]) throws {
        var chosen: [URL] = []
        for setting in package.settings {
            let value = settings[setting.id] ?? setting.fallback ?? ""
            if let problem = setting.problem(value) { throw ClientError("\(problem)在插件市场点这个插件的「设置…」。") }
            guard !value.isEmpty, setting.kind == .directory || setting.kind == .file else { continue }
            guard PluginSandbox.allows(value) else { throw ClientError("「\(setting.title)」不能选这个位置，请选更具体的文件夹。") }
            chosen.append(URL(fileURLWithPath: value))
        }
        func fill(_ text: String) throws -> String { try package.fill(text, data: data, settings: settings) }
        // The portable format takes the command as written.
        let command = package.format == .portable ? server.command : try fill(server.command)
        guard let tool = PluginSandbox.find(command, in: package.folder) else {
            throw ClientError("这台 Mac 上找不到 \(PluginPackage.line(command, max: 200))，请先安装它。")
        }
        var directory = package.folder
        if let asked = try server.directory.map(fill) {
            directory = (asked.hasPrefix("/") ? URL(fileURLWithPath: asked) : package.folder.appendingPathComponent(asked)).standardizedFileURL
            let roots = [package.folder, data].map { $0.standardizedFileURL.path }
            guard roots.contains(where: { directory.path == $0 || directory.path.hasPrefix($0 + "/") }) else { throw ClientError("插件的工作目录超出了它自己的文件夹。") }
        }
        self.server = server.name
        process.executableURL = URL(fileURLWithPath: PluginSandbox.program)
        process.arguments = try ["-p", PluginSandbox.profile(package: package.folder, data: data, tool: tool, permissions: package.permissions, chosen: chosen), tool.path]
            + server.arguments.map(fill)
        process.currentDirectoryURL = directory
        // Nothing of Myteam's own environment: it can hold keys.
        var environment = ["HOME": data.path, "TMPDIR": data.appendingPathComponent("tmp").path, "LANG": "zh_CN.UTF-8", "PYTHONDONTWRITEBYTECODE": "1",
                           "PATH": tool.deletingLastPathComponent().path + ":/usr/bin:/bin"]
        for (key, value) in server.environment { environment[key] = try fill(value) }
        for (key, value) in ["ROOT": package.folder.path, "DATA": data.path] {
            environment["PLUGIN_" + key] = value
            if package.format != .portable { environment["CLAUDE_PLUGIN_" + key] = value }
        }
        process.environment = environment
        (process.standardInput, process.standardOutput, process.standardError) = (input, output, errors)
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            self?.queue.async { data.isEmpty ? self?.finish() : self?.receive(data) }
        }
        errors.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            self?.queue.async { if let self { self.log = Data((self.log + data).suffix(2_000)) } }
        }
        try process.run()
    }

    deinit { if process.isRunning { process.terminate() } }

    package var running: Bool { process.isRunning && queue.sync { !closed } }

    /// Handshake and tool list.
    package func start() async throws -> [Tool] {
        _ = try await request("initialize", Self.json(["protocolVersion": "2025-06-18", "capabilities": ["extensions": ["io.modelcontextprotocol/ui": ["mimeTypes": [PluginView.type]]]], "clientInfo": ["name": "myteam", "version": "1"]]), timeout: 20)
        send(["jsonrpc": "2.0", "method": "notifications/initialized"])
        let reply = try await request("tools/list", Self.json([:]), timeout: 20)
        let list = (try? JSONSerialization.jsonObject(with: reply) as? [String: Any])?["tools"] as? [[String: Any]] ?? []
        return list.prefix(200).compactMap { item in
            guard let name = item["name"] as? String, !name.isEmpty else { return nil }
            let visible = ((item["_meta"] as? [String: Any])?["ui"] as? [String: Any])?["visibility"] as? [String]
            return Tool(name: name, forView: visible?.contains("app") ?? true, json: Self.json(item), view: PluginView(tool: item, server: server))
        }
    }

    /// `params` and the answer are JSON objects.
    package func request(_ method: String, _ params: Data, timeout: TimeInterval = 120) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                guard !closed else { return continuation.resume(throwing: failure()) }
                nextID += 1
                let id = nextID
                waiting[id] = continuation
                send(["jsonrpc": "2.0", "id": id, "method": method, "params": (try? JSONSerialization.jsonObject(with: params)) ?? [String: Any]()])
                queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                    self?.waiting.removeValue(forKey: id)?.resume(throwing: ClientError("插件 \(Int(timeout)) 秒没有回应。"))
                }
            }
        }
    }

    /// Returns at once. The process and everything it started end in the background.
    package func stop() {
        queue.async { self.finish() }
        let process = process
        DispatchQueue.global(qos: .utility).async { ProcessTree.stop(process) }
    }

    /// When Myteam quits there is no time left for the background.
    package func end() { if process.isRunning { ProcessTree.stop(process) } }

    private func send(_ message: [String: Any]) {
        let line = Self.json(message) + Data([10])
        // A process that stops reading must not hold up the others.
        writing.async { [input] in try? input.fileHandleForWriting.write(contentsOf: line) }
    }

    private func receive(_ data: Data) {
        buffer.append(data)
        while let end = buffer.firstIndex(of: 10) {
            let line = Data(buffer[buffer.startIndex..<end])
            buffer = Data(buffer[buffer.index(after: end)...])
            guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any], message["method"] == nil,
                  let id = message["id"] as? Int, let continuation = waiting.removeValue(forKey: id) else { continue }
            if let error = message["error"] as? [String: Any] {
                continuation.resume(throwing: ClientError(String((error["message"] as? String ?? "插件返回错误。").prefix(500))))
            } else { continuation.resume(returning: Self.json(message["result"] as? [String: Any] ?? [:])) }
        }
        if buffer.count > Self.maxLine { finish(); process.terminate() }
    }

    private func finish() {
        guard !closed else { return }
        closed = true
        let error = failure()
        for continuation in waiting.values { continuation.resume(throwing: error) }
        waiting = [:]
    }

    private func failure() -> ClientError {
        let last = String(decoding: log, as: UTF8.self).split(separator: "\n").last.map { "：" + $0.prefix(200) } ?? "。"
        return ClientError("插件进程已退出\(last)")
    }

    package static func json(_ value: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: value, options: [.withoutEscapingSlashes])) ?? Data("{}".utf8)
    }
}

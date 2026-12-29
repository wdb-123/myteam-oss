import Foundation

/// Codex through `codex app-server`, so the words the owner adds while a member works reach the running turn (`turn/steer`).
/// It talks JSON-RPC with the server and writes the same JSONL events and reply file as `codex exec`,
/// so progress, replies, stalls and failures are read exactly as before.
///
/// The server has no `--ignore-user-config`, so the owner's own Codex setup is switched off piece by piece
/// (plugins, computer use, hooks, notify, every MCP server in config.toml) and checked at startup:
/// if any MCP server other than Myteam's own and Codex's built-in apps starts before the turn, nothing has run yet
/// and the member uses `codex exec`.
package final class CodexServer: @unchecked Sendable {
    /// Before any turn started: run the same task with `codex exec` instead.
    struct Unavailable: Error {}

    private static let lock = NSLock()
    nonisolated(unsafe) private static var refused: Set<String> = []
    /// Set by the smoke tests, which use a stand-in server. Users can turn it off with `defaults write … codexLiveInput -bool NO`.
    @TaskLocal package static var allowed: Bool?
    static let key = "codexLiveInput"

    package static func usable(_ executable: URL, fixture: Bool) -> Bool {
        let on = allowed ?? (fixture ? false : (UserDefaults.standard.object(forKey: key) as? Bool ?? true))
        return on && lock.withLock { !refused.contains(executable.path) }
    }

    /// Until Myteam restarts, this Codex runs members with `codex exec`.
    static func refuse(_ executable: URL) { _ = lock.withLock { refused.insert(executable.path) } }

    /// MCP servers the owner configured for their own Codex. A member must not get them.
    static func userServers(home: URL = codexHome) -> [String] {
        guard let text = try? String(contentsOf: home.appendingPathComponent("config.toml"), encoding: .utf8) else { return [] }
        var names: [String] = []
        for line in text.split(separator: "\n") {
            let line = line.trimmingCharacters(in: .whitespaces)
            guard let match = line.wholeMatch(of: /\[mcp_servers\.(?:"([^"]+)"|([A-Za-z0-9_\-]+))\]/) else { continue }
            let name = String(match.1 ?? match.2 ?? "")
            if !name.isEmpty, !names.contains(name) { names.append(name) }
        }
        return names
    }

    static var codexHome: URL {
        ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
    }

    private enum Call { case initialize, models, thread, turn, steer([UUID]), interrupt }

    private let live: LiveInput
    private let stdin: FileHandle
    private let events: FileHandle
    private let replyFile: URL
    private let request: AgentRequest
    private let text: String
    private let stop: () -> Void
    private let settle: TimeInterval
    private let ownServers: Set<String>

    private let bufferLock = NSLock()
    private var buffer = Data()
    private var nextID = 0
    private var calls: [Int: Call] = [:]
    private var model: String?
    private var effort: String?
    private var threadID: String?
    private var turnID: String?
    private var settling: (since: Date, last: Date)?
    private var answer: String?
    private var usage: [String: Any]?
    private var failure: String?
    private var closed = false
    /// Nothing ran yet and the server cannot serve this member; the caller falls back to `codex exec`.
    private(set) var unavailable = false
    /// The turn began, so the task may have changed things and must not run again.
    var started: Bool { turnID != nil }

    /// `stdout` is the server's output pipe; `events` gets exec-style lines; `stop` ends the process.
    init(live: LiveInput, request: AgentRequest, text: String, stdin: FileHandle, stdout: FileHandle, events: FileHandle,
         settle: TimeInterval = 1.5, ownServers: Set<String> = ["codex_apps", "myteam"], stop: @escaping () -> Void) {
        (self.live, self.request, self.text, self.stdin, self.events, self.stop) = (live, request, text, stdin, events, stop)
        (self.replyFile, self.settle, self.ownServers) = (request.replyFile, settle, ownServers)
        _ = fcntl(stdin.fileDescriptor, F_SETNOSIGPIPE, 1)
        stdout.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            guard let self else { return }
            self.bufferLock.withLock { self.buffer.append(data) }
        }
        call("initialize", ["clientInfo": ["name": "myteam", "title": "Myteam", "version": "1"]], as: .initialize)
    }

    func pump(now: Date = Date()) {
        let lines: [Data] = bufferLock.withLock {
            guard let end = buffer.lastIndex(of: 10) else { return [] }
            let whole = buffer[...end].split(separator: 10).map { Data($0) }
            buffer = Data(buffer[buffer.index(after: end)...])
            return whole
        }
        for line in lines {
            guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            read(message, now: now)
        }
        guard !closed else { return }
        // MCP servers report while they start; the turn begins once they have gone quiet, so a foreign one is caught first.
        if let wait = settling, now.timeIntervalSince(wait.last) >= settle || now.timeIntervalSince(wait.since) >= 10 {
            settling = nil
            var params: [String: Any] = ["threadId": threadID ?? "", "input": [["type": "text", "text": text]]]
            if let effort { params["effort"] = effort }
            if request.model == nil { params["serviceTierForTurn"] = "default" }
            call("turn/start", params, as: .turn)
        }
        if let threadID, let turnID, !Self.refuseSteering, let message = live.take() {
            call("turn/steer", ["threadId": threadID, "expectedTurnId": turnID, "input": [["type": "text", "text": message.text]]],
                 as: .steer(message.ids))
        }
    }

    private func read(_ message: [String: Any], now: Date) {
        if let id = message["id"] as? Int, message["method"] == nil {
            guard let call = calls.removeValue(forKey: id) else { return }
            answered(call, result: message["result"] as? [String: Any], error: message["error"] as? [String: Any], now: now)
            return
        }
        guard let method = message["method"] as? String else { return }
        let params = message["params"] as? [String: Any] ?? [:]
        if let id = message["id"] {
            // Approvals and questions: the member runs with approvals off, so Myteam answers none of them.
            write(["id": id, "error": ["code": -32601, "message": "Myteam does not handle \(method)"]])
            return
        }
        switch method {
        case "mcpServer/startupStatus/updated":
            guard let name = params["name"] as? String else { return }
            if !ownServers.contains(name) {
                if turnID == nil { giveUp() }
                else { fail("Codex 加载了 Myteam 没有授权的工具「\(name)」，已停止这一轮。") }
                return
            }
            if let wait = settling { settling = (wait.since, now) }
        case "item/started", "item/completed":
            guard let item = params["item"] as? [String: Any], let shown = Self.execItem(item) else { return }
            if method == "item/completed", shown["type"] as? String == "agent_message", let said = shown["text"] as? String, !said.isEmpty { answer = said }
            emit(["type": method == "item/started" ? "item.started" : "item.completed", "item": shown])
        case "item/agentMessage/delta":
            // The reply as it is written, so a watching phone can show it before the turn ends.
            if let delta = params["delta"] as? String, !delta.isEmpty { emit(["type": "item.delta", "text": delta]) }
        case "thread/tokenUsage/updated":
            usage = (params["tokenUsage"] as? [String: Any])?["total"] as? [String: Any]
        case "error":
            if params["willRetry"] as? Bool != true { failure = ((params["error"] as? [String: Any])?["message"] as? String) ?? failure }
        case "turn/completed":
            let turn = params["turn"] as? [String: Any] ?? [:]
            if turn["status"] as? String == "completed" { complete() }
            else { fail(((turn["error"] as? [String: Any])?["message"] as? String) ?? failure ?? "Codex 这一轮没有完成。") }
        default: break
        }
    }

    private func answered(_ call: Call, result: [String: Any]?, error: [String: Any]?, now: Date) {
        switch call {
        case .initialize:
            guard result != nil else { return giveUp() }
            write(["method": "initialized"])
            if request.model == nil { self.call("model/list", [:], as: .models) } else { startThread() }
        case .models:
            // `codex exec --ignore-user-config` uses Codex's default model; the owner's own default is not a member's.
            let models = result?["data"] as? [[String: Any]] ?? []
            let chosen = models.first { $0["isDefault"] as? Bool == true }
            model = chosen?["model"] as? String ?? chosen?["id"] as? String
            effort = chosen?["defaultReasoningEffort"] as? String
            startThread()
        case .thread:
            guard let thread = result?["thread"] as? [String: Any], let id = thread["id"] as? String,
                  request.thread == nil || UUID(uuidString: id) == request.thread else { return giveUp() }
            threadID = id
            if let uuid = UUID(uuidString: id) { live.noteThread(uuid) }
            emit(["type": "thread.started", "thread_id": id])
            settling = (now, now)
        case .turn:
            guard let turn = result?["turn"] as? [String: Any], let id = turn["id"] as? String else { return giveUp() }
            turnID = id
            emit(["type": "turn.started"])
            live.open()
        case .steer(let ids):
            if result != nil { live.confirm(ids) }
            // An older server without turn/steer: the words wait for the next turn, as with codex exec.
            else if (error?["code"] as? Int) == -32601 { Self.refuseSteering = true }
        case .interrupt: break
        }
    }

    nonisolated(unsafe) static var refuseSteering = false

    private func startThread() {
        var params: [String: Any] = ["cwd": request.directory, "sandbox": request.access.rawValue, "approvalPolicy": "never"]
        if let model = request.model ?? model, !model.isEmpty { params["model"] = model }
        if let thread = request.thread {
            params["threadId"] = thread.uuidString.lowercased()
            call("thread/resume", params, as: .thread)
        } else { call("thread/start", params, as: .thread) }
    }

    private func complete() {
        if let answer { try? Data(answer.utf8).write(to: replyFile) }
        var line: [String: Any] = ["type": "turn.completed"]
        if let usage {
            line["usage"] = ["input_tokens": usage["inputTokens"] ?? 0, "cached_input_tokens": usage["cachedInputTokens"] ?? 0,
                             "output_tokens": usage["outputTokens"] ?? 0, "reasoning_output_tokens": usage["reasoningOutputTokens"] ?? 0]
        }
        emit(line)
        finish()
    }

    /// Ends with a nonzero exit, so the run fails with Codex's own words.
    private func fail(_ message: String) {
        guard !closed else { return }
        emit(["type": "turn.failed", "error": ["message": message]])
        if let threadID, let turnID { call("turn/interrupt", ["threadId": threadID, "turnId": turnID], as: .interrupt) }
        finish()
        stop()
    }

    private func giveUp() {
        guard !closed else { return }
        unavailable = true
        finish()
        stop()
    }

    /// Closing stdin ends the server normally. Words offered but not taken stay with the app.
    func finish() {
        guard !closed else { return }
        closed = true
        live.close()
        try? stdin.close()
    }

    private func call(_ method: String, _ params: [String: Any], as kind: Call) {
        guard !closed else { return }
        nextID += 1
        calls[nextID] = kind
        write(["id": nextID, "method": method, "params": params])
    }

    private func write(_ message: [String: Any]) {
        guard !closed, var data = try? JSONSerialization.data(withJSONObject: message) else { return }
        data.append(10)
        do { try stdin.write(contentsOf: data) } catch { finish() }
    }

    private func emit(_ line: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: line) else { return }
        data.append(10)
        try? events.write(contentsOf: data)
    }

    /// The server's item in the shape `codex exec --json` prints, for the steps the member card shows.
    static func execItem(_ item: [String: Any]) -> [String: Any]? {
        switch item["type"] as? String {
        case "commandExecution": ["type": "command_execution", "command": item["command"] as? String ?? ""]
        case "fileChange": ["type": "file_change", "changes": (item["changes"] as? [[String: Any]] ?? []).map { ["path": $0["path"] as? String ?? ""] }]
        case "webSearch": ["type": "web_search", "query": item["query"] as? String ?? ""]
        case "mcpToolCall": ["type": "mcp_tool_call", "server": item["server"] as? String ?? "", "tool": item["tool"] as? String ?? ""]
        case "agentMessage": ["type": "agent_message", "text": item["text"] as? String ?? "", "phase": item["phase"] as? String ?? NSNull()]
        default: nil
        }
    }
}

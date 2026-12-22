import Foundation
import CryptoKit

/// Everything one CLI call needs, already validated by AgentClient.
struct AgentRequest: Sendable {
    let directory: String
    let model: String?
    let thread: UUID?
    let forkFrom: UUID?
    let access: EmployeeAccess
    /// The user allowed work in this folder. Cursor refuses to start without it.
    let trusted: Bool
    let images: [String]
    /// Codex writes its final answer here. Other tools answer on stdout.
    let replyFile: URL
    var web = false
    var ephemeral = false
    var chatOnly = false
    /// Scoped local MCP server. No global config or other MCP permissions are changed.
    var referenceCommand: URL? = nil
    var referenceArguments: [String] = []
    var referenceConfig: URL? = nil
    /// The member may look up shared memory and suggest new memories through the same interface.
    var recall = false
}

public typealias LoginState = (label: String, noteKey: String?)

/// One thing a tool did while it works: a file it read, a command, a line it said. Shown live, never stored.
public struct AgentStep: Equatable, Sendable {
    public enum Kind: Sendable { case say, read, search, edit, run, tool }
    public let kind: Kind
    public let text: String
    public init(_ kind: Kind, _ text: String) { (self.kind, self.text) = (kind, text) }

    /// Cursor and Claude Code name their tools differently; the name tells what kind of step it is.
    static func tool(_ name: String, _ input: [String: Any]) -> AgentStep {
        let key = name.lowercased()
        let kind: Kind = key.contains("todo") ? .tool
            : key.contains("shell") || key.contains("bash") || key.contains("terminal") ? .run
            : key.contains("grep") || key.contains("glob") || key.contains("search") ? .search
            : key.contains("edit") || key.contains("write") || key.contains("delete") || key.contains("replace") ? .edit
            : key.contains("read") || key == "ls" ? .read : .tool
        let detail = ["command", "pattern", "globPattern", "glob_pattern", "query", "file_path", "path", "url", "toolName", "name"]
            .lazy.compactMap { input[$0] as? String }.first { !$0.isEmpty }
        return AgentStep(kind, kind == .tool ? [name, detail].compactMap { $0 }.joined(separator: " ") : detail ?? name)
    }

    /// One short line: paths relative to the project, anything that looks like a password or key hidden.
    func shown(in directory: String) -> AgentStep? {
        var line = text.replacingOccurrences(of: directory + "/", with: "")
        if kind == .say { line = line.replacingOccurrences(of: "**", with: "") }
        line = SessionCatalog.clean(line).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !line.isEmpty else { return nil }
        return AgentStep(kind, line.count > 240 ? line.prefix(240) + "…" : line)
    }
}

/// One local CLI. A new tool is added by writing an adapter, not by editing AgentClient.
protocol AgentAdapter: Sendable {
    var engine: Engine { get }
    /// Relative paths are resolved against the user's home directory.
    var locations: [String] { get }
    var supportsImages: Bool { get }
    var supportsLinkedHistory: Bool { get }
    var runsCommands: Bool { get }
    var loginArguments: [String] { get }
    var loginUsesStderr: Bool { get }
    func login(_ output: Data, exitCode: Int32) -> LoginState
    /// Reports progress while it works, so silence means it is stuck.
    var streams: Bool { get }
    func arguments(_ request: AgentRequest) -> [String]
    func reply(_ output: Data, _ request: AgentRequest) throws -> AgentReply
    /// The tool's own error messages on stdout, never text written by the agent.
    func failure(_ output: Data) -> String
    /// What one line of the tool's output says it is doing. Lines that are not a step give nothing.
    func steps(_ event: [String: Any]) -> [AgentStep]
}

extension AgentAdapter {
    var supportsImages: Bool { false }
    var supportsLinkedHistory: Bool { false }
    var runsCommands: Bool { true }
    var streams: Bool { false }
    var loginUsesStderr: Bool { false }
    func steps(_ event: [String: Any]) -> [AgentStep] { [] }

    /// Cursor and Claude Code end with one JSON result. It is the whole output, or the last line after the steps.
    func result(in output: Data) -> [String: Any]? {
        if let whole = try? JSONSerialization.jsonObject(with: output) as? [String: Any] { return whole }
        for line in output.split(separator: 10).reversed() {
            if let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any], obj["type"] as? String == "result" { return obj }
        }
        return nil
    }

    func failure(_ output: Data) -> String {
        guard let obj = result(in: output) else {
            // Steps without a result are what the agent did and said, not an error message of the tool.
            if let first = output.split(separator: 10, maxSplits: 1).first, (try? JSONSerialization.jsonObject(with: Data(first))) is [String: Any] { return "" }
            return String(decoding: output.prefix(20_000), as: UTF8.self)
        }
        guard obj["is_error"] as? Bool == true else { return "" }
        return [obj["result"], obj["error"], obj["message"]].compactMap { $0 as? String }.joined(separator: "\n")
    }

    /// What an assistant message says and which tools it calls. Cursor and Claude Code share this shape.
    func spoken(_ event: [String: Any]) -> [AgentStep] {
        guard event["type"] as? String == "assistant", let message = event["message"] as? [String: Any],
              let content = message["content"] as? [[String: Any]] else { return [] }
        return content.compactMap { block in
            switch block["type"] as? String {
            case "text": (block["text"] as? String).map { AgentStep(.say, $0) }
            case "tool_use": (block["name"] as? String).map { AgentStep.tool($0, block["input"] as? [String: Any] ?? [:]) }
            default: nil
            }
        }
    }

    /// Cursor and Claude Code share the same JSON result.
    func jsonReply(_ output: Data, _ request: AgentRequest, accept: ([String: Any]) -> Bool = { _ in true }) throws -> AgentReply {
        guard let obj = result(in: output), accept(obj),
              obj["is_error"] as? Bool != true, let value = obj["session_id"] as? String,
              let id = UUID(uuidString: value), request.thread == nil || request.thread == id,
              let text = obj["result"] as? String, !text.isEmpty else {
            throw ClientError("未能核对 \(engine.rawValue) 返回结果与会话。")
        }
        return AgentReply(text: text, thread: id, usage: TokenUsage.read(obj["usage"] as? [String: Any], engine: engine))
    }
}

struct CodexAdapter: AgentAdapter {
    let engine = Engine.codex
    let locations = [".local/bin/codex", "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex",
                     "/Applications/Codex.app/Contents/Resources/codex", "/opt/homebrew/bin/codex", "/usr/local/bin/codex"]
    let supportsImages = true
    let supportsLinkedHistory = true
    let streams = true
    let loginArguments = ["login", "status"]
    let loginUsesStderr = true

    func login(_ output: Data, exitCode: Int32) -> LoginState {
        let status = String(decoding: output, as: UTF8.self).lowercased()
        if status.contains("not logged in") { return ("未登录", nil) }
        if exitCode == 0 && status.contains("logged in") { return ("已登录", nil) }
        return ("未确认", nil)
    }

    func arguments(_ request: AgentRequest) -> [String] {
        var args = ["exec", "--cd", request.directory, "--sandbox", request.access.rawValue, "--ignore-user-config",
                    "--skip-git-repo-check", "--json", "--output-last-message", request.replyFile.path]
        if request.ephemeral { args += ["--ephemeral"] }
        if let command = request.referenceCommand {
            // JSON quoted strings/arrays are valid TOML values and keep IDs literal.
            let encoder = JSONEncoder(); encoder.outputFormatting = [.withoutEscapingSlashes]
            let quoted = String(decoding: (try! encoder.encode(command.path)), as: UTF8.self)
            let values = String(decoding: (try! encoder.encode(request.referenceArguments)), as: UTF8.self)
            args += ["-c", "mcp_servers.myteam.command=\(quoted)", "-c", "mcp_servers.myteam.args=\(values)"]
        }
        if let thread = request.thread { args += ["resume", thread.uuidString.lowercased()] }
        if let source = request.forkFrom { args += ["fork", source.uuidString.lowercased()] }
        if let model = request.model, !model.isEmpty { args += ["--model", model] }
        if request.web { args += ["-c", #"web_search="live""#] }
        if request.ephemeral && !request.web {
            args += ["-c", #"web_search="disabled""#, "--disable", "shell_tool", "--disable", "unified_exec", "--disable", "apps"]
        }
        return args + request.images.flatMap { ["--image", $0] } + ["-"]
    }

    func reply(_ output: Data, _ request: AgentRequest) throws -> AgentReply {
        var id: UUID?
        for line in output.split(separator: 10) {
            if let event = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
               event["type"] as? String == "thread.started", let value = event["thread_id"] as? String {
                id = UUID(uuidString: value)
                break
            }
        }
        guard let id, id != request.forkFrom, request.thread == nil || request.thread == id else {
            throw ClientError("未能核对 Codex 会话，已停止后续任务。")
        }
        guard let text = try? String(contentsOf: request.replyFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { throw ClientError("Codex 没有返回正文。") }
        var usage: TokenUsage?
        for line in output.split(separator: 10).reversed() {
            guard let event = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  event["type"] as? String == "turn.completed" else { continue }
            usage = TokenUsage.read(event["usage"] as? [String: Any], engine: engine)
            break
        }
        return AgentReply(text: text, thread: id, usage: usage)
    }
}

extension CodexAdapter {
    func failure(_ output: Data) -> String {
        output.split(separator: 10).compactMap { line -> String? in
            guard let event = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  let type = event["type"] as? String, type == "error" || type == "turn.failed" else { return nil }
            let nested = event["error"] as? [String: Any]
            return [event["message"], event["error"], nested?["message"], nested?["code"]].compactMap { $0 as? String }.joined(separator: " ")
        }.joined(separator: "\n")
    }

    func steps(_ event: [String: Any]) -> [AgentStep] {
        guard let item = event["item"] as? [String: Any], let type = item["type"] as? String else { return [] }
        let started = event["type"] as? String == "item.started", done = event["type"] as? String == "item.completed"
        switch type {
        case "command_execution" where started:
            // "/bin/zsh -lc 'swift build'" is shown as the command the member chose.
            guard let command = item["command"] as? String else { return [] }
            return [AgentStep(.run, command.wholeMatch(of: /(?s)\S*sh -l?c (['"])(.*)\1/).map { String($0.2) } ?? command)]
        case "file_change" where done:
            return (item["changes"] as? [[String: Any]] ?? []).compactMap { ($0["path"] as? String).map { AgentStep(.edit, $0) } }
        case "web_search" where done:
            return (item["query"] as? String).map { [AgentStep(.search, $0)] } ?? []
        case "mcp_tool_call" where started:
            return [AgentStep(.tool, [item["server"], item["tool"]].compactMap { $0 as? String }.joined(separator: "."))]
        // The final answer arrives as the reply itself.
        case "agent_message" where done && item["phase"] as? String != "final_answer":
            return (item["text"] as? String).map { [AgentStep(.say, $0)] } ?? []
        default:
            return []
        }
    }
}

struct CursorAdapter: AgentAdapter {
    let engine = Engine.cursor
    let locations = [".local/bin/cursor-agent", "/opt/homebrew/bin/cursor-agent", "/usr/local/bin/cursor-agent"]
    let loginArguments = ["status", "--format", "json"]

    func login(_ output: Data, exitCode: Int32) -> LoginState {
        guard let reply = try? JSONSerialization.jsonObject(with: output) as? [String: Any],
              let authenticated = reply["isAuthenticated"] as? Bool else {
            // Older CLIs print the same plain text as Codex.
            return CodexAdapter().login(output, exitCode: exitCode)
        }
        guard authenticated, exitCode == 0 else { return ("未登录", nil) }
        let user = reply["userInfo"] as? [String: Any]
        let id = (user?["userId"] as? String) ?? (user?["email"] as? String)
        let key = id.flatMap { value -> String? in
            guard !value.isEmpty else { return nil }
            return "cursor.remaining." + Data(SHA256.hash(data: Data(value.utf8))).base64EncodedString()
        }
        return ("已登录", key)
    }

    func arguments(_ request: AgentRequest) -> [String] {
        // stream-json reports every tool call while it works and ends with the same result as json.
        var args = ["--print", "--output-format", "stream-json", "--workspace", request.directory]
        if request.access == .readOnly {
            args += ["--mode", "ask"]
            if request.ephemeral { args += ["--sandbox", "enabled"] }
        } else {
            // This CLI's ask/plan modes cannot edit. Headless --print never shows an
            // approval prompt, and --sandbox enabled keeps the write off the project.
            // Workspace-write turns the sandbox off and allows the tools already granted.
            args += ["--sandbox", "disabled", "--force"]
        }
        if request.trusted { args.append("--trust") }
        if let thread = request.thread { args += ["--resume", thread.uuidString.lowercased()] }
        if let model = request.model, !model.isEmpty { args += ["--model", model] }
        return args
    }

    func reply(_ output: Data, _ request: AgentRequest) throws -> AgentReply { try jsonReply(output, request) }

    func steps(_ event: [String: Any]) -> [AgentStep] {
        // {"type":"tool_call","subtype":"started","tool_call":{"readToolCall":{"args":{"path":…}}}}
        guard event["type"] as? String == "tool_call" else { return spoken(event) }
        guard event["subtype"] as? String == "started", let call = event["tool_call"] as? [String: Any],
              let (key, value) = call.first(where: { $0.key.hasSuffix("ToolCall") || $0.key == "function" }),
              let body = value as? [String: Any] else { return [] }
        if key == "function" { return [AgentStep.tool(body["name"] as? String ?? key, [:])] }
        return [AgentStep.tool(String(key.dropLast("ToolCall".count)), body["args"] as? [String: Any] ?? [:])]
    }
}

struct ClaudeAdapter: AgentAdapter {
    let supportsImages = true
    let engine = Engine.claude
    let locations: [String] = []
    let runsCommands = false
    let loginArguments = ["auth", "status"]

    func login(_ output: Data, exitCode: Int32) -> LoginState {
        guard let reply = try? JSONSerialization.jsonObject(with: output) as? [String: Any],
              let loggedIn = reply["loggedIn"] as? Bool else { return ("未确认", nil) }
        return (loggedIn && exitCode == 0 ? "已登录" : "未登录", nil)
    }

    func arguments(_ request: AgentRequest) -> [String] {
        // Use the Cage session, never project hooks, external MCP servers or shell tools.
        // stream-json needs --verbose with --print; it reports each step and ends with the same result as json.
        let tools = request.access == .readOnly ? "Read,Glob,Grep" : "Read,Glob,Grep,Edit,Write"
        let webTools = request.web ? ["WebSearch", "WebFetch"] : []
        let activeTools = (request.ephemeral || request.chatOnly ? [] : [tools]) + webTools
        var args = ["--print", "--output-format", "stream-json", "--verbose", "--setting-sources", "",
                    "--settings", #"{"disableAllHooks":true}"#, "--strict-mcp-config",
                    "--disable-slash-commands", "--permission-mode", request.access == .readOnly ? "dontAsk" : "acceptEdits",
                    "--tools", activeTools.joined(separator: ",")]
        if !request.images.isEmpty { args += ["--input-format", "stream-json"] }
        var allowed = webTools
        if request.ephemeral {
            args.append("--no-session-persistence")
        }
        if let config = request.referenceConfig {
            args += ["--mcp-config", config.path]
            allowed.append("mcp__myteam__myteam_conversation")
            if request.recall { allowed += ["mcp__myteam__myteam_recall", "mcp__myteam__myteam_propose"] }
        }
        if !allowed.isEmpty { args += ["--allowedTools", allowed.joined(separator: ",")] }
        if let thread = request.thread { args += ["--resume", thread.uuidString.lowercased()] }
        if let model = request.model, !model.isEmpty { args += ["--model", model] }
        return args
    }

    func reply(_ output: Data, _ request: AgentRequest) throws -> AgentReply {
        try jsonReply(output, request) { $0["type"] as? String == "result" && $0["subtype"] as? String == "success" }
    }

    func steps(_ event: [String: Any]) -> [AgentStep] { spoken(event) }
}

extension Engine {
    /// Cursor has no switch for this that we have tested.
    public var searchesWeb: Bool { self != .cursor }
    var adapter: any AgentAdapter {
        switch self {
        case .codex: CodexAdapter()
        case .cursor: CursorAdapter()
        case .claude: ClaudeAdapter()
        }
    }
    /// The steps in complete lines of this tool's output, the way the member's card shows them.
    public func steps(in lines: Data, directory: String) -> [AgentStep] {
        lines.split(separator: 10).flatMap { line -> [AgentStep] in
            guard let event = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { return [] }
            return adapter.steps(event).compactMap { $0.shown(in: directory) }
        }
    }
    public var supportsImages: Bool { adapter.supportsImages }
    public var supportsLinkedHistory: Bool { adapter.supportsLinkedHistory }
    public var runsCommands: Bool { adapter.runsCommands }
}

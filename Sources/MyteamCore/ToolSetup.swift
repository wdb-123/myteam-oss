import Foundation

/// Installs, signs in and connects local tools from inside the app, so nobody needs a terminal.
/// Every change starts with a button the user pressed.
public struct ToolSetup: Sendable {
    static let name = "myteam"
    private let home: URL
    private let program: URL

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser, program: URL = MemoryInterface.installed) {
        (self.home, self.program) = (home, program)
    }

    private func tag(_ engine: Engine) -> String {
        switch engine { case .codex: "codex"; case .cursor: "cursor"; case .claude: "claude" }
    }
    private var cursorFile: URL { home.appendingPathComponent(".cursor/mcp.json") }

    // MARK: Shared memory

    /// Reads the tool's own settings. Starts nothing.
    public func isConnected(_ engine: Engine) -> Bool {
        switch engine {
        case .codex:
            guard let text = try? String(contentsOf: home.appendingPathComponent(".codex/config.toml"), encoding: .utf8) else { return false }
            var inside = false
            for line in text.split(whereSeparator: \.isNewline).map({ $0.trimmingCharacters(in: .whitespaces) }) {
                if line.hasPrefix("[") { inside = line == "[mcp_servers.\(Self.name)]" }
                else if inside, line.hasPrefix("command"), line.contains("\"\(program.path)\"") { return true }
            }
            return false
        case .claude: return false
        case .cursor: return listed(in: cursorFile)
        }
    }

    private func listed(in file: URL) -> Bool {
        guard let data = try? Data(contentsOf: file), let all = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let servers = all["mcpServers"] as? [String: Any], let own = servers[Self.name] as? [String: Any] else { return false }
        return own["command"] as? String == program.path
    }

    /// Adds one entry and leaves every other setting alone.
    public func connect(_ engine: Engine, tool: URL) async throws {
        if !isConnected(engine) { try await add(engine, tool) }
        try allow(engine, true)
        if engine == .cursor { try prepareCursorMember() }
    }

    private func add(_ engine: Engine, _ tool: URL) async throws {
        guard FileManager.default.isExecutableFile(atPath: program.path) else { throw ClientError("记忆接口没有装好，请重新打开 Myteam。") }
        let command = ["--", program.path, "--tool", tag(engine)]
        switch engine {
        case .codex: try await run(tool, ["mcp", "add", Self.name] + command)
        case .claude: throw ClientError("请在电脑页配置 Cage。")
        case .cursor: try editCursor { $0[Self.name] = ["command": program.path, "args": ["--tool", "cursor"]] as [String: Any] }
        }
        guard isConnected(engine) else { throw ClientError("\(engine.rawValue) 没有保存这条连接。") }
    }

    public func disconnect(_ engine: Engine, tool: URL) async throws {
        try allow(engine, false)
        guard isConnected(engine) else { return }
        switch engine {
        case .codex: try await run(tool, ["mcp", "remove", Self.name])
        case .claude: return
        case .cursor: try editCursor { $0[Self.name] = nil }
        }
    }

    /// Both tools ask before every use of a connection, and nobody is there to answer when they work alone.
    /// Only Myteam's own memory tools are allowed, nothing else. Codex needs no such entry.
    private func permission(_ engine: Engine) -> (file: URL, entries: [String])? {
        switch engine {
        case .codex, .claude: nil
        case .cursor: (home.appendingPathComponent(".cursor/cli-config.json"), ["Mcp(\(Self.name):*)"])
        }
    }

    /// The tool may read and add to the shared memory without asking each time.
    public func isAllowed(_ engine: Engine) -> Bool {
        if engine == .claude { return false }
        guard let (file, entries) = permission(engine) else { return true }
        guard let data = try? Data(contentsOf: file), let all = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rules = all["permissions"] as? [String: Any], let allow = rules["allow"] as? [String] else { return false }
        return Set(entries).isSubset(of: allow)
    }

    private func allow(_ engine: Engine, _ value: Bool) throws {
        guard let (file, entries) = permission(engine), value ? !isAllowed(engine) : FileManager.default.fileExists(atPath: file.path) else { return }
        try edit(file, of: engine) { all in
            guard all["permissions"] == nil || all["permissions"] is [String: Any] else { return false }
            var rules = all["permissions"] as? [String: Any] ?? [:]
            guard rules["allow"] == nil || rules["allow"] is [String] else { return false }
            let others = (rules["allow"] as? [String] ?? []).filter { !entries.contains($0) }
            rules["allow"] = value ? others + entries : others
            // Cursor expects both lists.
            if engine == .cursor, rules["deny"] == nil { rules["deny"] = [String]() }
            all["permissions"] = rules
            return true
        }
    }

    // Cursor filters the parent environment. Store placeholders only. Each CLI
    // resolves its own task, even when two projects run at the same time.
    private static let cursorVariables = [
        MemoryInterface.memberFlag, "MYTEAM_SSH_PROJECT", MemoryInterface.referenceFlag,
        "MYTEAM_REFERENCE_DATABASE", MemoryUsage.variable, MemberRecall.variable,
        MemberRecall.proposalVariable, MemberRoutines.variable, MemberRoutines.changeVariable,
        MacProjectFiles.variable, FreefallPort.variable, "MYTEAM_IMAGE_SSH"
    ]

    package func prepareCursorMember() throws {
        guard isAllowed(.cursor), isConnected(.cursor) else { return }
        try edit(cursorFile, of: .cursor) { all in
            guard var servers = all["mcpServers"] as? [String: Any],
                  var own = servers[Self.name] as? [String: Any],
                  own["command"] as? String == program.path,
                  own["args"] as? [String] == ["--tool", "cursor"],
                  own["env"] == nil || own["env"] is [String: Any] else { return false }
            var env = own["env"] as? [String: Any] ?? [:]
            for key in Self.cursorVariables {
                env[key] = "${env:\(key)}"
            }
            own["env"] = env
            servers[Self.name] = own
            all["mcpServers"] = servers
            return true
        }
    }

    private func editCursor(_ change: (inout [String: Any]) -> Void) throws {
        try edit(cursorFile, of: .cursor) { all in
            guard all["mcpServers"] == nil || all["mcpServers"] is [String: Any] else { return false }
            var servers = all["mcpServers"] as? [String: Any] ?? [:]
            change(&servers)
            all["mcpServers"] = servers
            return true
        }
    }

    /// Never replaces a file that cannot be understood completely.
    private func edit(_ link: URL, of engine: Engine, _ change: (inout [String: Any]) -> Bool) throws {
        let fm = FileManager.default
        // A linked file is edited where it really is.
        let file = link.resolvingSymlinksInPath()
        let refused = ClientError("\(engine.rawValue) 的设置格式无法识别，没有改动它。")
        var all: [String: Any] = [:], mode: Any?
        if fm.fileExists(atPath: file.path) {
            guard let found = try? JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any] else { throw refused }
            all = found
            mode = try fm.attributesOfItem(atPath: file.path)[.posixPermissions]
        }
        let original = all as NSDictionary
        guard change(&all) else { throw refused }
        if original.isEqual(to: all) { return }
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: all, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]).write(to: file, options: .atomic)
        if let mode { try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: file.path) }
    }

    // MARK: Account and installation

    /// The tool opens its own sign-in page in the browser. Myteam never sees the password.
    public func signIn(_ engine: Engine, tool: URL) async throws {
        guard engine != .claude else { throw ClientError("请在电脑页登录 Cage。") }
        let args = ["login"]
        do { try await run(tool, args, timeout: .seconds(300)) }
        catch is CancellationError { throw CancellationError() }
        catch { throw ClientError("\(engine.rawValue) 登录没有完成，请再点一次「登录」。") }
    }

    private static func installer(_ engine: Engine) -> (url: URL, hosts: Set<String>) {
        switch engine {
        case .codex: (URL(string: "https://chatgpt.com/codex/install.sh")!, ["chatgpt.com", "releases.openai.com"])
        case .cursor: (URL(string: "https://cursor.com/install")!, ["cursor.com"])
        case .claude: (URL(string: "https://github.com/Lee-xeo/Claude-Cage/releases")!, [])
        }
    }

    public static func source(of engine: Engine) -> String { installer(engine).url.host() ?? "" }

    /// Runs the maker's own installer, from the maker's own address. It needs no administrator password.
    public func install(_ engine: Engine) async throws {
        guard engine != .claude else { throw ClientError("请在电脑页安装 Cage。") }
        let (url, hosts) = Self.installer(engine)
        let (data, response) = try await URLSession.shared.data(from: url)
        guard let web = response as? HTTPURLResponse, web.statusCode == 200, web.url?.scheme == "https", hosts.contains(web.url?.host() ?? "") else {
            throw ClientError("没能从 \(url.host() ?? "") 下载 \(engine.rawValue)，请检查网络后再试。")
        }
        try await install(engine, script: data)
    }

    public func install(_ engine: Engine, script: Data) async throws {
        guard script.starts(with: Data("#!".utf8)) else { throw ClientError("下载到的不是 \(engine.rawValue) 的安装程序，已停止。") }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("myteam-install-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("install.sh")
        try script.write(to: file)
        do { try await run(URL(fileURLWithPath: "/bin/bash"), [file.path], timeout: .seconds(900)) }
        catch is CancellationError { throw CancellationError() }
        catch { throw ClientError("\(engine.rawValue) 没有装好，请检查网络后再试。") }
    }

    private func run(_ tool: URL, _ args: [String], timeout: Duration = .seconds(60)) async throws {
        let process = Process(), input = Pipe()
        process.executableURL = tool
        process.arguments = args
        process.currentDirectoryURL = home
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = home.path
        env["PATH"] = (env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin") + ":/opt/homebrew/bin:/usr/local/bin"
        env["CODEX_NON_INTERACTIVE"] = "1"
        process.environment = env
        // Kept open: some sign-in pages are abandoned when the input ends.
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        let deadline = ContinuousClock.now.advanced(by: timeout)
        do {
            while process.isRunning {
                if ContinuousClock.now >= deadline { throw ClientError("等待超时。") }
                try await Task.sleep(for: .milliseconds(150))
            }
        } catch {
            process.terminate()
            throw error
        }
        guard process.terminationStatus == 0 else { throw ClientError("\(tool.lastPathComponent) 没有完成。") }
    }
}

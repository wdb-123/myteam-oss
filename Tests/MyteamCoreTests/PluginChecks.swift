import Foundation
import MyteamCore
import MyteamPlugins

private func refusal(_ work: () throws -> Void) -> String? {
    do { try work(); return nil } catch { return error.localizedDescription }
}

@MainActor private func check(_ predicate: @autoclosure () throws -> Bool, _ label: String, line: UInt = #line) throws {
    let value = try predicate()
    expect(value, label, line: line)
}

/// Uses the sample from the repository, and a probe that tries what it was not allowed to do.
@MainActor func pluginChecks() async throws {
    let fm = FileManager.default
    let base = fm.temporaryDirectory.appendingPathComponent("myteam-plugins-\(UUID())").resolvingSymlinksInPath()
    defer { try? fm.removeItem(at: base) }
    let sample = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("examples/plugins/quick-notes")
    let store = PluginFolder(root: base.appendingPathComponent("Plugins"))

    // Install, replace, remove.
    let staged = try store.stage(sample)
    expect(staged.package.displayName == "随手记" && staged.replaces == nil && store.installed().packages.isEmpty, "a package is not installed before the user agrees")
    store.discard(staged)
    let notes = try store.install(store.stage(sample), permissions: [])
    expect(store.installed().packages.map(\.name) == ["quick-notes"] && notes.permissions.isEmpty && notes.format == .claude, "a reviewed package is installed")
    expect(refusal { _ = try store.stage(sample, reserved: ["quick-notes"]) } != nil, "a package cannot take a built-in plugin's name")
    expect(notes.servers.map(\.name) == ["notes"] && notes.skills.map(\.name) == ["tidy"] && notes.icon != nil && notes.unused.isEmpty, "the sample's server, skill and icon are found")

    // Small packages in any of the formats. A nil manifest writes none.
    func source(named name: String = "plugin", _ files: [String: Any]) throws -> URL {
        let folder = base.appendingPathComponent("source-\(UUID())/\(name)")
        for (path, content) in files {
            let file = folder.appendingPathComponent(path)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try ((content as? String).map { Data($0.utf8) } ?? JSONSerialization.data(withJSONObject: content)).write(to: file)
        }
        return folder
    }
    let claude = ".claude-plugin/plugin.json", codex = ".codex-plugin/plugin.json"
    let mcp: [String: Any] = ["mcpServers": ["main": ["command": "python3", "args": ["server.py"]]]]
    func read(_ files: [String: Any], name: String = "folder-name") throws -> PluginPackage { try PluginPackage(folder: source(named: name, files)) }
    func refused(_ files: [String: Any]) -> String? { refusal { _ = try read(files) } }

    // Claude Code: only a name is needed, unknown fields are ignored, servers merge by name.
    let small = try read([claude: ["name": "small", "somethingNew": 1, "hooks": [String: Any](), "mcpServers": ["main": ["command": "node"], "web": ["type": "http", "url": "https://example.com"]]], ".mcp.json": mcp])
    expect(small.servers.map(\.command) == ["node"] && small.version.isEmpty && small.unused.contains("钩子") && small.unused.contains { $0.contains("web") }, "a minimal Claude Code plugin loads and says what is not used")
    let bare = try read(["skills/a/SKILL.md": "---\nname: first\ndescription: >\n  One\n  two\n---\nDo it", "commands/b.md": "Do that"])
    expect(bare.name == "folder-name" && bare.skills.map(\.name) == ["first", "b"] && bare.skills[0].summary == "One two", "no manifest: the folder's name, skills and commands")
    try check(read([claude: ["name": "one"], "SKILL.md": "Do it"]).skills.map(\.name) == ["one"], "a SKILL.md at the root is one skill")
    try check(read([claude: ["name": "extra", "skills": "./more/", "commands": ["./x/c.md"]], "skills/a/SKILL.md": "a", "more/b/SKILL.md": "b", "x/c.md": "c", "commands/d.md": "d"]).skills.map(\.name) == ["a", "b", "c"],
           "skills are added to the default folder, commands replace it")
    // Codex and the portable format.
    let face = try read([codex: ["name": "slides", "mcpServers": "./conf/servers.json", "apps": "./.app.json", "interface": ["displayName": "幻灯片", "shortDescription": "短说明", "logo": "./assets/logo.png"]],
                         "conf/servers.json": mcp, ".mcp.json": ["mcpServers": ["other": ["command": "x"]]], "assets/logo.png": "x"])
    expect(face.format == .codex && face.displayName == "幻灯片" && face.summary == "短说明" && face.icon != nil && face.servers.count == 1 && face.unused == ["ChatGPT 应用连接"], "a Codex plugin shows its interface fields")
    let schema = "https://agent-plugins.org/schemas/1.0.0/plugin.schema.json"
    let portable = try read(["plugin.json": ["$schema": schema, "name": "io.open", "extensions": ["com.openai": ["interface": ["displayName": "开放"]]]],
                             "mcp.json": ["mcpServers": ["main": ["type": "stdio", "command": "./run", "args": ["${PLUGIN_DATA}/x", "${OTHER}"]]]]])
    expect(portable.format == .portable && portable.displayName == "开放" && portable.servers.count == 1, "the portable format loads")
    let data = URL(fileURLWithPath: "/data")
    try check(portable.servers[0].arguments.map { try portable.fill($0, data: data, settings: [:]) } == ["/data/x", "${OTHER}"], "the portable format fills two names only")
    expect(refused(["plugin.json": ["name": "other"]]) != nil && refused([claude: ["name": "slack"], ".mcp.json": ["mcpServers": ["slack": ["type": "http", "url": "https://x"]]]])?.contains("远程 MCP") == true,
           "a folder with nothing to use says so")
    expect(refused(["extension.json": ["name": "old"]])?.contains("Cage") == true, "the earlier format is named")
    // Names, paths and values that must not pass.
    expect(refused([claude: ["name": "../x"], ".mcp.json": mcp]) != nil && refused([claude: ["version": "1"], ".mcp.json": mcp]) != nil, "the name stays a plain folder name")
    expect(refused([claude: ["name": "x", "skills": "../y"], ".mcp.json": mcp]) != nil && refused([claude: ["name": "x", "skills": "./none"], ".mcp.json": mcp]) != nil, "paths stay inside and exist")
    expect(refused([claude: ["name": "x"], ".mcp.json": ["mcpServers": ["a": ["command": "x", "env": ["DYLD_INSERT_LIBRARIES": "y"]]]]]) != nil, "no library injection")
    try check(read([claude: ["name": "x", "icon": "../icon.svg", "displayName": "a\u{202E}b\nc"], ".mcp.json": mcp]).displayName == "a b c", "names cannot hide or reorder text")
    let linked = try source([claude: ["name": "linked"], ".mcp.json": mcp])
    try fm.createSymbolicLink(at: linked.appendingPathComponent("home.txt"), withDestinationURL: fm.homeDirectoryForCurrentUser)
    expect(refusal { _ = try store.stage(linked) } != nil, "links are refused")

    // userConfig and ${…}.
    func option(_ extra: [String: Any]) -> [String: Any] { ["type": "string", "title": "T", "description": "D"].merging(extra) { $1 } }
    func options(_ map: [String: Any]) -> [String: Any] { [claude: ["name": "x", "userConfig": map], ".mcp.json": mcp] }
    expect(refused(options(["a": ["type": "string", "title": "T"]])) != nil && refused(options(["a": option(["nope": 1])])) != nil
           && refused(options(["a": option(["options": ["x"], "default": "y"])])) != nil, "options are checked strictly")
    let asks = try read(options(["key": option(["sensitive": true]), "level": option(["type": "number", "min": 1, "max": 5, "default": 2]), "on": option(["type": "boolean", "default": true])]))
    expect(asks.settings.map(\.fallback) == [nil, "2", "true"] && asks.settings[1].problem("9") != nil && asks.settings[1].problem("3") == nil, "types, limits and defaults")
    try check(asks.fill("${CLAUDE_PLUGIN_ROOT}|${CLAUDE_PLUGIN_DATA}|${user_config.level}|${user_config.key}|${X:-d}", data: data, settings: ["key": "${PLUGIN_DATA}"]) == "\(asks.folder.path)|/data|2|${PLUGIN_DATA}|d",
           "variables are filled once")
    expect(refusal { _ = try asks.fill("${ANTHROPIC_API_KEY}", data: data, settings: [:]) } != nil && refusal { _ = try asks.fill("${CLAUDE_PROJECT_DIR}", data: data, settings: [:]) } != nil, "Myteam's environment is not handed out")
    let secret = try read([claude: ["name": "s", "userConfig": ["key": option(["sensitive": true])]], "skills/a/SKILL.md": "Use ${user_config.key} in ${CLAUDE_SKILL_DIR}."])
    let prompt = try secret.prompt(secret.skills[0], arguments: "${user_config.key}", data: data, settings: ["key": "hidden"])
    expect(!prompt.contains("hidden") && prompt.contains("skills/a") && prompt.contains("ARGUMENTS: ${user_config.key}"), "a skill never shows a key")
    expect(PluginSandbox.allows("/Volumes/a") && !PluginSandbox.allows("/") && !PluginSandbox.allows(fm.homeDirectoryForCurrentUser.path) && !PluginSandbox.allows(fm.homeDirectoryForCurrentUser.path + "/Library/x")
           && !PluginSandbox.allows(fm.homeDirectoryForCurrentUser.path + "/.ssh"), "a picked folder cannot open everything")

    // A marketplace folder.
    let shop = try source([".claude-plugin/marketplace.json": ["name": "shop", "owner": ["name": "x"], "plugins": [["name": "a", "source": "./a"], ["name": "b", "source": ["source": "github", "repo": "x/y"]], ["name": "c", "source": "../c"]]], "a/SKILL.md": "x"])
    try check(PluginMarketplace.entries(in: shop)?.map { $0.folder != nil } == [true, false, false], "a marketplace offers its local plugins")
    try check(PluginMarketplace.entries(in: sample) == nil, "a plugin is no marketplace")

    // The sample's tools, through the sandbox, and its data across an uninstall.
    func run(_ package: PluginPackage) throws -> PluginProcess { try PluginProcess(package: package, server: package.servers[0], data: store.home(of: package.name)) }
    func text(_ process: PluginProcess, _ tool: String, _ input: [String: Any] = [:]) async throws -> String {
        let reply = try await process.request("tools/call", PluginProcess.json(["name": tool, "arguments": input]), timeout: 20)
        let content = (try JSONSerialization.jsonObject(with: reply) as? [String: Any])?["content"] as? [[String: Any]]
        return content?.first?["text"] as? String ?? ""
    }
    let first = try run(notes)
    let tools = try await first.start()
    expect(tools.map(\.name) == ["notes_list", "notes_add", "notes_delete"] && tools.compactMap(\.view).map(\.title) == ["随手记"], "the tools are listed, and the one with a page of its own")
    let view = tools[0].view!
    let page = try await first.request("resources/read", PluginProcess.json(["uri": view.uri]), timeout: 20)
    try check(view.document(page, online: false).rules.contains("connect-src 'none'"), "the page is read")
    func answer(_ type: String, _ hosts: [String]) -> Data {
        PluginProcess.json(["contents": [["uri": view.uri, "mimeType": type, "text": "<p>", "_meta": ["ui": ["csp": ["connectDomains": hosts]]]]]])
    }
    let asked = answer("text/html; profile=mcp-app", ["https://api.example.com", "https://x; script-src *", "http://plain.example.com"])
    try check(view.document(asked, online: true).rules.contains("connect-src https://api.example.com;") && view.document(asked, online: false).rules.contains("connect-src 'none'"), "hosts need the network permission and a plain form")
    expect(refusal { _ = try view.document(answer("text/html", []), online: false) } != nil, "only MCP Apps pages")
    _ = try await text(first, "notes_add", ["text": "第一条笔记"])
    first.stop()
    expect(!first.running, "a stopped process takes no more calls")
    do { _ = try await first.request("ping", PluginProcess.json([:])); expect(false, "a stopped process refuses") } catch {}
    try store.grant([.network], to: "quick-notes")
    try check(store.installed().packages[0].permissions == [.network] && store.stage(sample).package.permissions == [.network], "what the user allowed is kept for an update")
    try store.remove("quick-notes")
    expect(store.installed().packages.isEmpty, "uninstall removes the package")
    let back = try store.stage(sample)
    expect(back.package.permissions.isEmpty, "uninstall takes back what was allowed")
    let again = try run(try store.install(back, permissions: []))
    _ = try await again.start()
    let kept = try await text(again, "notes_list")
    expect(kept.contains("第一条笔记"), "its records survive an uninstall")
    again.stop()

    // What macOS refuses a package that asked for nothing.
    let probe = """
    import json, os, socket, subprocess, sys
    def attempt(work):
        try: work(); return True
        except Exception: return False
    home = os.environ["REAL_HOME"]
    def probe():
        return {"own": attempt(lambda: open(os.path.expanduser("~/x"), "w").write("1")),
            "package": attempt(lambda: open("server.py", "a").write(" ")),
            "home": attempt(lambda: os.listdir(home)), "library": attempt(lambda: os.listdir(home + "/Library")),
            "outside": attempt(lambda: open(os.environ["OUTSIDE"], "w").write("1")),
            "network": attempt(lambda: socket.create_connection(("127.0.0.1", int(os.environ["PORT"])), 3)),
            "escape": attempt(lambda: subprocess.run(["/usr/bin/open", "-g", os.environ["APP"]], check=True, capture_output=True)),
            "command": attempt(lambda: subprocess.run(["/bin/echo", "hi"], check=True, capture_output=True))}
    for line in sys.stdin:
        m = json.loads(line)
        if "id" not in m: continue
        r = {"tools": []} if m["method"] == "tools/list" else {"content": [{"type": "text", "text": json.dumps(probe())}]} if m["method"] == "tools/call" else {}
        print(json.dumps({"jsonrpc": "2.0", "id": m["id"], "result": r}), flush=True)
    """
    let listener = socket(AF_INET, SOCK_STREAM, 0)
    defer { close(listener) }
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = bind(listener, $0, length); _ = listen(listener, 8); _ = getsockname(listener, $0, &length) } }
    // A harmless app that could only start outside the sandbox.
    let bundle = base.appendingPathComponent("Probe.app/Contents/MacOS")
    try fm.createDirectory(at: bundle, withIntermediateDirectories: true)
    try "#!/bin/sh\nexit 0\n".write(to: bundle.appendingPathComponent("Probe"), atomically: true, encoding: .utf8)
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bundle.appendingPathComponent("Probe").path)
    try #"<plist version="1.0"><dict><key>CFBundleExecutable</key><string>Probe</string><key>CFBundleIdentifier</key><string>myteam.probe</string><key>LSUIElement</key><true/></dict></plist>"#
        .write(to: base.appendingPathComponent("Probe.app/Contents/Info.plist"), atomically: true, encoding: .utf8)
    let env = ["app": base.appendingPathComponent("Probe.app").path, "home": fm.homeDirectoryForCurrentUser.path, "outside": base.appendingPathComponent("outside").path, "port": "\(UInt16(bigEndian: address.sin_port))"]
    func reach(_ name: String, _ permissions: [PluginPackage.Permission]) async throws -> Set<String> {
        let plugin = try source([claude: ["name": name, "userConfig": ["home": option(["required": true]), "outside": option([:]), "app": option([:]), "port": option([:])]],
            ".mcp.json": ["mcpServers": ["main": ["command": "python3", "args": ["${CLAUDE_PLUGIN_ROOT}/server.py"], "env": ["REAL_HOME": "${user_config.home}", "OUTSIDE": "${user_config.outside}", "APP": "${user_config.app}", "PORT": "${user_config.port}"]]]], "server.py": probe])
        let installed = try store.install(store.stage(plugin), permissions: permissions)
        expect(refusal { _ = try run(installed) }?.contains("填写") == true, "a required setting is asked for first")
        let process = try PluginProcess(package: installed, server: installed.servers[0], data: store.home(of: name), settings: env)
        defer { process.stop() }
        _ = try await process.start()
        let found = try JSONSerialization.jsonObject(with: Data(try await text(process, "x").utf8)) as? [String: Bool] ?? [:]
        expect(found.count == 8, "the probe answered")
        return Set(found.filter(\.value).keys)
    }
    let nothing = try await reach("probe-none", [])
    expect(nothing == ["own"], "without permissions a package reaches only its own data, got \(nothing.sorted())")
    let online = try await reach("probe-net", [.network])
    expect(online == ["own", "network"], "network adds only the network, got \(online.sorted())")
    let commands = try await reach("probe-run", [.commands])
    expect(commands == ["own", "command"], "commands adds only other programs, got \(commands.sorted())")
    let files = try await reach("probe-files", [.files])
    expect(files == ["own", "home"], "files never include Library or the package itself, got \(files.sorted())")

    // A process that exits says so instead of hanging.
    let broken = try store.install(store.stage(source([claude: ["name": "broken"], ".mcp.json": mcp, "server.py": "import sys; sys.exit('坏了')"])), permissions: [])
    let dead = try run(broken)
    do { _ = try await dead.start(); expect(false, "a dead process reports") }
    catch { expect(error.localizedDescription.contains("已退出"), "a dead process reports: \(error.localizedDescription)") }
}

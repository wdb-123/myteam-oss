import Foundation
import MyteamCore

/// A plugin folder by the public rules of Claude Code and Codex. Myteam has no format of its own.
///
/// - Claude Code: `.claude-plugin/plugin.json`, `.mcp.json`, `skills/`, `commands/`
/// - Codex: `.codex-plugin/plugin.json` with the same component files
/// - Agent Plugins (the portable format Codex reads too): root `plugin.json` and `mcp.json`
///
/// Unknown fields are ignored, as both tools do. What Myteam knows but does not run is listed in `unused`, so the review can say so.
package struct PluginPackage: Equatable, Sendable, Identifiable {
    /// Neither format has a field for these. The user gives them, and nothing is given by default.
    package enum Permission: String, CaseIterable, Sendable { case files, commands, screen, input, network }
    package enum Format: String, Sendable { case claude = "Claude Code", codex = "Codex", portable = "Agent Plugins" }
    /// A local MCP server. Values still hold their `${…}` parts.
    package struct Server: Equatable, Sendable {
        package let name: String, command: String
        package let arguments: [String]
        package let environment: [String: String]
        package let directory: String?
        package var line: String { ([command] + arguments).joined(separator: " ") }
    }
    package struct Skill: Equatable, Sendable, Identifiable {
        package let name: String, summary: String
        /// Path inside the package.
        package let file: String
        package var id: String { name }
    }
    /// One `userConfig` option.
    package struct Setting: Equatable, Sendable, Identifiable {
        package enum Kind: String, Sendable { case string, number, boolean, directory, file }
        package let id: String, title: String, detail: String
        package let kind: Kind
        package let sensitive: Bool, required: Bool
        package let fallback: String?
        package let choices: [String]
        package let range: ClosedRange<Double>?

        /// Why a value cannot be used, or nil.
        package func problem(_ value: String) -> String? {
            if value.isEmpty { return required ? "请填写「\(title)」。" : nil }
            if !choices.isEmpty, !choices.contains(value) { return "「\(title)」只能选列出的值。" }
            if kind == .number {
                guard let number = Double(value), number.isFinite else { return "「\(title)」要填数字。" }
                if let range, !range.contains(number) { return "「\(title)」超出了允许的范围。" }
            }
            if kind == .directory || kind == .file, !value.hasPrefix("/") { return "「\(title)」要选这台 Mac 上的路径。" }
            return nil
        }
    }

    package let name: String, displayName: String, version: String, summary: String
    package let format: Format
    package let icon: String?
    package let servers: [Server]
    package let skills: [Skill]
    package let settings: [Setting]
    /// Hosts the author says it contacts. Information only, no permission.
    package let hosts: [String]
    /// Parts of the package that do nothing in Myteam.
    package let unused: [String]
    package let folder: URL
    /// Given by the user, never by the manifest.
    package var permissions: [Permission] = []
    package var id: String { name }
    package var iconFile: URL? { icon.map { folder.appendingPathComponent($0) } }

    package static let skillLimit = 60_000

    package static func manifest(in folder: URL) -> (format: Format, file: URL)? {
        for (format, path) in [(Format.claude, ".claude-plugin/plugin.json"), (.codex, ".codex-plugin/plugin.json"), (.portable, "plugin.json")] {
            let file = folder.appendingPathComponent(path)
            guard FileManager.default.fileExists(atPath: file.path) else { continue }
            // Many projects have some other plugin.json at the root.
            if format == .portable, (try? object(file))?.text("$schema")?.hasPrefix("https://agent-plugins.org/") != true { continue }
            return (format, file)
        }
        return nil
    }

    /// Claude Code allows a folder without a manifest: it takes its name from the folder.
    /// `builtIn`: the pages come with the app, so a manifest alone is enough.
    package init(folder: URL, named fallback: String? = nil, builtIn: Bool = false) throws {
        let found = Self.manifest(in: folder)
        let raw = try found.map { try Self.object($0.file) } ?? [:]
        let format = found?.format ?? .claude
        // Presentation in Codex's terms, also when a package carries manifests for both tools.
        let codex = (try? Self.object(folder.appendingPathComponent(".codex-plugin/plugin.json"))) ?? [:]
        let openai = (raw["extensions"] as? [String: Any])?["com.openai"] as? [String: Any]
        let face = (raw["interface"] ?? openai?["interface"] ?? codex["interface"]) as? [String: Any] ?? [:]

        let name = found == nil ? fallback ?? folder.lastPathComponent : raw.text("name") ?? ""
        guard name.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._\-]{0,63}/) != nil, !name.contains("..") else {
            throw ClientError(name.isEmpty ? "plugin.json 缺少 name。" : "插件名「\(name.prefix(60))」只能用字母、数字、点和连字符。")
        }
        (self.name, self.format, self.folder) = (name, format, folder)
        displayName = Self.line(raw.text("displayName") ?? face.text("displayName") ?? name, max: 60)
        version = Self.line(raw.text("version") ?? "", max: 40)
        summary = Self.line(raw.text("description") ?? face.text("shortDescription") ?? "作者没有写说明。", max: 500)
        hosts = ((raw["network"] as? [String: Any])?["hosts"] as? [String] ?? []).prefix(20).map { Self.line($0, max: 100) }
        let icons = [raw.text("icon"), face.text("logo"), face.text("composerIcon"), ".claude-plugin/icon.png", ".claude-plugin/icon.svg", "assets/icon.png", "assets/icon.svg"]
        icon = icons.compactMap { $0 }.first { path in
            guard let file = try? Self.file(path, in: folder) else { return false }
            return ["svg", "png", "jpg", "jpeg"].contains(file.pathExtension.lowercased()) && Self.size(file) <= 2_000_000
        }

        var unused: [String] = []
        // MCP servers: the default file, then the manifest. A later server with the same name wins.
        var all: [String: [String: Any]] = [:]
        let standard = format == .portable ? "mcp.json" : ".mcp.json"
        let inline = format == .portable ? [] : (raw["mcpServers"] as? [Any]) ?? raw["mcpServers"].map { [$0] } ?? []
        // Claude Code adds the manifest's servers to the default file. Codex reads the default file only when the manifest names none.
        if format != .codex || inline.isEmpty, FileManager.default.fileExists(atPath: folder.appendingPathComponent(standard).path) {
            all = try Self.servers(Self.object(folder.appendingPathComponent(standard)))
        }
        for part in inline {
            if let path = part as? String { all.merge(try Self.servers(Self.object(Self.file(path, in: folder)))) { $1 } }
            else if let map = part as? [String: Any] { all.merge(try Self.servers(map)) { $1 } }
            else { throw ClientError("plugin.json 的 mcpServers 无效。") }
        }
        guard all.count <= 20 else { throw ClientError("MCP 服务太多，最多 20 个。") }
        var servers: [Server] = []
        for (id, item) in all.sorted(by: { $0.key < $1.key }) where item["enabled"] as? Bool != false {
            let type = item.text("type") ?? (item["url"] == nil ? "stdio" : "http")
            guard type == "stdio" else { unused.append("远程 MCP 服务 \(Self.line(id, max: 40))"); continue }
            guard let command = item.text("command"), !command.contains("\0") else { throw ClientError("MCP 服务「\(Self.line(id, max: 40))」缺少 command。") }
            guard item["args"] == nil || item["args"] is [String], item["env"] == nil || item["env"] is [String: String] else {
                throw ClientError("MCP 服务「\(Self.line(id, max: 40))」的 args 或 env 无效。")
            }
            let environment = item["env"] as? [String: String] ?? [:]
            if let bad = environment.keys.first(where: { $0.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]*/) == nil || $0.hasPrefix("DYLD_") || $0.hasPrefix("LD_") }) {
                throw ClientError("MCP 服务「\(Self.line(id, max: 40))」的环境变量「\(Self.line(bad, max: 40))」不能使用。")
            }
            servers.append(Server(name: id, command: command, arguments: item["args"] as? [String] ?? [], environment: environment, directory: item.text("cwd")))
        }
        self.servers = servers

        let (skills, large) = try Self.skills(raw, format, in: folder, plugin: name)
        self.skills = skills
        unused += large.map { "技能 \($0)（超过 \(Self.skillLimit / 1_000) KB）" }
        settings = format == .portable ? [] : try Self.settings(raw["userConfig"])

        // Known to one of the two tools, not to Myteam.
        for (title, keys, paths) in [("子代理", ["agents"], ["agents"]), ("钩子", ["hooks"], ["hooks", "hooks.json"]), ("LSP 服务", ["lspServers"], [".lsp.json"]),
                                     ("输出样式", ["outputStyles"], ["output-styles"]), ("工作流", ["workflows"], ["workflows"]),
                                     ("消息通道", ["channels"], []), ("ChatGPT 应用连接", ["apps"], [".app.json"])] {
            if keys.contains(where: { raw[$0] != nil || openai?[$0] != nil }) || paths.contains(where: { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) }) { unused.append(title) }
        }
        self.unused = unused
        if servers.isEmpty, skills.isEmpty, !builtIn {
            if FileManager.default.fileExists(atPath: folder.appendingPathComponent("extension.json").path), found == nil {
                throw ClientError("这是 Cage 的 extension.json 格式。Myteam 改用 Claude Code 和 Codex 的插件格式，写法见 docs/PLUGINS.md。")
            }
            throw ClientError(found == nil && unused.isEmpty ? "这个文件夹不是 Claude Code 或 Codex 插件：没有 plugin.json、MCP 服务或技能。"
                              : "「\(displayName)」里没有 Myteam 能用的部分" + (unused.isEmpty ? "。" : "，只有：" + unused.joined(separator: "、") + "。"))
        }
    }

    // MARK: Parts

    /// `{"mcpServers": {…}}`, or the map itself.
    private static func servers(_ value: [String: Any]) throws -> [String: [String: Any]] {
        guard let map = (value["mcpServers"] ?? value.filter { $0.key != "$schema" }) as? [String: [String: Any]] else { throw ClientError("MCP 配置的 mcpServers 无效。") }
        return map
    }

    private static func paths(_ value: Any?, _ key: String) throws -> [String]? {
        guard let value else { return nil }
        guard let list = (value as? String).map({ [$0] }) ?? value as? [String] else { throw ClientError("plugin.json 的 \(key) 应是路径。") }
        return list
    }

    private static func skills(_ raw: [String: Any], _ format: Format, in folder: URL, plugin: String) throws -> ([Skill], large: [String]) {
        let fm = FileManager.default
        var files: [(name: String, path: String)] = []
        func children(_ path: String) -> [String] { ((try? fm.contentsOfDirectory(atPath: folder.appendingPathComponent(path).path)) ?? []).filter { !$0.hasPrefix(".") }.sorted() }
        func exists(_ path: String) -> Bool { fm.fileExists(atPath: folder.appendingPathComponent(path).path) }
        func add(_ root: String) {
            if exists(root + "/SKILL.md") { files.append(((root as NSString).lastPathComponent, root + "/SKILL.md")); return }
            for child in children(root) where exists("\(root)/\(child)/SKILL.md") { files.append((child, "\(root)/\(child)/SKILL.md")) }
        }
        let listed = format == .portable ? nil : try paths(raw["skills"], "skills")
        add("skills")
        for path in listed ?? [] { add(try inside(path, in: folder)) }
        if listed == nil, !exists("skills"), exists("SKILL.md") { files.append((plugin, "SKILL.md")) }
        if format != .portable {
            // Older flat form of a skill. The manifest replaces the default folder.
            for path in try paths(raw["commands"], "commands") ?? (exists("commands") ? ["commands"] : []) {
                let root = try inside(path, in: folder)
                for file in root.hasSuffix(".md") ? [root] : children(root).filter({ $0.hasSuffix(".md") }).map({ root + "/" + $0 }) {
                    files.append((((file as NSString).lastPathComponent as NSString).deletingPathExtension, file))
                }
            }
        }
        var found: [Skill] = [], large: [String] = [], seen = Set<String>(), names = Set<String>()
        for item in files where seen.insert(item.path).inserted {
            let url = try file(item.path, in: folder)
            guard size(url) <= skillLimit, let text = try? String(contentsOf: url, encoding: .utf8) else { large.append(line(item.name, max: 60)); continue }
            let head = front(text).fields
            let asked = head["name"] ?? item.name
            let name = asked.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._\-]{0,63}/) != nil ? asked : item.name
            guard name.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._\-]{0,63}/) != nil, names.insert(name.lowercased()).inserted else { continue }
            found.append(Skill(name: name, summary: line(head["description"] ?? "", max: 300), file: item.path))
        }
        return (found, large)
    }

    /// The `---` block of a skill: plain `key: value` lines and folded text. Nothing else is needed from it.
    static func front(_ text: String) -> (fields: [String: String], body: String) {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---", let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) else { return ([:], text) }
        var fields: [String: String] = [:], key: String?
        for raw in lines[1..<end] {
            if let match = raw.wholeMatch(of: /([A-Za-z][A-Za-z0-9_\-]*):\s*(.*)/) {
                let value = String(match.2).trimmingCharacters(in: .whitespaces)
                key = String(match.1)
                fields[key!] = [">", "|", ">-", "|-"].contains(value) ? "" : value.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            } else if let key, raw.first == " " || raw.first == "\t" {
                fields[key] = [fields[key] ?? "", raw.trimmingCharacters(in: .whitespaces)].filter { !$0.isEmpty }.joined(separator: " ")
            }
        }
        return (fields, lines[(end + 1)...].joined(separator: "\n"))
    }

    private static func settings(_ value: Any?) throws -> [Setting] {
        guard let value else { return [] }
        guard let map = value as? [String: [String: Any]], map.count <= 40 else { throw ClientError("plugin.json 的 userConfig 无效。") }
        let known: Set<String> = ["type", "title", "description", "required", "default", "options", "multiple", "sensitive", "min", "max"]
        return try map.sorted { $0.key < $1.key }.map { id, item in
            guard id.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]{0,63}/) != nil else { throw ClientError("设置项「\(line(id, max: 40))」的名称无效。") }
            if let extra = item.keys.first(where: { !known.contains($0) }) { throw ClientError("设置项「\(id)」有不认识的字段「\(line(extra, max: 40))」。") }
            guard let kind = item.text("type").flatMap(Setting.Kind.init), let title = item.text("title"), let detail = item.text("description") else {
                throw ClientError("设置项「\(id)」缺少有效的 type、title 或 description。")
            }
            let plain: (Any) -> String? = { value in
                if kind == .boolean { return (value as? Bool).map { $0 ? "true" : "false" } }
                if kind == .number { return (value as? NSNumber)?.stringValue }
                return value as? String
            }
            let low = (item["min"] as? NSNumber)?.doubleValue ?? -.greatestFiniteMagnitude, high = (item["max"] as? NSNumber)?.doubleValue ?? .greatestFiniteMagnitude
            guard low <= high else { throw ClientError("设置项「\(id)」的 min 大于 max。") }
            let setting = Setting(id: id, title: line(title, max: 80), detail: line(detail, max: 300), kind: kind, sensitive: item["sensitive"] as? Bool ?? false,
                                  required: item["required"] as? Bool ?? false, fallback: item["default"].flatMap(plain), choices: item["options"] as? [String] ?? [], range: low...high)
            if let fallback = setting.fallback, let problem = setting.problem(fallback) { throw ClientError("设置项「\(id)」的默认值无效：\(problem)") }
            return setting
        }
    }

    // MARK: Values

    /// Replaces `${…}` once. The portable format knows two names and leaves everything else as it is.
    package func fill(_ text: String, data: URL, settings values: [String: String]) throws -> String {
        var result = "", rest = text[...]
        while let match = rest.firstMatch(of: /\$\{([^}]*)\}/) {
            result += rest[..<match.range.lowerBound]
            rest = rest[match.range.upperBound...]
            let key = String(match.1)
            switch key {
            case "PLUGIN_ROOT": result += folder.path
            case "PLUGIN_DATA": result += data.path
            case _ where format == .portable: result += match.0
            case "CLAUDE_PLUGIN_ROOT": result += folder.path
            case "CLAUDE_PLUGIN_DATA": result += data.path
            case _ where key.hasPrefix("user_config."):
                let id = String(key.dropFirst("user_config.".count))
                guard let setting = settings.first(where: { $0.id == id }) else { throw ClientError("插件用了没有声明的设置项「\(Self.line(id, max: 40))」。") }
                result += values[id] ?? setting.fallback ?? ""
            case "CLAUDE_PROJECT_DIR": throw ClientError("插件需要项目文件夹，Myteam 的页面没有对应的项目。")
            default:
                // Myteam's own environment can hold keys, so it is never read.
                guard let split = key.range(of: ":-") else { throw ClientError("插件需要环境变量 \(Self.line(key, max: 40))，Myteam 不会提供。") }
                result += key[split.upperBound...]
            }
        }
        return result + rest
    }

    /// The text a member gets when the user calls a skill.
    package func prompt(_ skill: Skill, arguments: String, data: URL, settings values: [String: String]) throws -> String {
        let file = try Self.file(skill.file, in: folder)
        var text = Self.front(try String(contentsOf: file, encoding: .utf8)).body.trimmingCharacters(in: .whitespacesAndNewlines)
        for setting in settings { text = text.replacingOccurrences(of: "${user_config.\(setting.id)}", with: setting.sensitive ? "（密钥，不在这里显示）" : values[setting.id] ?? setting.fallback ?? "") }
        for (key, value) in ["CLAUDE_SKILL_DIR": file.deletingLastPathComponent().path, "CLAUDE_PLUGIN_ROOT": folder.path, "PLUGIN_ROOT": folder.path, "CLAUDE_PLUGIN_DATA": data.path, "PLUGIN_DATA": data.path] {
            text = text.replacingOccurrences(of: "${\(key)}", with: value)
        }
        // Last, so nothing in the user's words is replaced.
        if text.contains("$ARGUMENTS") { text = text.replacingOccurrences(of: "$ARGUMENTS", with: arguments) }
        else if !arguments.isEmpty { text += "\n\nARGUMENTS: " + arguments }
        return text + "\n\n技能附带的文件在 \(file.deletingLastPathComponent().path)，读不到时直接说明，不要猜内容。"
    }

    // MARK: Files

    static func object(_ file: URL) throws -> [String: Any] {
        guard size(file) <= 512_000, let data = try? Data(contentsOf: file), let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ClientError("\(file.lastPathComponent) 不是有效的 JSON 对象。")
        }
        return value
    }

    /// A path from the manifest, without `./`. It must stay inside the package.
    static func inside(_ path: String, in folder: URL) throws -> String {
        var parts = path.split(separator: "/", omittingEmptySubsequences: false)
        if parts.first == "." { parts.removeFirst() }
        if parts.last == "" { parts.removeLast() }
        guard !path.contains("\\"), !path.contains("\0"), !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw ClientError("路径「\(line(path, max: 100))」超出了插件文件夹。")
        }
        let clean = parts.joined(separator: "/")
        guard FileManager.default.fileExists(atPath: folder.appendingPathComponent(clean).path) else { throw ClientError("插件里缺少「\(line(path, max: 100))」。") }
        return clean
    }
    static func file(_ path: String, in folder: URL) throws -> URL {
        let url = folder.appendingPathComponent(try inside(path, in: folder))
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { throw ClientError("「\(line(path, max: 100))」不是文件。") }
        return url
    }
    static func size(_ file: URL) -> Int { (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? .max }

    /// Text written by the author, as one line that cannot reorder or hide what the review shows.
    package static func line(_ text: String, max: Int) -> String {
        let clean = text.unicodeScalars.map { scalar -> Character in
            CharacterSet.controlCharacters.contains(scalar) || CharacterSet.newlines.contains(scalar) || (0x202A...0x202E).contains(scalar.value) || (0x2066...0x2069).contains(scalar.value) ? " " : Character(scalar)
        }
        let short = String(clean).split(separator: " ").joined(separator: " ")
        return short.count > max ? short.prefix(max) + "…" : short
    }
}

extension [String: Any] {
    /// A non-empty string.
    func text(_ key: String) -> String? { (self[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
}

/// `marketplace.json` of either tool: a folder that offers several plugins.
package enum PluginMarketplace {
    package struct Entry: Identifiable, Equatable, Sendable {
        package let name: String, summary: String
        /// Nil when the plugin has to be downloaded, which Myteam does not do.
        package let folder: URL?
        package var id: String { name }
    }

    /// Nil when the folder is no marketplace.
    package static func entries(in root: URL) throws -> [Entry]? {
        let files = [".claude-plugin/marketplace.json", ".agents/plugins/marketplace.json"].map(root.appendingPathComponent)
        guard let file = files.first(where: { FileManager.default.fileExists(atPath: $0.path) }) else { return nil }
        guard let list = try PluginPackage.object(file)["plugins"] as? [[String: Any]] else { throw ClientError("marketplace.json 缺少 plugins。") }
        return list.prefix(500).compactMap { item in
            guard let name = item.text("name") else { return nil }
            let source = item["source"] as? [String: Any]
            let path = item.text("source") ?? (source?.text("source") == "local" ? source?.text("path") : nil)
            let whole = path == "." || path == "./"
            let folder = whole ? root : path.flatMap { try? PluginPackage.inside($0, in: root) }.map { root.appendingPathComponent($0) }
            return Entry(name: PluginPackage.line(name, max: 60), summary: PluginPackage.line(item.text("description") ?? "", max: 200), folder: folder)
        }
    }
}

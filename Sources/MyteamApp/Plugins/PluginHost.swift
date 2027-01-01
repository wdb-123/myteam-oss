import AppKit
import MyteamCore
import MyteamPlugins
import Observation
import Security

/// Installed packages and their running processes.
@MainActor @Observable
final class PluginHost {
    private let folder: PluginFolder?
    @ObservationIgnored private let keys: PluginKeys
    private(set) var packages: [PluginPackage] = []
    private(set) var problems: [String: String] = [:]
    /// Pages by package, as its servers last listed them. Saved, so opening Myteam starts no plugin.
    private(set) var views: [String: [PluginView]] = [:]
    /// Why a package's pages could not be listed.
    private(set) var trouble: [String: String] = [:]
    /// Changes when a package is replaced or its settings change, so its page loads again.
    private(set) var revisions: [String: UUID] = [:]
    /// Waiting for the user's yes in the market.
    var reviewing: PluginFolder.Staged?
    /// The plugins of a marketplace folder, waiting for a choice.
    var offers: [PluginMarketplace.Entry]?
    @ObservationIgnored private var sessions: [String: (process: PluginProcess, ready: Task<[PluginProcess.Tool], any Error>)] = [:]
    @ObservationIgnored private var calls: [String: Int] = [:]

    init(root: URL?, useKeychain: Bool) {
        folder = root.map(PluginFolder.init)
        keys = PluginKeys(keychain: useKeychain)
        refresh()
        // A process that ignores the end of its input must not outlive Myteam.
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sessions.values.forEach { $0.process.end() } }
        }
    }

    var available: Bool { folder != nil }

    private func refresh() {
        guard let folder else { return }
        (packages, problems) = folder.installed()
        views = Dictionary(uniqueKeysWithValues: packages.map { package in
            let saved = folder.read("views", of: package.name)["list"].flatMap { try? JSONDecoder().decode([PluginView].self, from: Data($0.utf8)) }
            return (package.name, saved ?? [])
        })
    }

    private func storage() throws -> PluginFolder {
        guard let folder else { throw ClientError("示例团队不能安装插件，请先打开你的团队。") }
        return folder
    }

    // MARK: Install

    /// Copies and checks the folder off the main thread, then asks.
    func review(_ source: URL) async throws {
        let folder = try storage(), reserved = Set(PluginCatalog.all.map(\.manifest.id))
        cancelReview()
        // A folder that is a marketplace and no plugin itself offers a choice first.
        if PluginPackage.manifest(in: source) == nil, let found = try PluginMarketplace.entries(in: source) {
            let local = found.compactMap(\.folder)
            guard !local.isEmpty else { throw ClientError("这个插件目录里的插件都要从网上下载，Myteam 只能安装本机文件夹里的插件。") }
            if local.count > 1 || local[0].standardizedFileURL != source.standardizedFileURL { offers = found; return }
        }
        reviewing = try await Task.detached { try folder.stage(source, reserved: reserved) }.value
    }

    func cancelReview() {
        if let reviewing { folder?.discard(reviewing) }
        reviewing = nil
    }

    @discardableResult func install(permissions: [PluginPackage.Permission] = []) throws -> PluginPackage? {
        guard let staged = reviewing else { return nil }
        reviewing = nil
        let name = staged.package.name
        stop(name)
        do {
            let package = try storage().install(staged, permissions: permissions)
            revisions[name] = UUID()
            refresh()
            return package
        } catch { folder?.discard(staged); refresh(); throw error }
    }

    /// Keeps what the package saved. Keys go: a different package could take the same name later.
    func remove(_ name: String) throws {
        stop(name)
        try storage().remove(name)
        keys.removeAll(of: name)
        trouble[name] = nil
        refresh()
    }

    /// Asks a package's servers for their pages. Runs after the install and after its settings change.
    func listViews(of package: PluginPackage) async {
        guard let folder else { return }
        let revision = revisions[package.name]
        var found: [PluginView] = [], problem: String?
        for server in package.servers {
            do { found += try await session(package, server.name).ready.value.compactMap(\.view) }
            catch { problem = error.localizedDescription }
        }
        // Gone or replaced meanwhile.
        guard revisions[package.name] == revision, packages.contains(where: { $0.name == package.name }) else { return }
        trouble[package.name] = problem
        if problem != nil, found.isEmpty { return }
        // Two tools may share one page.
        var seen = Set<String>()
        found = Array(found.filter { seen.insert($0.server + " " + $0.uri).inserted }.prefix(8))
        guard views[package.name] != found else { return }
        views[package.name] = found
        if let text = (try? JSONEncoder().encode(found)).map({ String(decoding: $0, as: UTF8.self) }) { try? folder.write(["list": text], "views", of: package.name) }
    }

    // MARK: Settings

    func values(of package: PluginPackage) -> [String: String] { folder?.read("settings", of: package.name) ?? [:] }
    func hasKey(_ setting: PluginPackage.Setting, of package: PluginPackage) -> Bool { keys.has(setting.id, of: package.name) }

    /// An empty key leaves the saved one.
    func save(_ values: [String: String], keys fresh: [String: String], permissions: [PluginPackage.Permission], for package: PluginPackage) throws {
        for setting in package.settings {
            let value = setting.sensitive ? fresh[setting.id] ?? "" : values[setting.id] ?? ""
            if setting.sensitive, value.isEmpty, !setting.required || hasKey(setting, of: package) { continue }
            if let problem = setting.problem(value) { throw ClientError(problem) }
        }
        for (id, key) in fresh where !key.isEmpty { try keys.save(key, id, of: package.name) }
        try storage().write(values, "settings", of: package.name)
        try storage().grant(permissions, to: package.name)
        stop(package.name)
        refresh()
        revisions[package.name] = UUID()
        if let fresh = packages.first(where: { $0.name == package.name }) { Task { await listViews(of: fresh) } }
    }

    // MARK: Running

    func busy(_ name: String) -> Bool { calls[name, default: 0] > 0 }

    /// Ends its processes. They start again when a page next needs them.
    func stop(_ name: String) {
        for key in sessions.keys where key.hasPrefix(name + "/") { sessions.removeValue(forKey: key)?.process.stop() }
    }

    private func session(_ package: PluginPackage, _ name: String) throws -> (process: PluginProcess, ready: Task<[PluginProcess.Tool], any Error>) {
        let key = package.name + "/" + name
        if let open = sessions[key], open.process.running { return open }
        sessions.removeValue(forKey: key)?.process.stop()
        guard let server = package.servers.first(where: { $0.name == name }) else { throw ClientError("插件里没有 MCP 服务「\(name)」。") }
        let folder = try storage()
        var settings = folder.read("settings", of: package.name)
        for setting in package.settings where setting.sensitive { settings[setting.id] = keys.read(setting.id, of: package.name) }
        let process = try PluginProcess(package: package, server: server, data: folder.home(of: package.name), settings: settings)
        let open = (process, Task { try await process.start() })
        sessions[key] = open
        return open
    }

    /// Only tools the page's own server offers to pages.
    func tools(_ view: PluginView, of package: PluginPackage) async throws -> [Data] {
        try await session(package, view.server).ready.value.filter(\.forView).map(\.json)
    }
    /// The page's own tool as the server described it.
    func tool(_ view: PluginView, of package: PluginPackage) async throws -> Data? {
        try await session(package, view.server).ready.value.first { $0.name == view.tool }?.json
    }

    func document(_ view: PluginView, of package: PluginPackage) async throws -> PluginView.Document {
        try view.document(await read(view.uri, view, of: package), online: package.permissions.contains(.network))
    }
    func read(_ uri: String, _ view: PluginView, of package: PluginPackage) async throws -> Data {
        let open = try session(package, view.server)
        _ = try await open.ready.value
        return try await open.process.request("resources/read", PluginProcess.json(["uri": uri]), timeout: 30)
    }

    /// The page may call the tools offered to pages. Myteam itself calls the page's own tool when it opens.
    func call(_ tool: String, _ arguments: Data, from view: PluginView, of package: PluginPackage) async throws -> Data {
        calls[package.name, default: 0] += 1
        defer { calls[package.name, default: 1] -= 1 }
        let open = try session(package, view.server)
        guard try await open.ready.value.contains(where: { $0.name == tool && ($0.forView || tool == view.tool) }) else { throw ClientError("插件没有提供工具「\(tool)」。") }
        let input = (try? JSONSerialization.jsonObject(with: arguments)) ?? [String: Any]()
        return try await open.process.request("tools/call", PluginProcess.json(["name": tool, "arguments": input]))
    }

    // MARK: Skills

    /// The skills a message calls by name, `/plugin:skill`, each with its full text.
    func skills(calledIn text: String, among packages: [PluginPackage]) throws -> [(name: String, text: String)] {
        guard let folder, text.contains("/") else { return [] }
        let words = text.split(whereSeparator: \.isWhitespace).map { $0.lowercased() }
        return try packages.flatMap { package in
            try package.skills.compactMap { skill in
                let call = "/\(package.name):\(skill.name)"
                guard words.contains(call.lowercased()) else { return nil }
                let rest = text.replacingOccurrences(of: call, with: "", options: .caseInsensitive).trimmingCharacters(in: .whitespacesAndNewlines)
                return (String(call.dropFirst()), try package.prompt(skill, arguments: rest, data: folder.home(of: package.name), settings: folder.read("settings", of: package.name)))
            }
        }
    }
}

/// Keys a package asked for. In the macOS keychain, never in its files. Temporary workbenches keep them in memory.
private final class PluginKeys {
    private let keychain: Bool
    private var memory: [String: String] = [:]
    init(keychain: Bool) { self.keychain = keychain }

    private func item(_ name: String, _ id: String? = nil) -> [CFString: Any] {
        var query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "Myteam 插件 " + name]
        if let id { query[kSecAttrAccount] = id }
        return query
    }
    /// Asks only whether it exists, so macOS does not prompt.
    func has(_ id: String, of name: String) -> Bool {
        keychain ? SecItemCopyMatching(item(name, id) as CFDictionary, nil) == errSecSuccess : memory[name + "/" + id] != nil
    }
    func read(_ id: String, of name: String) -> String? {
        guard keychain else { return memory[name + "/" + id] }
        var query = item(name, id), found: CFTypeRef?
        query[kSecReturnData] = true
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    func save(_ key: String, _ id: String, of name: String) throws {
        guard keychain else { memory[name + "/" + id] = key; return }
        SecItemDelete(item(name, id) as CFDictionary)
        var query = item(name, id)
        query[kSecValueData] = Data(key.utf8)
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw ClientError("钥匙串没有保存成功（\(status)）。") }
    }
    func removeAll(of name: String) {
        memory = memory.filter { !$0.key.hasPrefix(name + "/") }
        guard keychain else { return }
        // One call removes one item on macOS.
        for _ in 0..<50 where SecItemDelete(item(name) as CFDictionary) == errSecSuccess {}
    }
}

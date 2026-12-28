import Foundation
import Observation
import MyteamCore

/// The machines' cards from the project folder, and the passwords that belong to them.
@MainActor @Observable package final class DeviceStore {
    private let sourceDatabase: TeamDatabase?

    package init(database: TeamDatabase? = nil) {
        sourceDatabase = database
    }

    package func refresh(project: String?, real: Bool) async {
        await refresh(real ? sourceDatabase : nil, project: project, real: real && sourceDatabase != nil)
    }

    /// Device approvals whose connection check is running now.
    package var checking: Set<UUID> = []
    package private(set) var cards: [DeviceCard] = []
    package private(set) var items: [Credential] = []
    /// Where each password belongs, worked out once per change.
    package private(set) var placed: [String: [Credential]] = [:]
    package private(set) var loose: [Credential] = []
    package private(set) var busy = false
    package private(set) var needsCode = false
    package private(set) var started = false
    package var message: String?
    private var key: VaultKey?
    @ObservationIgnored private var database: TeamDatabase?
    @ObservationIgnored private var real = false
    package private(set) var project: URL?

    @ObservationIgnored private var revision = 0
    package private(set) var loading = false
    private var usage: [String: Int] = [:]

    private func apply(_ snapshot: DeviceSnapshot) {
        (items, started, cards, placed, loose) = (snapshot.items, snapshot.started, snapshot.cards, snapshot.placed, snapshot.loose)
        usage = snapshot.usage
        if snapshot.missingKey && key == nil && !needsCode {
            needsCode = true
            message = "密码已经带过来了，输入恢复码就能打开。"
        }
    }

    package func refreshPreview(_ database: TeamDatabase, project: String?) async {
        guard sourceDatabase == nil else { return }
        await refresh(database, project: project, real: false)
    }

    private func refresh(_ database: TeamDatabase?, project path: String?, real: Bool) async {
        revision += 1
        let token = revision
        let folder = path.map { URL(fileURLWithPath: $0) }
        if self.database !== database || self.real != real {
            key = nil
            needsCode = false
            started = false
            message = nil
        }
        if folder != project || self.database !== database || self.real != real {
            cards = []; placed = [:]; items = []; loose = []; usage = [:]
        }
        let checkKey = real && key == nil && !needsCode
        self.database = database
        self.real = real
        project = folder
        loading = true
        defer { if revision == token { loading = false } }
        do {
            let value = try await Task.detached(priority: .userInitiated) {
                try DeviceSnapshot(database, folder: folder, checkKey: checkKey)
            }.value
            guard !Task.isCancelled, revision == token else { return }
            apply(value)
        } catch {
            if !Task.isCancelled && revision == token { message = "设备资料读取失败：\(error.localizedDescription)" }
        }
    }

    // An explicit edit supersedes a pending page refresh.
    private func load(_ database: TeamDatabase?, project: String?, real: Bool) {
        revision += 1
        loading = false
        self.database = database
        self.real = real
        self.project = project.map { URL(fileURLWithPath: $0) }
        do { apply(try DeviceSnapshot(database, folder: self.project, checkKey: real && key == nil && !needsCode)) }
        catch { message = "设备资料读取失败：\(error.localizedDescription)" }
    }
    private func reload() { load(database, project: project?.path, real: real) }

    /// How many entries share this value. One leaked password then opens all of them.
    package func shared(_ item: Credential) -> Int { item.kind == .password ? usage[item.mark, default: 0] : 1 }

    /// The key from the keychain, or a new one when there has never been a vault.
    private func unlock() async throws -> VaultKey {
        if let key { return key }
        guard real, let database else { throw ClientError("这里只能用正式的团队数据。") }
        let stored = try await Task.detached { try VaultKeys.read() }.value
        guard self.database === database, real else { throw CancellationError() }
        if try database.hasVault {
            if let stored, try database.vaultFits(stored) == true { key = stored; return stored }
            guard let earlier = VaultKeys.older({ (try? database.vaultFits($0)) == true }) else { needsCode = true; throw ClientError("这台电脑上没有打开密码的钥匙，请输入恢复码。") }
            try await Task.detached { try VaultKeys.replace(with: earlier) }.value
            guard self.database === database, real else { throw CancellationError() }
            key = earlier
            return earlier
        }
        let fresh = stored ?? VaultKey()
        // In the keychain first: nothing may be sealed with a key that is not kept.
        if stored == nil { try VaultKeys.save(fresh) }
        try database.startVault(fresh)
        (key, started) = (fresh, true)
        return fresh
    }

    private func attempt(_ work: () async throws -> Void) async {
        message = nil
        do { try await work() } catch { message = error.localizedDescription }
    }

    package func collect() async {
        guard real, !busy else { return }
        busy = true
        defer { busy = false }
        await attempt {
            guard let database, let project else { throw ClientError("请先给平台运维的员工绑定项目文件夹，卡片要存在那里。") }
            let key = try await unlock()
            let (findings, hosts) = await Task.detached(priority: .utility) { SessionCatalog().credentials() }.value
            guard self.database === database, self.project == project, real else { return }
            let added = try database.collect(findings, key)
            let made = try DeviceCard.create(in: project, hosts: hosts, items: try database.credentials())
            reload()
            message = added + made == 0 ? "没有新的设备或密码。" : "新增 \(made) 张设备卡片、\(added) 项密码和钥匙。"
        }
    }

    /// Resolve only the user-selected row, rechecking after a possible Keychain dialog.
    package func password(for request: DeviceRequest, selected: Credential) async throws -> String {
        guard let database, request.matches(selected) else { throw ClientError("账号或设备不匹配。") }
        let key = try await unlock()
        guard self.database === database, try database.credentials().contains(selected) else {
            throw ClientError("密码记录已变更，请重新确认。")
        }
        let value = try database.secret(of: selected.id, key)
        guard !value.isEmpty, value.utf8.count <= 1022, !value.contains(where: { $0.isNewline || $0 == "\0" }) else {
            throw ClientError("这条记录不适用于 SSH 登录。")
        }
        return value
    }

    package func secret(of item: Credential) async -> String? {
        var text: String?
        await attempt { let key = try await unlock(); text = try database?.secret(of: item.id, key) }
        return text
    }
    package func secrets() async -> [UUID: String] {
        var all: [UUID: String] = [:]
        await attempt {
            let key = try await unlock()
            for item in items where item.kind != .key { all[item.id] = try database?.secret(of: item.id, key) }
        }
        return all
    }
    package func code() async -> String? {
        var text: String?
        await attempt { text = try await unlock().code }
        return text
    }
    package func enter(_ code: String) async -> Bool {
        guard real, let database else { return false }
        var fits = false
        await attempt {
            let entered = try VaultKey(code: code)
            guard try database.vaultFits(entered) == true else { throw ClientError("恢复码不对，请核对后重输。") }
            try await Task.detached { try VaultKeys.replace(with: entered) }.value
            guard self.database === database, real else { return }
            (key, needsCode, fits) = (entered, false, true)
        }
        return fits
    }

    package func change(_ item: Credential, _ edit: (inout Credential) -> Void) {
        var item = item
        edit(&item)
        do { try database?.update([item]) } catch { message = error.localizedDescription }
        reload()
    }

    package func add(_ value: String, kind: Credential.Kind, place: String, user: String) async -> Bool {
        var done = false
        await attempt {
            let key = try await unlock()
            let parts = place.trimmingCharacters(in: .whitespaces).lowercased().split(separator: ":").map(String.init)
            let finding = Finding(kind, value, host: parts.first ?? "", port: parts.count == 2 ? parts[1] : "", user: user.trimmingCharacters(in: .whitespaces), source: .init(talk: nil, title: "手动添加", date: Date()))
            try database?.collect([finding], key, state: .kept)
            reload()
            done = true
        }
        return done
    }

    /// Reads the file again first, so that what the member wrote meanwhile stays.
    package func save(_ card: DeviceCard, _ changes: [(String, String)]) {
        do {
            var now = DeviceCard(file: card.file, text: try String(contentsOf: card.file, encoding: .utf8))
            for (name, value) in changes where now[name] != value { now = DeviceCard(file: card.file, text: now.setting(name, value)) }
            guard !now.exposed else { throw ClientError("卡片里不能写密码，请用「添加密码」。") }
            try Data(now.text.utf8).write(to: card.file, options: .atomic)
        } catch { message = error.localizedDescription }
        reload()
    }

    /// Only for picture checks on a copy.
    package func example(_ database: TeamDatabase, project: URL, hosts: [KnownHost], findings: [Finding]) throws {
        guard sourceDatabase == nil else { throw ClientError("设备预览需要独立的数据库。") }
        let sample = VaultKey()
        if try !database.hasVault { try database.startVault(sample) }
        key = sample
        try database.collect(findings, sample)
        try DeviceCard.create(in: project, hosts: hosts, items: try database.credentials())
        load(database, project: project.path, real: false)
    }
}

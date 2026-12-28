import Foundation
import Security

/// Only the local, signed Cage runtime. No host Claude installation or account fallback.
public struct CageRuntime: Sendable {
    public enum Step: Equatable, Sendable {
        case install, open, configure, unlock, network, start, waiting, verify, login, connected, blocked
    }
    public struct State: Sendable {
        package static let offlineLabel = "网络未就绪"
        package var loginLabel: String {
            switch step {
            case .connected: "已登录"
            case .login: "未登录"
            case .waiting, .verify: "未确认"
            case .network where unlocked && guest: Self.offlineLabel
            case .unlock: "请解锁 Cage"
            case .open: "请打开 Cage"
            case .start: "请启动虚拟机"
            case .configure: "请配置 Cage"
            default: "请检查 Cage"
            }
        }

        public let step: Step
        public let message: String
        public let version: String
        public let virtualization: Bool
        public let unlocked: Bool
        public let guest: Bool
        public let online: Bool
        func updating(_ next: Step, _ detail: String) -> State {
            State(step: next, message: detail, version: version, virtualization: virtualization,
                  unlocked: unlocked, guest: guest, online: online)
        }
        public static let missing = State(step: .install, message: "请安装开发者签名的 Cage 完整版。", version: "",
                                          virtualization: false, unlocked: false, guest: false, online: false)
    }

    public let app: URL
    var cli: URL { app.appendingPathComponent("Contents/Resources/cage") }

    public static func locate() -> Self? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let locations = [URL(fileURLWithPath: "/Applications/Cage.app"),
                         home.appendingPathComponent("Applications/Cage.app"),
                         URL.applicationSupportDirectory.appendingPathComponent("Myteam/Tools/Cage.app")]
        return locations.first(where: { FileManager.default.fileExists(atPath: $0.path) }).map(Self.init)
    }

    // Pin the publisher and the two identifiers. Do not resolve "cage" on PATH.
    private func checkSignature(_ url: URL, id: String) throws {
        var req: SecRequirement?, code: SecStaticCode?
        let rule = "identifier \"\(id)\" and anchor apple generic and certificate leaf[subject.OU] = \"WBR2J2NFHN\""
        guard SecRequirementCreateWithString(rule as CFString, [], &req) == errSecSuccess,
              let req, SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, [], req) == errSecSuccess else {
            throw ClientError("无法验证 Cage 开发者签名。已停止，请检查安装来源。")
        }
    }

    public func verifiedApp() async throws -> URL {
        try checkSignature(app, id: "io.github.lee-xeo.claude-cage")
        try checkSignature(cli, id: "cage")
        return app
    }

    private struct Envelope<Body: Decodable>: Decodable {
        let `protocol`: Int
        let status, version: String
        let data: Body
    }
    private struct Features: Decodable {
        struct Operation: Decodable { let name: String }
        let operations: [Operation]
        let commands: [String]
    }
    private struct Report: Decodable {
        struct Check: Decodable { let code, status: String }
        struct Guest: Decodable {
            struct Safety: Decodable {
                struct Gate: Decodable { let mode: String }
                let gate: Gate?
            }
            let projects: [String]?
            let vm_running, ready, network_open, network_paused: Bool?
            let local_vm_storage, storage_missing: Bool?
            let safety: Safety?
        }
        let checks: [Check]
        let environment: Guest?
    }

    package static func interpret(capabilities: Data, doctor: Data) throws -> State {
        let json = JSONDecoder()
        guard let features = try? json.decode(Envelope<Features>.self, from: capabilities),
              let report = try? json.decode(Envelope<Report>.self, from: doctor),
              features.protocol == 1, report.protocol == 1,
              features.status == "completed", report.status == "completed",
              features.version == report.version, features.data.commands.contains("doctor"),
              Set(features.data.operations.map(\.name)).isSuperset(of: ["status", "account.status", "environment.start"]) else {
            throw ClientError("Cage 版本或接口不兼容，请检查完整版的更新。")
        }
        let checks = report.data.checks
        let good = Set(checks.filter { $0.status == "ok" }.map(\.code))
        let issues = Set(checks.filter { $0.status != "ok" }.map(\.code))
        let env = report.data.environment
        let vm = env?.local_vm_storage == true && env?.vm_running == true && env?.ready == true
        let online = vm && env?.network_open == true && env?.network_paused != true
            && env?.safety?.gate?.mode == "open" && good.contains("environment_ready") && good.contains("proxy_running")
        let base = State(step: .blocked, message: "环境未就绪，请在 Cage 检查配置。", version: report.version,
                         virtualization: good.contains("host_virtualization_ready"),
                         unlocked: good.contains("account_unlocked"), guest: vm, online: online)
        if !base.virtualization { return base.updating(.blocked, "未确认本机虚拟化可用，请在 Cage 检查系统要求。") }
        if issues.contains("private_file_permissions") || issues.contains("config_invalid") {
            return base.updating(.blocked, "本地配置或文件权限异常，请先在 Cage 修复。")
        }
        if issues.contains("config_missing") || issues.contains("account_missing") {
            return base.updating(.configure, "先在 Cage 创建本机账户，用于解锁这个环境。此步无需登录 Claude。")
        }
        if issues.contains("service_unavailable") { return base.updating(.open, "Cage 后台服务未连接，请打开本机工作台。") }
        if issues.contains("account_locked") { return base.updating(.unlock, "请在 Cage 解锁本机账户。") }
        guard base.unlocked, good.contains("config_valid") else { return base }
        guard env?.local_vm_storage == true, env?.storage_missing == false else {
            return base.updating(.blocked, "未确认本机虚拟机存储可用，请在 Cage 中检查。")
        }
        if issues.contains("job_running") || issues.contains("network_checking") {
            return base.updating(.waiting, "Cage 正在准备环境或检查网络，请稍候。")
        }
        if issues.contains("network_paused") || env?.network_paused == true {
            return base.updating(.network, "网络已暂停。请在 Cage 确认是否恢复连接。")
        }
        if issues.contains("proxy_stopped") {
            return base.updating(.network, "代理服务未运行，请在 Cage 中检查网络并完成设置。")
        }
        if issues.contains(where: { $0.hasPrefix("proxy_") || $0.hasPrefix("network_") }) {
            return base.updating(.network, "请在 Cage 配置网络并通过出口检查。不会改用本机直连。")
        }
        if issues == ["environment_not_ready"], good.contains("proxy_running") {
            return base.updating(.start, "代理服务已启动，可以启动本机虚拟机。")
        }
        guard issues.isEmpty, online else { return base }
        return base.updating(.verify, "虚拟机与网络已就绪，待验证环境内的 Claude Code。")
    }

    package static func initialization(_ data: Data, state: State) -> State {
        struct Setup: Decodable { let required, prepared: Bool }
        guard state.step == .start else { return state }
        guard let setup = try? JSONDecoder().decode(Envelope<Setup>.self, from: data),
              setup.protocol == 1, setup.status == "completed", setup.version == state.version else {
            return state.updating(.blocked, "无法确认虚拟机安装状态，请在 Cage 中检查。")
        }
        if setup.data.required || !setup.data.prepared {
            return state.updating(.configure, "请在 Cage 首次设置中完成 Debian 安装，返回后点「重新检查」。")
        }
        return state
    }

    package static func authorization(_ data: Data, exit: Int32, state: State) -> State {
        struct Auth: Decodable { let loggedIn: Bool }
        guard state.step == .verify, state.online, state.unlocked else { return state }
        guard let auth = try? JSONDecoder().decode(Auth.self, from: data) else {
            return state.updating(.verify, "无法确认 Claude Code 登录状态，请在 Cage 检查。")
        }
        if auth.loggedIn && exit == 0 { return state.updating(.connected, "已验证虚拟环境内的 Claude Code 登录。") }
        if !auth.loggedIn && (exit == 1 || exit == 0) {
            return state.updating(.login, "请在 Cage 浏览器完成 Claude 授权。")
        }
        return state.updating(.verify, "Claude Code 登录检查未成功，请重新检查。")
    }

    public func inspect() async throws -> State {
        _ = try await verifiedApp()
        let features = try await run(.capabilities)
        let doctor = try await run(.doctor)
        let state = try Self.interpret(capabilities: features.data, doctor: doctor.data)
        if state.step == .start {
            let setup = try await run(.initialization)
            return Self.initialization(setup.data, state: state)
        }
        guard state.step == .verify else { return state }
        let reply = try await run(.auth)
        return Self.authorization(reply.data, exit: reply.exit, state: state)
    }

    public func advance(_ step: Step) async throws -> State {
        let live = try await inspect()
        guard live.step == step else { return live }
        switch step {
        case .login: _ = try await run(.login)
        case .start: _ = try await run(.start)
        default: return live
        }
        return try await inspect()
    }

    package enum Command: Equatable {
        case history(String, [String])
        case capabilities, doctor, initialization, auth, login, start, roster, quotas, refreshQuota
        package var args: [String] {
            switch self {
            case let .history(pin, roots): ["run","--workdir",roots[0],"/usr/bin/python3","-I","-c",CageHistory.reader,pin] + roots
            case .capabilities: ["agent","capabilities"]
            case .doctor: ["agent","doctor"]
            case .initialization: ["agent","call","initialization.status"]
            case .auth: ["claude","auth","status"]
            case .roster: ["account", "list"]
            case .quotas: ["agent", "call", "claude-accounts.get"]
            case .refreshQuota: ["agent", "call", "claude-accounts.change", "--input", "refresh.json"]
            case .login: ["login"]
            case .start: ["start"]
            }
        }
    }

    package static var environment: [String: String] {
        let allowed = ["HOME","USER","LOGNAME","TMPDIR","LANG","LC_ALL","SHELL"]
        var result = ProcessInfo.processInfo.environment.filter { allowed.contains($0.key) }
        result["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        return result
    }

    /// Keep existing mounts. Unmounted grants use the empty chat mount plus the Mac file bridge.
    func workingDirectory(root: URL, write: Bool, viaBridge: Bool = false) async throws -> URL {
        let state = try await inspect()
        guard state.step == .connected else { throw ClientError("Cage · " + state.message) }
        let folder: URL
        if write {
            let snapshot = try await run(.doctor)
            let report = try JSONDecoder().decode(Envelope<Report>.self, from: snapshot.data)
            if report.data.environment?.projects?.contains(root.path) == true, Self.isCheckout(root) {
                folder = root
            } else if viaBridge {
                folder = try Self.chatDirectory()
            } else {
                throw ClientError("请在「AI 状态 → 连接设置」授权此 Mac 项目，之后所有员工共用。")
            }
        } else {
            folder = try Self.chatDirectory()
        }
        try checkSignature(cli, id: "cage")
        try Task.checkCancellation()
        return folder
    }

    // The CLI shares its cwd automatically. Model discovery is only allowed on
    // a canonical, already shared directory. Prefer the empty chat mount.
    func catalogDirectory() async throws -> URL? {
        _ = try await verifiedApp()
        let features = try await run(.capabilities)
        let doctor = try await run(.doctor)
        let state = try Self.interpret(capabilities: features.data, doctor: doctor.data)
        let report = try JSONDecoder().decode(Envelope<Report>.self, from: doctor.data)
        guard state.step == .verify else { throw ClientError("Cage · " + state.message) }
        let shared = report.data.environment?.projects ?? []
        if shared.contains(Self.chatURL.path) { return try Self.chatDirectory() }
        return shared.lazy.filter { $0.hasPrefix("/") }.map { URL(fileURLWithPath: $0) }
            .first { $0.resolvingSymlinksInPath().path == $0.path && Self.isCheckout($0) }
    }

    public static func isCheckout(_ root: URL) -> Bool {
        let git = root.appendingPathComponent(".git")
        return EmployeeAccess.canGrant(in: root.path) && git.resolvingSymlinksInPath().path == git.path &&
            (try? git.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    // Cage persists the working directory as a shared project. Keep just one empty
    // mount for chat, with file tools disabled and separate Claude session IDs.
    static var chatURL: URL {
        URL.applicationSupportDirectory.resolvingSymlinksInPath().appendingPathComponent("Myteam Cage Chat", isDirectory: true)
    }

    package static func chatDirectory() throws -> URL {
        let url = chatURL
        let fm = FileManager.default
        try fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard url.resolvingSymlinksInPath().path == url.path,
              try fm.contentsOfDirectory(atPath: url.path).isEmpty else {
            throw ClientError("Cage 专用聊天目录异常或含文件，已停止共享。")
        }
        return url
    }

    // No shell, prompt, project path, passwords or host login environment. Never
    // log raw doctor/auth output (it can include proxy details and account data).
    private func run(_ command: Command, accountID: String? = nil) async throws -> (data: Data, exit: Int32) {
        try Task.checkCancellation()
        try checkSignature(cli, id: "cage")
        let process = Process()
        process.executableURL = cli
        process.arguments = command.args
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("Myteam-Cage-\(UUID())")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: scratch) }
        if command == .refreshQuota {
            guard let accountID, !accountID.isEmpty else { throw ClientError("请先选择 Cage 账号") }
            try JSONEncoder().encode(["action": "refresh", "id": accountID])
                .write(to: scratch.appendingPathComponent("refresh.json"), options: .withoutOverwriting)
        }
        process.currentDirectoryURL = scratch
        process.environment = Self.environment
        let output = Pipe()
        let interactive = command == .login || command == .start
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        if interactive { process.standardOutput = FileHandle.nullDevice }
        else { process.standardOutput = output }
        do { try process.run() } catch { throw ClientError("无法运行 Cage，请检查安装。") }
        let reader = Task.detached(priority: .utility) {
            guard !interactive else { return Data() }
            var result = Data()
            while let chunk = try output.fileHandleForReading.read(upToCount: 65536), !chunk.isEmpty {
                guard result.count + chunk.count <= 4_194_304 else {
                    try? output.fileHandleForReading.close()
                    throw ClientError("Cage 状态响应过大，未读取。")
                }
                result.append(chunk)
            }
            return result
        }
        defer { if process.isRunning { process.terminate() } }
        let deadline = ContinuousClock.now.advanced(by: .seconds(interactive ? 600 : (command == .refreshQuota ? 28 : 20)))
        while process.isRunning {
            try await Task.sleep(for: .milliseconds(100))
            guard ContinuousClock.now < deadline else { throw ClientError("等待超时，请在 Cage 核对当前状态。") }
        }
        try Task.checkCancellation()
        let data = try await reader.value
        guard process.terminationStatus == 0 || command == .auth else {
            throw ClientError(interactive ? "操作未完成，请回到 Cage 检查授权或启动进度。" : "无法读取 Cage 状态，请打开 Cage 后重试。")
        }
        return (data,process.terminationStatus)
    }
}

extension CageRuntime {
    /// A panel snapshot has no account tokens. Decode only quota fields, never retain raw replies.
    struct QuotaPanel: Decodable {
        struct Account: Decodable {
            let number: Int
            let id, status: String
            let enabled: Bool
            let codeUnlinked, usageChecking: Bool?
            let usageStatus: String?
            let quota: Windows?
        }
        struct Windows: Decodable {
            let fiveHour, sevenDay: Window?
            let observedAt: Double?
        }
        struct Window: Decodable {
            let usedPercentage, resetsAt: Double
            let observedAt: Double?
        }
        let accounts: [Account]
    }

    package static func quotaSnapshot(_ data: Data, roster: String, now: Date = Date()) throws -> (id: String, checking: Bool, report: PlanQuota?) {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let reply = try decoder.decode(Envelope<QuotaPanel>.self, from: data)
        guard reply.protocol == 1, reply.status == "completed" else { throw ClientError("Cage 额度接口不可用") }
        let pins = roster.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 3, fields[0].hasPrefix("#"), fields.last == "[CLI]" else { return nil }
            return String(fields[1])
        }
        let ready = reply.data.accounts.filter { $0.status == "ready" && $0.codeUnlinked != true }
        let active = pins.isEmpty ? (ready.count == 1 ? ready : ready.filter(\.enabled)) : ready.filter { pins.contains($0.id) }
        guard active.count == 1, let account = active.first, !account.id.isEmpty else {
            throw ClientError("请在 Cage 确认当前 CLI 使用的账号")
        }
        let quota = account.quota
        var stamp = now
        var meters: [PlanQuota.Meter] = []
        for (name, window) in [("5 小时", quota?.fiveHour), ("每周", quota?.sevenDay)] {
            guard let window, (0...100).contains(window.usedPercentage),
                  window.resetsAt > now.timeIntervalSince1970,
                  let checked = window.observedAt ?? quota?.observedAt, checked > 0,
                  checked <= now.timeIntervalSince1970 + 60, checked < window.resetsAt else { continue }
            stamp = min(stamp, Date(timeIntervalSince1970: checked))
            meters.append(.init(name: name, used: window.usedPercentage, reset: Date(timeIntervalSince1970: window.resetsAt)))
        }
        let report = meters.isEmpty ? nil : PlanQuota(meters: meters, observed: stamp,
            detail: "账号 #\(account.number)", cached: account.usageStatus != "reported")
        return (account.id, account.usageChecking == true, report)
    }

    package static func needsQuotaRefresh(_ report: PlanQuota?, force: Bool, now: Date = Date()) -> Bool {
        force || report?.outdated(at: now) != false
    }

    package func planQuota(refresh: Bool, localOnly: Bool = false) async throws -> PlanQuota {
        _ = try await verifiedApp()
        let roster = String(decoding: try await run(.roster).data, as: UTF8.self)
        let snapshot = try Self.quotaSnapshot(try await run(.quotas).data, roster: roster)
        if localOnly {
            guard var report = snapshot.report else { throw ClientError("Cage 暂无有效的本地额度记录。") }
            report.cached = true
            return report
        }
        // Opening the panel only requests a new reading for a missing or stale snapshot.
        if Self.needsQuotaRefresh(snapshot.report, force: refresh) {
            let updated: (id: String, checking: Bool, report: PlanQuota?)
            do {
                var result = snapshot
                if !snapshot.checking {
                    let reply = try await run(.refreshQuota, accountID: snapshot.id)
                    result = try Self.quotaSnapshot(reply.data, roster: roster)
                }
                // Some versions acknowledge the refresh before the panel has updated.
                if result.id == snapshot.id && (result.checking || result.report?.outdated(at: Date()) != false) {
                    try await Task.sleep(for: .seconds(2))
                    result = try Self.quotaSnapshot(try await run(.quotas).data, roster: roster)
                }
                updated = result
            } catch {
                try Task.checkCancellation()
                if var report = snapshot.report { report.cached = true; return report }
                throw ClientError("Cage 额度刷新失败，请检查 Cage 网络或稍后重试。")
            }
            guard updated.id == snapshot.id else { throw ClientError("Cage 账号已变化，请重新检查。") }
            guard var report = updated.report else { throw ClientError("Cage 暂无有效额度，请稍后重新检查。") }
            if updated.checking || (refresh && report.observed <= (snapshot.report?.observed ?? .distantPast)) {
                report.cached = true
            }
            return report
        }
        guard let report = snapshot.report else { throw ClientError("Cage 暂无有效额度，请点「重新检查」") }
        return report
    }
}

extension CageRuntime {
    package func importRoots() async throws -> Set<String> {
        _ = try await verifiedApp()
        let data = try await run(.doctor).data
        let report = try JSONDecoder().decode(Envelope<Report>.self, from: data)
        guard report.protocol == 1, report.status == "completed",
              let environment = report.data.environment, environment.vm_running == true, environment.ready == true else {
            throw ClientError("Cage 未就绪，启动并解锁后可重新导入。")
        }
        return Set((environment.projects ?? []).filter(MacProjectFiles.validRoot))
    }

    package func importHistory(_ roots: Set<String>) async throws -> Data {
        let paths = try await importRoots().intersection(roots).sorted()
        guard !paths.isEmpty, paths.count == roots.count else { throw ClientError("Cage 共享目录已变化，请重新扫描。") }
        let roster = try await run(.roster).data
        let pins = String(decoding: roster, as: UTF8.self).split(whereSeparator: \.isNewline).compactMap { line -> String? in
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 3, fields[0].hasPrefix("#"), fields.last == "[CLI]" else { return nil }
            return String(fields[1])
        }
        guard pins.count == 1, pins[0].wholeMatch(of: /[A-Za-z0-9_-]+/) != nil else {
            throw ClientError("请在 Cage 选择一个 Claude Code CLI 账号，再重新导入。")
        }
        return try await run(.history(pins[0], paths)).data
    }
}

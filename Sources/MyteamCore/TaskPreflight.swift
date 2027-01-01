import Foundation

/// Checked before a task goes out: what the work needs (files, the web, a machine) against what the member's tool
/// can do in its current mode. A gap is settled once before the start, never by a question halfway through.
public struct TaskPreflight: Equatable, Sendable {
    public enum Need: String, CaseIterable, Sendable {
        case write = "改文件", web = "联网查资料", download = "下载或读网页原文", device = "连远程设备"
    }

    public let needs: [Need]
    /// What this tool cannot do now.
    public let gaps: [Need]
    /// The project write grant closes every gap. Offered once, before the start.
    public let grantCloses: Bool
    public let member: String
    public let engine: Engine

    static var writeWords: Regex<Substring> { #/(?i)修改|改代码|改一下|改成|直接改|帮我改|实现|修复|修一下|修掉|新增|新建|创建|写入|写到|保存到|存到|下载到|重构|删掉|删除文件|落地|编译|跑测试|build|fix|implement|refactor/# }
    static var webWords: Regex<Substring> { #/(?i)github|gitlab|arxiv|huggingface|https?://|www\.|论文|联网|网上|网页|官网|搜索|搜一下|搜搜|检索|最新|release|新闻|公开资料/# }
    static var downloadWords: Regex<Substring> { #/(?i)下载|clone|克隆|wget|curl|pip install|拉取|releases|tags|原文|github\.com/# }

    public static func needs(_ task: String, brief: DeviceBrief) -> [Need] {
        var found: [Need] = []
        if task.contains(writeWords) { found.append(.write) }
        if task.contains(webWords) || task.contains(downloadWords) { found.append(.web) }
        if task.contains(downloadWords) { found.append(.download) }
        if !brief.isEmpty || task.contains(#/(?i)\bssh\b|nvidia-smi/#) { found.append(.device) }
        return found
    }

    /// Can this tool, in this mode, do it? Codex and Claude search the web in any mode but run no network commands;
    /// Cursor's Ask mode has no shell and could not read GitHub; Cursor with write access runs a shell without a sandbox.
    public static func can(_ need: Need, engine: Engine, access: EmployeeAccess, brief: DeviceBrief, deviceCheck: Bool) -> Bool {
        let write = access == .workspaceWrite
        switch need {
        case .write: return write
        case .web: return engine != .cursor || write
        case .download: return engine == .cursor && write
        case .device:
            let shell = engine == .cursor && write
            return !brief.entries.isEmpty && brief.entries.allSatisfy { ($0.keyLogin && shell) || ($0.password && deviceCheck && !$0.user.isEmpty) }
        }
    }

    public init(task: String, member: String, engine: Engine, access: EmployeeAccess, canGrant: Bool,
                brief: DeviceBrief, deviceCheck: Bool, macSSH: Bool = false) {
        let needs = Self.needs(task, brief: brief)
        // Work explicitly targeting SSH does not require local project write access.
        // A mixed request that also names the Mac still needs its local checks.
        let remote = macSSH && needs.contains(.device) &&
            !task.contains(#/(?i)本机|本地|\bmac\b|当前项目|/Users//#)
        let localNeeds = remote ? [] : needs.filter { !(macSSH && $0 == .device) }
        let gaps = localNeeds.filter { !Self.can($0, engine: engine, access: access, brief: brief, deviceCheck: deviceCheck) }
        let afterGrant = localNeeds.filter { !Self.can($0, engine: engine, access: .workspaceWrite, brief: brief, deviceCheck: deviceCheck) }
        (self.needs, self.gaps, self.member, self.engine) = (needs, gaps, member, engine)
        grantCloses = access == .readOnly && canGrant && !gaps.isEmpty && afterGrant.count < gaps.count
    }

    /// One clear prompt before the start, or nil when nothing waits on the owner.
    public var prompt: String? {
        guard grantCloses else { return nil }
        let what = gaps.map(\.rawValue).joined(separator: "、")
        let mode = engine == .cursor ? "只读（Ask）模式" : "只读模式"
        return "这件事要\(what)，\(member)现在是\(mode)。允许后\(member)可在本项目读写" + (engine == .cursor ? "，Cursor 改用 Agent 模式。" : "。")
    }

    /// Told to the member: what was settled before the start, so it does not stop halfway to ask.
    public var note: String {
        guard !gaps.isEmpty else { return "" }
        let what = gaps.map(\.rawValue).joined(separator: "、")
        return "【开工前检查】这次任务需要\(what)，你当前的工具和权限做不到，用户在派单前已经知道。先完成能做的部分，在结论里列出缺口和用户可以怎么补（例如要哪份文件、哪个链接），不要中途停下来问权限或模式。\n"
    }
}

public extension Workspace {
    /// The owner said yes before the start: this member may write in its own project from now on.
    @discardableResult mutating func grantWrite(for role: Role) -> Bool {
        guard live, var state = roles[role], state.current == nil, state.grantWrite() else { return false }
        roles[role] = state
        return true
    }

    /// The machines' cards, kept in the device keeper's project.
    var deviceFolder: URL? {
        deviceKeeper.flatMap { roles[$0]?.directory }.map { URL(fileURLWithPath: $0) }
    }

    /// Everything known before a task goes to `role` with the tool and access it will run with.
    func preflight(_ task: Assignment, seat: RoleState, credentials: [Credential]) -> (TaskPreflight, DeviceBrief) {
        let cards = deviceFolder.map(DeviceCard.cached) ?? []
        let brief = DeviceBrief.make(task: task.instruction, cards: cards, credentials: credentials)
        let deviceCheck = task.role.department == .engineering && task.readOnly != true && task.branch == nil
        return (TaskPreflight(task: task.instruction, member: task.role.title, engine: seat.engine, access: seat.access,
                              canGrant: EmployeeAccess.canGrant(in: seat.directory), brief: brief, deviceCheck: deviceCheck,
                              macSSH: usesMacSSH(task, seat: seat)), brief)
    }

    func usesMacSSH(_ task: Assignment, seat: RoleState) -> Bool {
        guard live, task.readOnly != true, let directory = seat.directory else { return false }
        return MacSSH.enabled(directory)
    }
}

public extension DeviceCard {
    /// The cards as last read, for checks that run while the owner types. Read again after a few seconds or a change.
    static func cached(_ project: URL) -> [DeviceCard] { CardCache.shared.cards(project) }
}

private final class CardCache: @unchecked Sendable {
    static let shared = CardCache()
    private let lock = NSLock()
    private var kept: [String: (read: Date, changed: Date?, cards: [DeviceCard])] = [:]

    func cards(_ project: URL) -> [DeviceCard] {
        let folder = project.appendingPathComponent(DeviceCard.folder).path
        let changed = (try? FileManager.default.attributesOfItem(atPath: folder))?[.modificationDate] as? Date
        lock.lock()
        if let hit = kept[folder], hit.changed == changed, Date().timeIntervalSince(hit.read) < 5 { lock.unlock(); return hit.cards }
        lock.unlock()
        let cards = changed == nil ? [] : DeviceCard.load(project)
        lock.lock(); kept[folder] = (Date(), changed, cards); lock.unlock()
        return cards
    }
}

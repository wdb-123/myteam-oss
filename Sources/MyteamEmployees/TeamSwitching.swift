import Foundation
import MyteamCore

/// What the directory needs from the app to change the whole team. Kept
/// narrow on purpose: read the team, check a tool, commit, reset chat models.
@MainActor package protocol TeamHost: AnyObject {
    /// The team on screen (the demo team outside live mode).
    var team: Workspace { get }
    /// Whether members can be edited right now (live, unlocked, no plan open).
    var canChangeTeam: Bool { get }
    /// Why this tool cannot be used now, in a few words. nil when it can.
    func toolProblem(_ engine: Engine) -> String?
    /// Stages one change to the archive and saves it, or throws and changes nothing.
    func commitTeam<T>(_ change: (inout Archive) throws -> T) throws -> T
    /// A member's tool changed: forget the model picked for them in chat.
    func resetChatModels(for role: Role)
}

extension EmployeeDirectory {
    /// Why the whole team cannot move to this tool now, in a few words. nil when it can.
    package func teamSwitchRefusal(_ engine: Engine, modelID: String? = nil) -> String? {
        guard let host, host.canChangeTeam else { return "暂时不能修改员工" }
        if let problem = host.toolProblem(engine) { return problem }
        let team = host.team
        guard !team.active.isEmpty else { return "暂无在岗员工" }
        let choice = ModelChoice(engine: engine, id: modelID)
        return team.active.contains { team.roles[$0]?.nextModel != choice } ? nil : "已全员在用"
    }

    @discardableResult package func switchTeam(to engine: Engine, modelID: String? = nil) -> String {
        do { return try applyTeamModel(ModelChoice(engine: engine, id: modelID)) }
        catch { return "没有切换：\(engine.displayName) \(error.localizedDescription)。" }
    }

    @discardableResult package func applyTeamModel(_ choice: ModelChoice) throws -> String {
        if let refusal = teamSwitchRefusal(choice.engine, modelID: choice.id) { throw ClientError(refusal) }
        guard let host else { throw ClientError("暂时不能修改员工") }
        let members = host.team.active
        let needsFolder = choice.engine == .claude && members.contains { host.team.roles[$0]?.directory == nil }
        let folder = needsFolder ? try CageRuntime.chatDirectory().path : nil
        let result = try host.commitTeam { archive in
            let update = archive.projects.switchTeam(to: choice.engine, chatDirectory: folder, modelID: choice.id, deferBusy: true)
            guard members.allSatisfy({ archive.projects.roles[$0]?.nextModel == choice }) else {
                throw ClientError("有员工无法切换，请在 Mac 检查项目设置")
            }
            return update
        }
        for role in members { host.resetChatModels(for: role) }
        if !result.previous.isEmpty { lastTeamSwitch = EngineAssignment.combine(lastTeamSwitch, result.previous) }
        return "\(members.count) 位员工已设为 \(choice.label)" +
            (result.busy.isEmpty ? "" : "，其中 \(result.busy.count) 位将在当前任务结束后生效")
    }

    @discardableResult package func restoreTeam() -> String {
        guard let host, host.canChangeTeam, let previous = lastTeamSwitch else { return "没有可恢复的切换。" }
        let result: TeamSwitch
        do { result = try host.commitTeam { $0.projects.restoreTeam(previous) } }
        catch { return error.localizedDescription }
        for role in result.switched { host.resetChatModels(for: role) }
        lastTeamSwitch = result.previous.isEmpty ? nil : result.previous
        var text = "已恢复 \(result.switched.count) 位员工切换前的工具。"
        if !result.busy.isEmpty { text += "\(Self.names(result.busy)) 正在做任务，做完后可再点恢复。" }
        return text
    }

    /// Codex first, then Cursor, then Claude Code, for every on-duty member. Codex may be out of quota
    /// right now: that is exactly when the stand-ins take over, so its health is not a condition.
    package static let standardLineup: [Engine] = [.codex, .cursor, .claude]

    package var usesStandardLineup: Bool {
        guard let team = host?.team else { return true }
        let order = Self.standardLineup
        return team.active.allSatisfy { role in
            guard role != .secretary, let state = team.roles[role] else { return true }
            return state.engine == order[0] && state.backups.map(\.engine) == Array(order.dropFirst())
        }
    }

    @discardableResult package func applyStandardLineup() -> String {
        guard let host, host.canChangeTeam else { return "暂时不能修改员工。" }
        let order = Self.standardLineup
        let result: TeamSwitch
        do { result = try host.commitTeam { $0.projects.setTeamLineup(main: order[0], standIns: Array(order.dropFirst())) } }
        catch { return error.localizedDescription }
        for role in result.switched { host.resetChatModels(for: role) }
        if !result.previous.isEmpty { lastTeamSwitch = EngineAssignment.combine(lastTeamSwitch, result.previous) }
        var text = result.switched.isEmpty ? "没有员工需要调整。" : "已把 \(result.switched.count) 位员工设为 Codex 为主，额度用完时 Cursor、Claude Code 依次带着对话和项目记忆接手，权限不变。"
        if !result.busy.isEmpty { text += "\(Self.names(result.busy)) 正在做任务，没有调整。" }
        return text
    }

    /// Members still read-only in a project they are bound to. The panel offers one grant for all of them.
    package var readOnlyTeam: [Role] {
        guard let team = host?.team else { return [] }
        return team.active.filter { role in
            guard role != .secretary, let state = team.roles[role] else { return false }
            return state.current == nil && state.access == .readOnly && EmployeeAccess.byDefault(state.engine, in: state.directory) == .workspaceWrite
        }
    }

    @discardableResult package func grantTeamWrite() -> String {
        guard let host, host.canChangeTeam else { return "暂时不能修改员工。" }
        let changed: [Role]
        do { changed = try host.commitTeam { $0.projects.grantTeamWrite() } }
        catch { return error.localizedDescription }
        return changed.isEmpty ? "没有需要开放写权限的员工。" : "已允许 \(Self.names(changed)) 在各自绑定的项目里读写文件。"
    }

    private static func names(_ roles: [Role]) -> String {
        roles.prefix(3).map(\.title).joined(separator: "、") + (roles.count > 3 ? " 等 \(roles.count) 人" : "")
    }
}

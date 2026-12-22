import Foundation
import MyteamCore

extension DemoStore {
    /// Why the whole team cannot move to this tool now, in a few words. nil when it can.
    func teamSwitchRefusal(_ engine: Engine) -> String? {
        guard canEditTeam, plan == nil else { return "暂时不能修改员工" }
        let health = health(engine)
        guard health.usable else { return health.label }
        let idle = active.filter { $0 != .secretary && workspace.roles[$0]?.current == nil }
        return idle.contains { workspace.roles[$0]?.engine != engine } ? nil : "已全员在用"
    }

    /// Every on-duty member moves to the tool's default model. Members mid-task are skipped and named.
    @discardableResult func switchTeam(to engine: Engine) -> String {
        if let refusal = teamSwitchRefusal(engine) { return "没有切换：\(engine.displayName) \(refusal)。" }
        let cageFolder = engine == .claude ? try? CageRuntime.chatDirectory().path : nil
        let result: TeamSwitch
        do { result = try commit { $0.projects.switchTeam(to: engine, chatDirectory: cageFolder) } }
        catch { return error.localizedDescription }
        for role in result.switched { chat.resetModels(for: role) }
        if !result.previous.isEmpty { employees.lastTeamSwitch = EngineAssignment.combine(employees.lastTeamSwitch, result.previous) }
        var text = result.switched.isEmpty ? "没有员工需要切换。" : "已把 \(result.switched.count) 位员工换成 \(engine.displayName)，使用默认模型，原会话保留。"
        if !result.busy.isEmpty { text += "\(teamNames(result.busy)) 正在做任务，没有切换。" }
        return text
    }

    @discardableResult func restoreTeam() -> String {
        guard canEditTeam, plan == nil, let previous = employees.lastTeamSwitch else { return "没有可恢复的切换。" }
        let result: TeamSwitch
        do { result = try commit { $0.projects.restoreTeam(previous) } }
        catch { return error.localizedDescription }
        for role in result.switched { chat.resetModels(for: role) }
        employees.lastTeamSwitch = result.previous.isEmpty ? nil : result.previous
        var text = "已恢复 \(result.switched.count) 位员工切换前的工具。"
        if !result.busy.isEmpty { text += "\(teamNames(result.busy)) 正在做任务，做完后可再点恢复。" }
        return text
    }

    private func teamNames(_ roles: [Role]) -> String {
        roles.prefix(3).map(\.title).joined(separator: "、") + (roles.count > 3 ? " 等 \(roles.count) 人" : "")
    }
}

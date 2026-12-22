import MyteamRoutines
import Foundation
import MyteamCore

extension DemoStore {
    var skillWatch: Routine? { workspace.skillWatch(in: routines) }

    func requestSkillCheck(_ duty: String, manager: Role, work: Initiative.Work? = nil) throws -> String {
        guard canEditTeam else { throw ClientError("岗位或 HR 负责人已变更，请重新核对。") }
        let dispatched = try dispatchRuns { try $0.submitSkillCheck(duty, manager: manager, work: work) }
        guard dispatched else {
            return "该岗位已交给 \(manager.shortName) 复核。"
        }
        return "\(manager.shortName) 已收到\(duty)岗位复核任务。结果在群聊查看，启用新方法仍需你批准。"
    }

    func enableSkillWatch() {
        let people = active.filter { $0.duty == "HR" }
        guard live, !locked, people.count == 1, skillWatch == nil,
              let hr = people.first, workspace.roles[hr]?.directory != nil else { return }
        do {
            try saveRoutine(.skillWatch(for: hr))
            if let watch = skillWatch { perform(watch) }
        }
        catch { recordCapabilityError(error) }
    }
}

import Foundation
import MyteamCore

extension Workspace {
    package func skillWatch(in routines: [Routine]) -> Routine? {
        routines.first { item in
            guard let member = active.first(where: { $0.id == item.member }) else { return false }
            return reviewMethod(for: Assignment(role: member, instruction: item.task)) != nil
        }
    }
}

extension Archive {
    package mutating func submitSkillCheck(_ duty: String, manager: Role, work: Initiative.Work?) throws -> [Run]? {
        let workspace = projects
        let watch = workspace.skillWatch(in: business?.routines ?? [])
        guard live, manager == workspace.skillManager(watch: watch),
              let seat = workspace.roles[manager], workspace.active.contains(where: { $0.duty == duty }) else {
            throw ClientError("岗位或 HR 负责人已变更，请重新核对。")
        }
        let text = workspace.skillCheckRequest(duty, work: work)
        let jobs = seat.pending + [seat.current].compactMap { $0 }
        if jobs.contains(where: { $0.assignment.instruction == text }) { return nil }
        let index = workspace.events.count
        let runs = projects.submit(text, to: manager, automatic: true, web: false)
        guard projects.events.count > index, projects.events.last?.runs?.count == 1 else {
            throw ClientError("复核未能派出，请检查 HR 的工作目录。")
        }
        return runs
    }
}

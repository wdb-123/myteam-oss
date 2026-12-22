import MyteamProjects
import Foundation
import MyteamCore

extension DemoStore {
    @discardableResult func launch(_ goal: String, publicResearch: Bool = false) throws -> UUID {
        guard let owner = member(for: .research) else { throw ClientError("请确认产品负责人在岗且已选择项目目录。") }
        let item = try Initiative(goal: goal, ownerID: owner.id, sourceRun: projectSource, publicResearch: publicResearch)
        try updateBusiness { try $0.addInitiative(item, fileID: projectFileID) }
        selectedProject = item.id
        newProject = nil
        drive(item.id)
        return item.id
    }

    func startTrial(_ id: UUID, directory: String, objective: String) throws {
        guard canEditTeam else { throw ClientError("当前无法编辑经营记录。") }
        let grant = try business.trialGrant(for: id, directory: directory, objective: objective, team: workspace)
        decide(id) { $0.startTrial(grant) }
    }

    func phasePlan(_ item: Initiative) -> PhasePlan? {
        guard live, item.canRepeat else { return nil }
        return workspace.nextPhase(for: item)
    }

    func reviewEvidence(_ item: Initiative, note: String) throws {
        try updateBusiness { try $0.reviewEvidence(item, note: note, team: workspace) }
        drive(item.id)
    }

    func approvePhase(_ plan: PhasePlan, urgentOnly: Bool) throws {
        try updateBusiness { try $0.approvePhase(plan, urgentOnly: urgentOnly, team: workspace) }
        drive(plan.project)
    }

    func removeProject(_ id: UUID) {
        do { try updateBusiness { $0.removeInitiative(id) } }
        catch { warning = error.localizedDescription }
    }

    func decide(_ id: UUID, _ change: (inout Initiative) -> Void) {
        commitRuns { $0.decideProject(id, change: change) }
    }

    func drive(_ id: UUID) {
        commitRuns { $0.advanceProject(id) }
    }
}

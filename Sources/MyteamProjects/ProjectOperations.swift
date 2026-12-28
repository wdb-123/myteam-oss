import Foundation
import MyteamCore

/// What project operations need from the app. Kept narrow on purpose: read the
/// team and the book, change the book, and publish runs.
@MainActor package protocol ProjectHost: AnyObject {
    /// The team on screen (the demo team outside live mode).
    var team: Workspace { get }
    var business: Business { get }
    var live: Bool { get }
    var canEditTeam: Bool { get }
    var warning: String? { get set }
    /// Changes the business book with one save, or throws and changes nothing.
    func updateBusiness(_ change: (inout Business) throws -> Void) throws
    /// Publishes the archive change and starts the runs it returns.
    func commitRuns(_ change: (inout Archive) throws -> [Run]?)
}

extension ProjectSession {
    @discardableResult package func launch(_ goal: String, publicResearch: Bool = false) throws -> UUID {
        guard let host, let owner = member(for: .research, in: host.team) else { throw ClientError("请确认产品负责人在岗且已选择项目目录。") }
        let item = try Initiative(goal: goal, ownerID: owner.id, sourceRun: projectSource, publicResearch: publicResearch)
        let fileID = projectFileID
        try host.updateBusiness { try $0.addInitiative(item, fileID: fileID) }
        selectedProject = item.id
        newProject = nil
        drive(item.id)
        return item.id
    }

    package func startTrial(_ id: UUID, directory: String, objective: String) throws {
        guard let host, host.canEditTeam else { throw ClientError("当前无法编辑经营记录。") }
        let grant = try host.business.trialGrant(for: id, directory: directory, objective: objective, team: host.team)
        decide(id) { $0.startTrial(grant) }
    }

    package func phasePlan(_ item: Initiative) -> PhasePlan? {
        guard let host, host.live, item.canRepeat else { return nil }
        return host.team.nextPhase(for: item)
    }

    package func reviewEvidence(_ item: Initiative, note: String) throws {
        guard let host else { return }
        let team = host.team
        try host.updateBusiness { try $0.reviewEvidence(item, note: note, team: team) }
        drive(item.id)
    }

    package func approvePhase(_ plan: PhasePlan, urgentOnly: Bool) throws {
        guard let host else { return }
        let team = host.team
        try host.updateBusiness { try $0.approvePhase(plan, urgentOnly: urgentOnly, team: team) }
        drive(plan.project)
    }

    package func removeProject(_ id: UUID) {
        guard let host else { return }
        do { try host.updateBusiness { $0.removeInitiative(id) } }
        catch { host.warning = error.localizedDescription }
    }

    package func decide(_ id: UUID, _ change: (inout Initiative) -> Void) {
        host?.commitRuns { $0.decideProject(id, change: change) }
    }

    package func drive(_ id: UUID) {
        host?.commitRuns { $0.advanceProject(id) }
    }
}

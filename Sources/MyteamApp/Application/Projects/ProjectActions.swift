import MyteamProjects
import Foundation
import MyteamCore

/// The narrow handle `projectSession` uses for project operations. `team`
/// comes from the TeamHost conformance; the other members are the root's own.
extension AppStore: ProjectHost {}

extension AppStore {
    /// Runs finishing in ExecutionHost.complete push their project on.
    func drive(_ id: UUID) { projectSession.drive(id) }

    /// Kept for uncommitted AccountPanel/MyteamApp work: Shell/Workbench*.swift
    /// calls these on the root. New code uses `projectSession.x`.
    func phasePlan(_ item: Initiative) -> PhasePlan? { projectSession.phasePlan(item) }
    var localRequest: LocalProjectRequest? {
        get { projectSession.localRequest }
        set { projectSession.localRequest = newValue }
    }
}

import Foundation
import MyteamCore
import Observation

/// The editor never retains a second copy of the team. Identity and hierarchy
/// validation live in Workspace. A rename and its draft mention are saved together.
@MainActor @Observable
package final class EmployeeDirectory {
    package var editing: EmployeeForm?
    package var editingSecretary = false
    /// Tools before the last team-wide switch, until the app quits.
    package var lastTeamSwitch: [String: EngineAssignment]?
    @ObservationIgnored package var hiring: Decision?
    @ObservationIgnored private var rosterCache: (tail: UUID?, ids: [String])?
    /// The member whose card is open, if any.
    package var expandedRole: Role?
    /// The project the memory page is showing.
    package var memoryProject: String?
    /// The app side, for team-wide changes. Set once by the root store.
    @ObservationIgnored package weak var host: (any TeamHost)?

    package init() {}

    package func roster(in team: Workspace) -> [Role] {
        let tail = team.events.last?.id
        if rosterCache == nil || rosterCache?.tail != tail {
            rosterCache = (tail, team.recentRecipients)
        }
        return team.activeByConversation(rosterCache?.ids ?? [])
    }

    package func save(_ form: EmployeeForm, decision: Decision?, in archive: inout Archive) throws -> (role: Role, resetModel: Bool) {
        let previous = form.original.flatMap { archive.projects.roles[$0]?.engine }
        let employee = try decision.map { try archive.projects.hire(form, for: $0) } ?? archive.projects.upsert(form)
        if let old = form.original { renameMention(from: old, to: employee, draft: &archive.projectDraft) }
        return (employee, previous != form.engine)
    }

    package func saveSecretary(_ name: String, avatar: Int, in archive: inout Archive) throws {
        let old = archive.projects.secretary
        try archive.projects.nameSecretary(name, avatar: avatar)
        renameMention(from: old, to: archive.projects.secretary, draft: &archive.projectDraft)
    }

    private func renameMention(from old: Role, to new: Role, draft: inout String) {
        guard old.title != new.title, draft.hasPrefix("@\(old.title) ") else { return }
        draft = "@\(new.title) " + draft.dropFirst(old.title.count + 2)
    }
}

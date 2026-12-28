import Observation
import Foundation
import MyteamCore

/// Transient editor state belongs to one window. Closing a preview discards
/// its origin, so a later project cannot inherit the wrong source or owner.
@MainActor @Observable
package final class ProjectSession {
    package init() {}
    /// The app side, for operations that change the book. Set once by the root store.
    @ObservationIgnored package weak var host: (any ProjectHost)?
    /// A member is about to pick a local project folder.
    package var localRequest: LocalProjectRequest?
    package var selectedProject: UUID?
    package var newProject: String? {
        didSet {
            if newProject == nil {
                projectFileID = nil
                owner = nil
                projectSource = nil
                message = nil
            }
        }
    }
    package private(set) var projectFileID: UUID?
    package private(set) var projectSource: UUID?
    package private(set) var message: String?
    private var owner: String?
    package var fromChat: Bool { message != nil || projectSource != nil }

    package func prepare(_ goal: String, owner: Role?, source: UUID?, message: String?, fileID: UUID?) {
        projectFileID = fileID
        self.message = message
        self.owner = owner?.id
        projectSource = source
        newProject = goal
    }

    package func member(for work: Initiative.Work, in team: Workspace) -> Role? {
        team.projectMember(for: work, owner: owner)
    }
}

package struct LocalProjectRequest: Identifiable {
    package let id = UUID()
    package let member: Role
    package var query = ""

    package init(member: Role, query: String = "") {
        self.member = member
        self.query = query
    }
}

extension Workspace {
    /// Use only the request and the first heading. The user reviews the text before sharing it.
    package func projectBrief(for run: UUID, role: Role, reply: String) -> String? {
        guard live, role.duty == "产品", let record = runs.last(where: { $0.id == run }),
              record.employeeID == role.id, record.outcome == .completed,
              let goal = Initiative.requestedGoal(record.instruction) else { return nil }
        let heading = reply.prefix(160).split(whereSeparator: { $0.isNewline }).first.map(String.init) ?? ""
        guard heading.hasPrefix("# ") else { return goal }
        let title = heading.dropFirst(2).prefix { !"｜|".contains($0) }.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty, title.count <= 60 else { return goal }
        return title + "\n" + goal
    }
}

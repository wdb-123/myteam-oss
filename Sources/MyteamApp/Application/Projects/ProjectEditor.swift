import MyteamProjects
import Foundation
import MyteamCore

extension DemoStore {
    var projects: [Initiative] { business.initiatives ?? [] }
    var newProject: String? {
        get { projectSession.newProject }
        set { projectSession.newProject = newValue }
    }
    var selectedProject: UUID? {
        get { projectSession.selectedProject }
        set { projectSession.selectedProject = newValue }
    }
    var projectFileID: UUID? { projectSession.projectFileID }
    var projectSource: UUID? { projectSession.projectSource }
    var fromChat: Bool { projectSession.fromChat }

    func cancelProjectPreview() {
        if let message = projectSession.message, draft.isEmpty {
            reconsider(message)
        }
        newProject = nil
        returnToChat()
    }

    func projectGoal(_ text: String) -> String? {
        guard live, !text.isEmpty, attachments.isEmpty, draftReferences.isEmpty, text != asTask?.trimmingCharacters(in: .whitespacesAndNewlines),
              groupFilter == nil || groupFilter?.duty == "产品" else { return nil }
        var body = question(text)
        if body.first == "@" || body.first == "＠" {
            guard let mention = draftMention, active.contains(where: { $0.title == mention.name && $0.duty == "产品" }) else { return nil }
            body = mention.body
        }
        guard !body.contains("@"), !body.contains("＠") else { return nil }
        return Initiative.requestedGoal(body)
    }

    func prepareProject(_ goal: String, owner: Role? = nil, source: UUID? = nil, message: String? = nil, fileID: UUID? = nil) {
        projectSession.prepare(goal, owner: owner, source: source, message: message, fileID: fileID)
        navigate(to: .projects)
    }

    func showProject(_ id: UUID) {
        selectedProject = id
        newProject = nil
        navigate(to: .projects)
    }

    func projectBrief(for run: UUID, role: Role, reply: String) -> String? {
        workspace.projectBrief(for: run, role: role, reply: reply)
    }

    func member(for work: Initiative.Work) -> Role? {
        projectSession.member(for: work, in: workspace)
    }
}

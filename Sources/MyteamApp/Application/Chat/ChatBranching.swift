import Foundation
import MyteamCore
import MyteamChat

struct BranchRequest: Identifiable {
    enum Source { case catalog(CatalogEntry), report(UUID) }
    let id = UUID()
    let source: Source
    let title: String
    let prefill: String
}

extension DemoStore {
    var conversationKey: String { activeBranch?.id.uuidString ?? groupFilter?.id ?? "" }

    func leaveBranch() {
        unreadTarget = nil
        activeBranch = nil
        pendingHistory = nil
    }

    @discardableResult
    func resumeBranch(_ branch: ConversationBranch, history: BranchHistory? = nil) -> Bool {
        guard live, !locked, plan == nil, let member = active.first(where: { $0.id == branch.employeeID }),
              workspace.roles[member]?.directory == branch.directory else {
            warning = "接手员工或项目已变更，请从回复重新开分支。"
            return false
        }
        openChat(member)
        activeBranch = branch
        pendingHistory = history
        commandNavigation.dismiss()
        return true
    }

    func beginBranch(_ request: BranchRequest, through turn: Int, history: BranchHistory, role: Role, choice: ModelChoice) {
        guard let directory = workspace.roles[role]?.directory else { return }
        let branch = ConversationBranch(title: "\(request.title) · 第 \(turn) 轮", role: role, directory: directory, choice: choice)
        guard resumeBranch(branch, history: history) else { return }
        draft = SecretaryRouter(roster: workspace.employees, secretary: workspace.secretary)
            .replacingRecipient(in: request.prefill, with: nil)
        branchRequest = nil
    }

    func sendBranch(_ branch: ConversationBranch) {
        guard live, let role = groupFilter, role.id == branch.employeeID, active.contains(role),
              workspace.roles[role]?.directory == branch.directory, conflictingMention == nil else {
            warning = "分支收件人或项目不匹配，未发送。请检查 @ 和员工项目。"
            return
        }
        guard canUse(branch.choice) else { return }
        do {
            let text = try ChatInput.message(draft, recipient: role, active: active,
                                             hasReferences: !draftReferences.isEmpty, hasAttachments: !attachments.isEmpty)
            guard !text.isEmpty else { return }
            switch workspace.plan(text, attachments: attachments, to: role, choice: branch.choice) {
            case .clarify(let reason): warning = reason
            case .dispatch(let assignments):
                guard canUseProject(assignments) else { return }
                let runs = try commit {
                    try $0.submitChat(text, to: role, choice: branch.choice, branch: branch, history: pendingHistory)
                }
                pendingHistory = nil
                start(runs)
            }
        } catch { warning = error.localizedDescription }
    }
}

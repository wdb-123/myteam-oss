import Foundation
import MyteamCore
import Observation

/// One composer per workbench. Switching the recipient does not change an archive
/// or invalidate every mounted business page. Only draft text and the live
/// recipient are copied into a snapshot.
@MainActor @Observable
package final class ChatSession {
    private var projectDraft = ""
    private var demoDraft = ""
    private var projectRecipientID: String?
    private var demoRecipient: Role?
    @ObservationIgnored private var draftSave: Task<Void, Never>?
    /// Last keystroke with text in the composer. A member's next task waits briefly while the owner is still typing.
    @ObservationIgnored package private(set) var typedAt: Date?

    package var plan: Plan? {
        didSet { if plan?.id != oldValue?.id { leftOut = [:] } }
    }
    package var leftOut: [String: [Int]] = [:]
    package var commandNavigation = CommandPaletteNavigation()
    package var agendaTarget: Date?
    package var prepareAgenda = true
    package var secretaryHint: String?
    package var secretaryHistory = false
    package var focusSecretary = 0
    package var routingJob: Task<Void, Never>?
    package var asTask: String?
    package var searching: String?
    @ObservationIgnored package var search: Task<Void, Never>?

    /// The unread reply the conversation scrolled to last; cleared when the view changes.
    package var unreadTarget: UUID?
    /// Demo mode only: whether the chat column is unfolded.
    package var demoChatExpanded = true
    /// A branch the user is about to open from a catalog session or a report.
    package var branchRequest: BranchRequest?
    package var activeBranch: ConversationBranch?
    /// History that goes with the next message sent in `activeBranch`.
    package var pendingHistory: BranchHistory?
    /// The secretary's reply in the group chat that is still being written.
    package var groupSecretaryTurn: SecretaryTurn?

    private struct ChatKey: Hashable { let member: String?; let project: String? }
    private var models: [ChatKey: ModelChoice] = [:]
    private static let secretaryKey = ChatKey(member: nil, project: nil)
    package private(set) var preferredSecretaryModel: ModelChoice?

    package init() {}

    package func write(to state: inout Archive) {
        state.projectRecipientID = projectRecipientID
        state.projectDraft = projectDraft
        state.demoDraft = demoDraft
    }

    package func restore(_ state: Archive) {
        projectRecipientID = state.projectRecipientID
        projectDraft = state.projectDraft
        demoDraft = state.demoDraft
    }

    /// A successful send clears transient input state. A rename should only
    /// replace the mention, without cancelling a pending action.
    package func apply(_ state: Archive) {
        let incoming = state.live ? state.projectDraft : state.demoDraft
        if incoming.isEmpty && !draft(live: state.live).isEmpty {
            resetInput(personal: state.live && recipient(in: state.projects) == .secretary)
        }
        restore(state)
    }

    package func leaveBranch() {
        unreadTarget = nil
        activeBranch = nil
        pendingHistory = nil
    }

    package func draft(live: Bool) -> String { live ? projectDraft : demoDraft }

    package func edit(_ text: String, live: Bool, personal: Bool, save: @escaping @MainActor () -> Void) {
        guard text != draft(live: live) else { return }
        resetInput(personal: personal)
        if live { projectDraft = text } else { demoDraft = text }
        typedAt = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : Date()
        draftSave = Task {
            do { try await Task.sleep(for: .milliseconds(800)) } catch { return }
            save()
        }
    }

    private func resetInput(personal: Bool) {
        secretaryHint = nil
        if personal { secretaryHistory = false }
        routingJob?.cancel()
        commandNavigation = CommandPaletteNavigation()
        draftSave?.cancel()
    }

    package func recipient(in team: Workspace) -> Role? {
        guard team.live else { return demoRecipient }
        guard let id = projectRecipientID else { return nil }
        return team.roles.keys.first(where: { $0.id == id }) ?? team.secretary
    }

    package func resetDemoRecipient() { demoRecipient = nil }

    @discardableResult package func select(_ member: Role?, live: Bool) -> Bool {
        guard plan == nil else { return false }
        secretaryHint = nil
        secretaryHistory = false
        if live && member == .secretary { focusSecretary += 1 }
        routingJob?.cancel()
        if live { projectRecipientID = member?.id } else { demoRecipient = member }
        return true
    }

    package func setSecretaryDefault(_ model: ModelChoice?, selectInChat: Bool = true) {
        routingJob?.cancel()
        preferredSecretaryModel = model
        if selectInChat { models[Self.secretaryKey] = model }
    }

    private func key(in team: Workspace) -> ChatKey {
        guard let role = recipient(in: team), role != .secretary else { return Self.secretaryKey }
        return ChatKey(member: role.id, project: team.roles[role]?.directory)
    }

    package func model(in team: Workspace) -> ModelChoice? { team.live ? models[key(in: team)] : nil }

    package func chooseModel(_ choice: ModelChoice?, in team: Workspace) {
        guard team.live, plan == nil else { return }
        routingJob?.cancel()
        models[key(in: team)] = choice
    }

    package func resetModels(for role: Role) {
        models = models.filter { $0.key.member != role.id && $0.key != Self.secretaryKey }
    }
}

package struct BranchRequest: Identifiable {
    package enum Source { case catalog(CatalogEntry), report(UUID) }
    package let id = UUID()
    package let source: Source
    package let title: String
    package let prefill: String

    package init(source: Source, title: String, prefill: String) {
        self.source = source
        self.title = title
        self.prefill = prefill
    }
}

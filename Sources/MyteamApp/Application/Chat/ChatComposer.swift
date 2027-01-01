import MyteamChat
import Foundation
import MyteamCore

typealias Plan = MyteamChat.Plan

extension AppStore {
    var plan: Plan? {
        get { chat.plan }
        set { chat.plan = newValue }
    }
    var leftOut: [String: [Int]] {
        get { chat.leftOut }
        set { chat.leftOut = newValue }
    }
    var commandNavigation: CommandPaletteNavigation {
        get { chat.commandNavigation }
        set { chat.commandNavigation = newValue }
    }
    var agendaTarget: Date? {
        get { chat.agendaTarget }
        set { chat.agendaTarget = newValue }
    }
    var prepareAgenda: Bool {
        get { chat.prepareAgenda }
        set { chat.prepareAgenda = newValue }
    }
    var secretaryHint: String? {
        get { chat.secretaryHint }
        set { chat.secretaryHint = newValue }
    }
    var secretaryHistory: Bool {
        get { chat.secretaryHistory }
        set { chat.secretaryHistory = newValue }
    }
    var focusSecretary: Int {
        get { chat.focusSecretary }
        set { chat.focusSecretary = newValue }
    }
    var routingJob: Task<Void, Never>? {
        get { chat.routingJob }
        set { chat.routingJob = newValue }
    }
    var asTask: String? {
        get { chat.asTask }
        set { chat.asTask = newValue }
    }
    var preferredSecretaryModel: ModelChoice? { chat.preferredSecretaryModel }

    var groupFilter: Role? { chat.recipient(in: workspace) }
    var draft: String {
        get { chat.draft(live: live) }
        set { chat.edit(newValue, live: live, personal: personalOnly) { [weak self] in self?.save() } }
    }

    func openChat(_ member: Role?) {
        filterGroup(member)
        if live && !onDesk { navigate(to: .desk) }
    }

    func filterGroup(_ member: Role?) {
        guard chat.select(member, live: live) else { return }
        leaveBranch()
        clearEmptyMentionForDirectChat()
        if !live { chat.demoChatExpanded = true }
        if employees.expandedRole != nil { employees.expandedRole = nil }
    }

    // A bare picker token isn't a message. Never discard text or retarget files.
    private func clearEmptyMentionForDirectChat() {
        guard let member = groupFilter, active.contains(member), attachments.isEmpty, draftReferences.isEmpty,
              let mention = draftMention, mention.body.isEmpty else { return }
        draft = ""
    }

    var draftMention: (name: String, body: String)? {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.first == "@" || text.first == "＠" else { return nil }
        return SecretaryRouter(roster: workspace.employees, secretary: workspace.secretary).mention(in: text)
    }

    var conflictingMention: String? {
        if groupFilter == .secretary { return nil }
        guard let member = groupFilter, let mention = draftMention, mention.name != member.title else { return nil }
        return mention.name
    }

    func setSecretaryDefault(_ model: ModelChoice?) {
        chat.setSecretaryDefault(model)
        if usesLocalFile {
            settings.secretaryModel = model
        }
    }

    var namedRecipient: Role? {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.first == "@" || text.first == "＠" else { return nil }
        let rest = text.dropFirst()
        return active.filter { rest.hasPrefix($0.title) }.max { $0.title.count < $1.title.count }
    }

    var chatModel: ModelChoice? { chat.activeBranch?.choice ?? chat.model(in: workspace) }

    func chooseModel(_ choice: ModelChoice?) {
        guard live, !locked, plan == nil else { return }
        chat.chooseModel(choice, in: workspace)
        if let role = groupFilter ?? namedRecipient, let state = workspace.roles[role]?.chatSeat(choice), state.needsFork {
            Task { await resolveSource(state) }
        }
    }

    func canTakeOver(_ engine: Engine, task: Assignment) -> Bool {
        guard health(engine).usable, let seat = workspace.roles[task.role],
              let path = seat.directory else { return false }
        return engine != .cursor || !usesLocalFile || isTrusted(path)
    }

    // Use the same lineup for the Mac sheet, paired phones and execution.
    func availableEngine(for task: Assignment) -> Engine? {
        workspace.lineup(for: task).first { canTakeOver($0, task: task) }
    }

    func chatState(for task: Assignment) -> RoleState? {
        guard let seat = workspace.roles[task.role]?.chatSeat(task.modelChoice) else { return nil }
        return availableEngine(for: task).map { seat.seat(on: $0) } ?? seat
    }

    func acceptsImages(_ choice: ModelChoice) -> Bool {
        guard choice.engine.supportsImages else { return false }
        guard let id = choice.id else { return true }
        return models.rows[choice.engine]?.first(where: { $0.id == id })?.acceptsImages != false
    }

    func canUse(_ choice: ModelChoice?, files: [ChatAttachment]? = nil) -> Bool {
        guard let choice else { return true }
        if status[choice.engine] != "已登录" {
            // Another signed-in tool takes the task over. Only a branch is tied to its own tool.
            let visual = (files ?? attachments).contains(where: \.visual)
            if chat.activeBranch == nil, Engine.allCases.contains(where: { $0 != choice.engine && status[$0] == "已登录" && (!visual || $0.supportsImages) }) { return true }
            warning = "请先登录或重新检查 \(choice.engine.rawValue)，草稿已保留。"
            return false
        }
        if let id = choice.id, let rows = models.rows[choice.engine] {
            guard rows.contains(where: { $0.id == id }) else {
                warning = "当前目录中已没有 \(id)，请重新选择模型。"
                return false
            }
            if !acceptsImages(choice) && (files ?? attachments).contains(where: \.visual) {
                warning = "所选模型不支持图片，请换一个模型。附件仍在输入框。"
                return false
            }
        }
        return true
    }

    var pendingMention: Range<String.Index>? {
        guard let start = SecretaryRouter.mentionStarts(in: draft).last else { return nil }
        let query = draft[draft.index(after: start)...]
        guard !query.contains(where: { $0.isWhitespace || $0 == "。" || SecretaryRouter.mentionEndMarks.contains($0) }) else { return nil }
        return start..<draft.endIndex
    }

    /// Names a member without hiding the rest of the conversation.
    func mention(_ role: Role?) {
        if groupFilter != nil { filterGroup(nil) }
        if let role, role == .secretary || active.contains(role) {
            let token = "@\(role == .secretary ? "秘书" : role.title) "
            if let range = pendingMention {
                draft.replaceSubrange(range, with: token)
            } else if draftMention != nil && role != .secretary {
                draft += (draft.last?.isWhitespace == true ? "" : " ") + token
            } else {
                draft = token + draft
            }
            if !live { chat.demoChatExpanded = true }
            employees.expandedRole = nil
        } else { direct(to: role) }
        navigate(to: .desk)
    }

    /// Every launch starts with the whole conversation, unless something is being written to one member.
    func showWholeChat() {
        guard live, groupFilter != nil else { return }
        if draft.isEmpty, attachments.isEmpty, draftReferences.isEmpty { filterGroup(nil) }
        else { clearEmptyMentionForDirectChat() }
    }

    func direct(to role: Role?) {
        if let role, !active.contains(role) { return }
        let filtered = groupFilter != nil
        if filtered { filterGroup(role) }
        draft = SecretaryRouter(roster: workspace.employees, secretary: workspace.secretary).replacingRecipient(in: draft, with: filtered ? nil : role)
        if !live { chat.demoChatExpanded = true }
        if employees.expandedRole != nil { employees.expandedRole = nil }
    }

    func retry(_ task: Assignment) {
        guard let employee = active.first(where: { $0 == task.role }), attachments.isEmpty else { return }
        if let refs = task.attachments {
            updateFiles(refs)
            guard attachments == refs else { return }
        }
        if let branch = task.branch {
            guard resumeBranch(branch) else { return }
        } else if groupFilter != nil { filterGroup(employee) }
        draft = "@\(employee.title) \(task.instruction)"
        try? commit { $0.projectReferences = task.references }
        if !live { chat.demoChatExpanded = true }
        if live { navigate(to: .desk) }
        employees.expandedRole = nil
    }
}

// Chat state lives in `chat`. These forwarders are kept for uncommitted
// AccountPanel/MyteamApp work: the colleague's Shell/Workbench*.swift still
// reads them on the root. New code uses `store.chat.x`.
extension AppStore {
    var unreadTarget: UUID? {
        get { chat.unreadTarget }
        set { chat.unreadTarget = newValue }
    }
    var demoChatExpanded: Bool {
        get { chat.demoChatExpanded }
        set { chat.demoChatExpanded = newValue }
    }
    var branchRequest: BranchRequest? {
        get { chat.branchRequest }
        set { chat.branchRequest = newValue }
    }
    var activeBranch: ConversationBranch? {
        get { chat.activeBranch }
        set { chat.activeBranch = newValue }
    }
    var pendingHistory: BranchHistory? {
        get { chat.pendingHistory }
        set { chat.pendingHistory = newValue }
    }
    var groupSecretaryTurn: SecretaryTurn? {
        get { chat.groupSecretaryTurn }
        set { chat.groupSecretaryTurn = newValue }
    }
}

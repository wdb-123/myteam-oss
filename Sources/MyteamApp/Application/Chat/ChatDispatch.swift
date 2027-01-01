import MyteamChat
import MyteamOperations
import Foundation
import MyteamCore

extension AppStore {
    /// Sends the prepared task to its owner without touching the user's own draft.
    func accept(_ focus: DailyBrief.Focus) {
        guard live, !locked, plan == nil, self.focus == focus, !assigned(focus), case .assign(let role, let text) = focus.action else { return }
        switch workspace.plan(text, to: role) {
        case .dispatch(let tasks):
            let proposed = Plan(text: text, assignments: tasks, focus: focus)
            if canSendDirectly(tasks) { dispatch(proposed) } else { plan = proposed }
        case .clarify(let reason): warning = reason
        }
    }

    /// The secretary was not sure and the user picked somebody: the same words go there.
    func choose(_ text: String, for role: Role) {
        guard live, !locked, plan == nil, canUse(chatModel) else { return }
        switch workspace.plan(text, to: role, choice: chatModel) {
        case .clarify(let reason): warning = reason
        case .dispatch(let next):
            guard canUseProject(next) else { return }
            if draft.trimmingCharacters(in: .whitespacesAndNewlines) == text { draft = "" }
            if canSendDirectly(next) { hand(next[0]) } else { plan = Plan(text: text, assignments: next, moved: true) }
        }
    }

    func retryReply(_ id: UUID, role: Role) {
        guard live, !locked, plan == nil, let task = workspace.retryTask(id, for: role) else { return }
        if availableEngine(for: task) != nil, canSendDirectly([task]), canUse(task.modelChoice, files: task.attachments ?? []),
           canUseProject([task]) { runRetry(id, task, skipping: []) }
        else {
            var retry = Plan(text: task.instruction, assignments: [task], moved: true, references: task.references ?? [])
            retry.retryID = id
            plan = retry
        }
    }

    private func runRetry(_ id: UUID, _ task: Assignment, skipping: [Int]) {
        do {
            let next = try commit { try $0.projects.retryStopped(id, task: task, skipping: skipping) }
            start([next])
        } catch { warning = error.localizedDescription }
    }

    func confirm(_ proposed: Plan) {
        guard !locked, live, proposed.id == plan?.id, proposed.assignments == plan?.assignments else { return }
        if let original = proposed.sourceDraft, proposed.personal == nil,
           draft != original || groupFilter != nil || !attachments.isEmpty || !draftReferences.isEmpty {
            plan = nil
            return
        }
        if let item = proposed.personal {
            guard proposed.sourceDraft == draft, attachments.isEmpty, draftReferences.isEmpty,
                  item.due != nil, item == plan?.personal, !duplicateAgenda(item) else { plan = nil; return }
            if proposed.assignments.isEmpty {
                plan = nil
                dispatch("", personal: item)
                return
            }
        }
        let choice = proposed.assignments.first?.modelChoice
        guard canUse(choice, files: proposed.assignments.first?.attachments ?? []), canUseProject(proposed.assignments),
              proposed.matches(workspace, selected: groupFilter, attachments: attachments, references: draftReferences),
              proposed.assignments.allSatisfy({ item in
                  guard let state = chatState(for: item) else { return false }
                  return (try? context(for: state)) != nil
              }),
              proposed.assignments.allSatisfy({ availableEngine(for: $0) != nil }) else { return }
        let skipped = leftOut
        plan = nil
        if let id = proposed.retryID, let task = proposed.assignments.first {
            runRetry(id, task, skipping: skipped[task.role.id] ?? [])
            return
        }
        if proposed.moved, let task = proposed.assignments.first { hand(task, skipping: skipped, references: proposed.references) }
        else if proposed.focus == nil { dispatch(proposed.text, skipping: skipped, choice: choice, personal: proposed.personal) } else { dispatch(proposed, skipping: skipped) }
    }

    private func dispatch(_ proposed: Plan, skipping: [String: [Int]] = [:]) {
        guard let focus = proposed.focus, let role = proposed.recipient else { return }
        guard self.focus == focus, !assigned(focus) else {
            warning = "项目或建议已更新，请查看最新安排。"
            return
        }
        let runs = try? commit { state in
            let runs = state.projects.submit(proposed.text, to: role, skipping: skipping)
            guard !runs.isEmpty || state.projects.roles[role]?.pending.isEmpty == false else {
                throw ClientError("分派条件已变。")
            }
            state.record(.assigned, for: focus.id)
            return runs
        }
        if let runs { start(runs) }
    }

    func dispatch(_ text: String, skipping: [String: [Int]] = [:], choice: ModelChoice? = nil, personal: Todo? = nil) {
        let runs: [Run]
        do {
            runs = try commit { try $0.submitChat(text, to: groupFilter, skipping: skipping, choice: choice, personal: personal) }
        } catch { warning = error.localizedDescription; return }
        if !live { chat.demoChatExpanded = true }
        if live { navigate(to: .desk) }
        if let day = personal?.due { showAgenda(day) }
        if let item = personal, item.preparation != nil { enqueueBriefing(item.id) }
        start(runs)
    }

    /// Wrong person: the first one stops completely before the other one starts, so they never edit the same files.
    func reassign(_ task: Assignment, run: UUID?, to role: Role) {
        guard live, !locked, plan == nil, role != task.role else { return }
        let instruction = task.instruction
        let files = task.attachments ?? []
        // Check first. A task must not be stopped for somebody who cannot take it.
        if case .clarify(let reason) = workspace.plan(instruction, attachments: files, to: role) { warning = reason; return }
        Task {
            if let run { await runCoordinator.halt(run, by: task.role, note: "改由 \(role.title) 处理。", host: self) }
            if let run, workspace.progress(of: run, by: task.role) != nil { return }
            switch workspace.plan(instruction, attachments: files, to: role) {
            case .clarify(let reason): warning = reason
            case .dispatch(let next):
                if canSendDirectly(next) { hand(next[0], references: task.references ?? []) }
                else if plan == nil { plan = Plan(text: instruction, assignments: next, moved: true, references: task.references ?? []) }
                else { warning = "原任务已停止。请先处理打开的确认窗口，再发给 \(role.title)。" }
            }
        }
    }

    private func hand(_ task: Assignment, skipping: [String: [Int]] = [:], references: [ConversationReference] = []) {
        let runs = try? commit {
            $0.projects.submit(task.instruction, attachments: task.attachments ?? [], to: task.role,
                               skipping: skipping, references: references, choice: task.modelChoice)
        }
        if let runs { start(runs) }
    }
}

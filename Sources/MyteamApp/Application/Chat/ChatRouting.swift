import MyteamChat
import Foundation
import MyteamCore

extension AppStore {
    func canUseProject(_ assignments: [Assignment]) -> Bool {
        guard usesLocalFile else { return true }
        for item in assignments where item.modelChoice?.engine == .cursor {
            if let directory = workspace.roles[item.role]?.directory, !isTrusted(directory) {
                warning = "请先在「AI 状态 → 连接设置」中允许 Cursor 访问 \(item.role.title) 的项目，或换一个工具。草稿已保留。"
                return false
            }
        }
        return true
    }

    func canSendDirectly(_ assignments: [Assignment], phoneMessage: String? = nil) -> Bool {
        // Paired phones submit their own text and validated files, independent of the Mac draft.
        if assignments.count > 1 {
            if phoneMessage == nil && !draftReferences.isEmpty { return false }
            if SecretaryRouter.mentionStarts(in: phoneMessage ?? draft).count < assignments.count { return false }
        }
        return !assignments.isEmpty && assignments.allSatisfy { task in
            guard phoneMessage != nil || task.attachments == nil, let state = chatState(for: task),
                  !state.needsFork, !state.isCached, availableEngine(for: task) != nil else { return false }
            // A missing permission is settled in one prompt before the start.
            guard preflight(for: task)?.check.prompt == nil else { return false }
            return (try? context(for: state)) != nil
        }
    }

    var personalOnly: Bool { live && groupFilter == .secretary }

    func secretaryRequest(_ text: String) -> SecretaryRequest? {
        guard live, groupFilter == nil || personalOnly else { return nil }
        if personalOnly && prepareAgenda { return nil }
        return SecretaryRequest.read(text, personalOnly: personalOnly, secretary: workspace.secretary)
    }

    func showAgenda(_ day: Date) {
        returnToChat()
        classicRails.focused = false
        classicRails.rightCollapsed = false
        agendaTarget = day
    }

    func duplicateAgenda(_ item: Todo) -> Bool {
        guard let day = item.due, todos.contains(where: {
            $0.done == nil && $0.text == item.text && $0.isDue(on: day) && $0.minute == item.minute
        }) else { return false }
        let note = "这项日程已存在，未重复保存或派活。点开原日程可让秘书准备。"
        if personalOnly { secretaryHint = note } else { warning = note }
        return true
    }

    private func review(_ request: SecretaryRequest) {
        guard attachments.isEmpty, draftReferences.isEmpty else {
            warning = "记录个人日程时请先移除附件和引用，草稿已保留。"
            return
        }
        switch request {
        case .clarify(let reason):
            if personalOnly { secretaryHint = reason; focusSecretary += 1 }
            else { warning = reason }
        case .show(let day):
            draft = ""
            showAgenda(day)
        case .record(var item, let work):
            guard !duplicateAgenda(item) else { return }
            var tasks: [Assignment] = []
            if let work {
                guard !personalOnly, canUse(chatModel) else { return }
                switch workspace.plan(work, choice: chatModel) {
                case .clarify(let reason):
                    warning = "个人日程尚未保存。\(reason) 也可以单独记录日程。"
                    return
                case .dispatch(let assignments):
                    guard canUseProject(assignments) else { return }
                    tasks = assignments
                }
            }
            if wantsPreparation(item) { item.preparation = Todo.Preparation(model: secretaryModel) }
            // An unambiguous personal appointment requires no employee dispatch approval.
            if work == nil, let day = item.due, let time = item.minute,
               let start = Calendar.current.date(bySettingHour: time / 60, minute: time % 60, second: 0, of: day, matchingPolicy: .strict),
               Calendar.current.isDate(start, inSameDayAs: day), start > Date(), !hasConflict(item),
               !draft.contains(/[?？]|能否|要不要|是否|可能|考虑|假如|如果|暂定|或者|待定|时间待确认|取消|延后|不要|别给|不要发|北京时间|纽约时间|UTC|GMT/) {
                dispatch("", personal: item)
            } else {
                plan = Plan(text: work ?? "", assignments: tasks, personal: item, sourceDraft: draft)
            }
        }
    }

    private func sendSecretaryMessage() {
        var text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !attachments.isEmpty || !draftReferences.isEmpty else { return }
        let model = secretaryModel
        guard !attachments.contains(where: \.visual) || acceptsImages(model) else {
            secretaryHint = "请选支持图片的 Codex 或 Claude Code 模型。图片和草稿已保留。"
            return
        }
        if text.isEmpty { text = draftReferences.isEmpty ? "请分析所附资料。" : "请核对引用的会话和所附资料。" }
        let turn = SecretaryTurn(text, model: model, attachments: attachments, references: draftReferences)
        do {
            try commit { state in
                var book = state.business ?? Business()
                if book.secretaryTurns == nil { book.secretaryTurns = [] }
                book.secretaryTurns?.append(turn)
                try book.validate()
                state.business = book
                state.projectDraft = ""
                state.projectAttachments = nil
                state.projectReferences = nil
            }
            enqueueBriefing(turn.id)
        } catch { secretaryHint = error.localizedDescription }
    }

    func send() {
        chat.unreadTarget = nil
        guard !locked, plan == nil, routingJob == nil else { return }
        if attachments.isEmpty, draftReferences.isEmpty, let query = RemoteDesktopMode.command(draft) {
            guard canOpen(.desktops) else { return }
            draft = ""
            toggleRemoteDesktop(query)
            return
        }
        if branchCommand != nil {
            warning = "请在 /branch 下选择一段对话和接手工具。"
            return
        }
        if let branch = chat.activeBranch {
            sendBranch(branch)
            return
        }
        // A native, user-initiated lookup. No agent process or cross-project prompt receives the inventory.
        let multiple = SecretaryRouter.mentionStarts(in: draft).count > 1
        if live, !multiple, attachments.isEmpty, draftReferences.isEmpty, conflictingMention == nil {
            let mention = draftMention
            let recipient = mention.flatMap { value in active.first { $0.title == value.name } }
            let member = recipient ?? groupFilter ?? workspace.secretary
            let instruction = mention?.body ?? draft
            if let method = workspace.capabilities.first(where: { $0.localProjects }),
               let query = method.localProjectQuery(instruction) {
                projectSession.localRequest = LocalProjectRequest(member: member, query: query)
                draft = ""
                return
            }
        }
        if personalOnly {
            secretaryHistory = false
            secretaryHint = nil
            focusSecretary += 1
            if SecretaryTurn.summaryDayOffset(draft) != nil {
                guard attachments.isEmpty, draftReferences.isEmpty else {
                    secretaryHint = "生成日报时请先移除附件和引用，草稿已保留。"
                    return
                }
                sendSecretaryMessage()
                return
            }
            if prepareAgenda { sendSecretaryMessage(); return }
            guard attachments.isEmpty && draftReferences.isEmpty else {
                secretaryHint = "仅记日程不调用模型。返回对话即可发送附件和引用。"
                return
            }
        }
        if attachments.isEmpty, draftReferences.isEmpty, let command = routineCommand(draft) { apply(command, said: draft.trimmingCharacters(in: .whitespacesAndNewlines)); return }
        if let request = secretaryRequest(draft) { review(request); return }
        if personalOnly { return }
        if let name = conflictingMention {
            warning = "草稿指定了 @\(name)，与当前收件人不同。请确认收件人后再发送。"
            return
        }
        let references = draftReferences
        let text: String
        do {
            text = try ChatInput.message(draft, recipient: groupFilter, active: active,
                                         hasReferences: !references.isEmpty, hasAttachments: !attachments.isEmpty)
        } catch { warning = error.localizedDescription; return }
        guard !text.isEmpty else { return }
        // A selected reference is already resolved. Even a literal `/find`
        // in the user's new task must not trigger a second catalog search.
        if !multiple, references.isEmpty, text.contains("/find") && !text.contains("【/find 找到的原始上下文入口】") {
            findCommand(text)
            return
        }
        if requestsTeamPlan(text) {
            if case .dispatch(let tasks) = workspace.plan(text, choice: chatModel), tasks.count > 1 {
                guard canUse(chatModel), canUseProject(tasks), attachments.isEmpty, references.isEmpty else {
                    warning = "请先核对模型和权限，移除附件与引用后再分工。"
                    return
                }
                plan = Plan(text: text, assignments: tasks, sourceDraft: draft)
            } else { prepareTeamPlan(text) }
            return
        }
        if let body = groupSecretaryQuestion(text) {
            sendGroupQuestion(text, body: body)
            return
        }
        if !multiple, references.isEmpty {
            if let goal = projectGoal(text) {
                let owner = groupFilter ?? draftMention.flatMap { mention in active.first { $0.title == mention.name } }
                prepareProject(goal, owner: owner, message: draft)
                draft = ""
                return
            }
            if let form = routineForm(text) { (routineForm, routineText) = (form, text); return }
            if isLookup(text) { lookUp(text); return }
        }
        asTask = nil
        if !multiple, references.isEmpty, let asked = answered(text) {
            if !onCard(asked) {
                if canUse(chatModel), answer(asked, with: text, choice: chatModel) { draft = ""; navigate(to: .desk) }
                return
            }
            // Only the buttons settle a card. Other words go to the member as a message and the card stays.
            if text.trimmingCharacters(in: .punctuationCharacters).wholeMatch(of: /(好|好的|可以|可以的|行|同意|允许|确认|没问题|就这样|ok|OK|是的?)/) != nil {
                warning = "这件事要在\(asked.employee)的卡片上点按钮确认。想让 TA 改，直接写怎么改。"
                return
            }
        }
        let choice = chatModel
        if let choice, !health(choice.engine).usable, live,
           case .dispatch(let tasks) = workspace.plan(text, attachments: attachments, to: groupFilter, choice: choice),
           tasks.count == 1 {
            plan = Plan(text: text, assignments: tasks, references: references)
            return
        }
        guard canUse(choice) else { return }
        switch workspace.plan(text, attachments: attachments, to: groupFilter, choice: choice) {
            case .dispatch(let assignments) where live:
                guard canUseProject(assignments) else { return }
                if canSendDirectly(assignments) {
                    dispatch(text, choice: choice)
                    return
                }
                plan = Plan(text: text, assignments: assignments, references: references)
                return
            case .clarify(let message) where multiple || groupFilter != nil || !attachments.isEmpty || !references.isEmpty:
                warning = message
                return
            case .clarify(let reason) where live && choice != nil:
                if let choice, suggestRoute(text, choice: choice, fallback: reason) { return }
            default: break
        }
        dispatch(text, choice: choice)
    }

    // A model can nominate an existing employee, never create or submit work.
    // The local router reconstructs and validates the assignment before review.
    private func suggestRoute(_ text: String, choice: ModelChoice, fallback: String) -> Bool {
        let candidates = workspace.routingCandidates(for: text)
        guard !candidates.isEmpty, let tool = locate(choice.engine) else { return false }
        let original = draft
        routingJob = Task {
            defer { routingJob = nil }
            @MainActor func current() -> Bool {
                !Task.isCancelled && live && onDesk && groupFilter == nil && plan == nil &&
                draft == original && attachments.isEmpty && draftReferences.isEmpty && chatModel == choice &&
                workspace.routingCandidates(for: text) == candidates
            }
            do {
                let owner = try await runCoordinator.suggestOwner(for: text, candidates: candidates, as: workspace.secretary,
                                                                  choice: choice, tool: tool, host: self, current: current)
                guard current() else { return }
                guard let owner else { warning = fallback; return }
                let directed = "@\(owner.title) \(text)"
                guard case .dispatch(let tasks) = workspace.plan(directed, choice: choice),
                      tasks.count == 1, tasks.first?.role == owner, tasks.first?.instruction == text else {
                    warning = fallback
                    return
                }
                guard canUse(choice), canUseProject(tasks) else { return }
                plan = Plan(text: directed, assignments: tasks, sourceDraft: original)
            } catch {
                if current() { warning = "秘书暂时无法推荐负责人。\(fallback)" }
            }
        }
        return true
    }

    /// The open question that this text answers, so that typing and using the card do the same.
    func answered(_ text: String) -> Decision? {
        guard live, attachments.isEmpty, let asked = workspace.questionAnswered(by: text), groupFilter == nil || groupFilter?.id == asked.employeeID else { return nil }
        return asked
    }

    func onCard(_ asked: Decision) -> Bool {
        HireRequest(question: asked.question) != nil || CapabilityRequest(question: asked.question) != nil || CollectRequest(question: asked.question) != nil || DeviceRequest(question: asked.question) != nil
    }
}

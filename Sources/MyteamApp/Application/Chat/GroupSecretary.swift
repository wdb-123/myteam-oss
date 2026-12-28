import Foundation
import MyteamCore
import MyteamChat

extension AppStore {
    func requestsTeamPlan(_ text: String) -> Bool {
        guard live, groupFilter == nil, chat.activeBranch == nil,
              text.contains(/分工|拆分(?:一下)?(?:任务|工作|目标)|分派|分配(?:一下)?(?:任务|工作)|分头|协作完成|(?:秘书|团队|大家).{0,15}(?:拆分|分配给)/),
              !text.contains(/不要分|不用分|不需要分|无需分|怎么分工|如何分工/),
              !text.hasPrefix("/") else { return false }
        let body = SecretaryRouter(roster: [], secretary: workspace.secretary).mention(in: text)?.body ?? text
        return SecretaryRouter.mentionStarts(in: body).isEmpty
    }

    // Only a proposal. Rebuild it through the same router as a hand-written
    // multi-mention, then require the normal confirmation and revalidation.
    func prepareTeamPlan(_ text: String) {
        guard attachments.isEmpty, draftReferences.isEmpty else {
            warning = "请先单独发分工目标，避免将附件和引用分发给多人。"
            return
        }
        let roster = active
        let original = draft
        let model = secretaryModel
        let choice = chatModel
        guard roster.count >= 2 else { warning = "请先安排至少两位在岗员工。"; return }
        guard canUse(model), let tool = locate(model.engine) else { warning = "请先检查秘书的模型连接。草稿已保留。"; return }
        routingJob = Task {
            defer { routingJob = nil }
            @MainActor func current() -> Bool {
                !Task.isCancelled && live && onDesk && groupFilter == nil && chat.activeBranch == nil &&
                plan == nil && draft == original && attachments.isEmpty && draftReferences.isEmpty &&
                active == roster && secretaryModel == model && chatModel == choice
            }
            do {
                let parts = try await runCoordinator.suggestTeam(for: text, candidates: roster, as: workspace.secretary,
                                                                 choice: model, tool: tool, host: self, current: current)
                guard current() else { return }
                let directed = parts.map { "@\($0.role.title) \($0.instruction)" }.joined(separator: "\n")
                guard !parts.isEmpty, case .dispatch(let tasks) = workspace.plan(directed, choice: choice),
                      tasks.map(\.role) == parts.map(\.role), tasks.map(\.instruction) == parts.map(\.instruction) else {
                    warning = "未得到有效的多人分工。请补充目标、在岗成员或项目目录，尚未派发。"
                    return
                }
                guard canUseProject(tasks) else { return }
                plan = Plan(text: directed, assignments: tasks, sourceDraft: original)
            } catch {
                if current() { warning = "秘书拆分失败，草稿已保留。\(error.localizedDescription)" }
            }
        }
    }

    // Explicit employee work always belongs to the dispatch pipeline. A
    // secretary question is public here, but never continues a private chat.
    func groupSecretaryQuestion(_ text: String) -> String? {
        guard live, groupFilter == nil, chat.activeBranch == nil, !text.isEmpty else { return nil }
        let secretary = SecretaryRouter(roster: [], secretary: workspace.secretary).mention(in: text)
        let body = secretary?.body ?? text
        guard !body.isEmpty, SecretaryRouter.mentionStarts(in: body).isEmpty else { return nil }
        if SecretaryTurn.summaryDayOffset(body) != nil { return body.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        if secretary != nil {
            if body.contains(/派给|交给|指派|让.+(?:做|负责|处理|准备|跟进|分析|调研|开发|核算)/) { return nil }
            if case .dispatch(let tasks) = workspace.plan(text), tasks.count > 1 { return nil }
            return body
        }
        guard SecretaryTurn.reviewInterval(for: body) != nil,
              body.lowercased().contains(/agent|codex|cursor|claude|员工|做了什么|干了什么|做了哪些|工作记录|工作复盘|执行记录/),
              !body.contains(/分工|分派|分配|交给|负责|指派/) else { return nil }
        return body
    }

    func sendGroupQuestion(_ question: String, body: String) {
        guard chat.groupSecretaryTurn == nil else { warning = "秘书正在群聊回复，稍后再问。草稿已保留。"; return }
        let daily = SecretaryTurn.summaryDayOffset(body) != nil
        if daily && (!attachments.isEmpty || !draftReferences.isEmpty) {
            warning = "生成日报时请先移除附件和引用，草稿已保留。"
            return
        }
        if !daily { guard canUse(secretaryModel) else { return } }
        guard !attachments.contains(where: \.visual) || acceptsImages(secretaryModel) else {
            warning = "请选支持图片的模型。图片和草稿已保留。"
            return
        }
        let turn = SecretaryTurn(body, model: secretaryModel, attachments: attachments, references: draftReferences)
        do {
            try commit { state in
                state.projects.postGroupQuestion(question, turn: turn)
                state.projectDraft = ""
                state.projectAttachments = nil
                state.projectReferences = nil
            }
        } catch { warning = error.localizedDescription; return }
        chat.groupSecretaryTurn = turn
        runCoordinator.enqueueSecretary(turn.id) { [weak self] _ in
            guard let self else { return }
            defer { self.chat.groupSecretaryTurn = nil }
            await self.waitForSaves()
            guard self.savingError == nil else { return }
            var result = turn
            let answer: String
            do {
                result = try await self.runCoordinator.answer(turn, host: self, group: true)
                answer = result.response.result ?? "未收到秘书回复。"
            } catch {
                answer = Task.isCancelled ? "已停止" : "秘书回复失败，\(error.localizedDescription)"
            }
            do {
                try self.commit { $0.projects.recordGroupAnswer(turn: result, answer: answer) }
                if let event = self.workspace.events.last, let receipt = MessageInbox.Receipt(event) {
                    self.inbox.receive(receipt)
                }
            } catch { self.warning = error.localizedDescription }
        }
    }
}

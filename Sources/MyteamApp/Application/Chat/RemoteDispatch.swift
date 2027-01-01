import Foundation
import MyteamCore

/// 手机遥控进来的任务。和输入框发送走同一套分派规则，但不读也不动 Mac 上的草稿、附件和引用，
/// 也不弹确认窗口：凡是本来要用户在 Mac 上确认的，这里直接拒绝并说明原因。
extension DemoStore {
    func remoteMembers() -> [RemotePacket.Member] {
        guard live, !locked else { return [] }
        return active.map { role in
            RemotePacket.Member(id: role.id, name: role.title, job: String(role.responsibility.prefix(140)), busy: workspace.roles[role]?.current != nil, avatar: role.index)
        }
    }

    func remoteRetry(_ run: String?, member: String) throws -> (Role, [Run]) {
        guard live, !locked, plan == nil, let id = UUID(uuidString: run ?? ""),
              let role = active.first(where: { $0.id == member }),
              let task = workspace.retryTask(id, for: role) else {
            throw ClientError("任务状态已变化，请刷新对话。")
        }
        try ChatAttachment.validate(task.attachments ?? [])
        guard canSendDirectly([task], phoneMessage: task.instruction) else {
            throw ClientError("请先在 Mac 上确认项目、工具登录和权限。")
        }
        if usesLocalFile, task.modelChoice?.engine == .cursor,
           let directory = workspace.roles[role]?.directory, !isTrusted(directory) {
            throw ClientError("请先在 Mac 上允许 Cursor 访问原项目。")
        }
        let next = try commit { try $0.projects.retryStopped(id, task: task, skipping: []) }
        start([next])
        return (role, [next])
    }

    func remoteDispatch(_ text: String, to member: String, choice: ModelChoice? = nil, files: [ChatFile] = [], studyContext: String? = nil) throws -> (Role, [Run]) {
        guard live, !locked else { throw ClientError("Mac 上的 Myteam 现在不能接任务。") }
        guard let role = active.first(where: { $0.id == member }) else { throw ClientError("这位员工不在岗，请刷新名单后重选。") }
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { throw ClientError("任务内容是空的。") }
        guard message.count <= RemoteControl.maxTask else { throw ClientError("任务太长了，请控制在 \(RemoteControl.maxTask) 字以内。") }
        let refs = files.map(\.ref)
        try ChatAttachment.validate(refs)
        switch workspace.plan(message, attachments: refs, to: role, choice: choice) {
        case .clarify(let reason):
            throw ClientError(reason.replacingOccurrences(of: "未发送，附件仍留在输入框。", with: "这条消息没有发出。"))
        case .dispatch(let tasks):
            guard tasks.count == 1, let task = tasks.first, task.role == role, canSendDirectly(tasks, phoneMessage: message) else {
                throw ClientError("这件事需要在 Mac 上确认后才能开始（比如 \(role.title) 的 AI 工具没登录，或还没选好项目）。")
            }
            if usesLocalFile, task.modelChoice?.engine == .cursor, let directory = workspace.roles[role]?.directory, !isTrusted(directory) {
                throw ClientError("请先在 Mac 上允许 Cursor 访问 \(role.title) 的项目。")
            }
            let runs = try commit(adding: files) {
                $0.projects.submit(task.instruction, attachments: refs, to: role, context: studyContext, choice: choice ?? task.modelChoice)
            }
            // A busy member keeps the words (as 补充, or queued): offer them to the running task, and tell the phone they arrived.
            guard !runs.isEmpty || workspace.roles[role]?.current != nil else { throw ClientError("没能交给 \(role.title)，请回 Mac 上看一下。") }
            start(runs)
            return (role, runs)
        }
    }

    /// 发到群聊的话：按分工规则分派，可能分给一位或几位员工。规则拿不准时不猜，交给秘书推荐或让用户自己选。
    enum RemoteGroupOutcome {
        case started([Run])
        case unsure(String)
    }

    func remoteDispatchGroup(_ text: String, choice: ModelChoice? = nil, files: [ChatFile] = []) throws -> RemoteGroupOutcome {
        guard live, !locked else { throw ClientError("Mac 上的 Myteam 现在不能接任务。") }
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { throw ClientError("任务内容是空的。") }
        guard message.count <= RemoteControl.maxTask else { throw ClientError("任务太长了，请控制在 \(RemoteControl.maxTask) 字以内。") }
        let refs = files.map(\.ref)
        try ChatAttachment.validate(refs)
        switch workspace.plan(message, attachments: refs, choice: choice) {
        case .clarify(let reason):
            return .unsure(reason)
        case .dispatch(let tasks):
            guard !tasks.isEmpty, canSendDirectly(tasks, phoneMessage: message) else {
                throw ClientError("这件事需要在 Mac 上确认后才能开始（比如要几位员工分工、有人的 AI 工具没登录，或还没选好项目）。")
            }
            for task in tasks where usesLocalFile && task.modelChoice?.engine == .cursor {
                if let directory = workspace.roles[task.role]?.directory, !isTrusted(directory) {
                    throw ClientError("请先在 Mac 上允许 Cursor 访问 \(task.role.title) 的项目。")
                }
            }
            let runs = try commit(adding: files) { $0.projects.submit(message, attachments: refs, to: nil, choice: choice) }
            guard !runs.isEmpty else { throw ClientError("没能分派出去，请回 Mac 上看一下。") }
            start(runs)
            return .started(runs)
        }
    }

    /// 分工规则拿不准时请秘书推荐一位负责人。只推荐，不派活：手机确认后才作为直发任务交出去。
    func remoteSuggestOwner(for text: String) async -> Role? {
        let choice = preferredSecretaryModel ?? defaultSecretaryModel
        guard live, !locked, let tool = locate(choice.engine) else { return nil }
        let candidates = workspace.routingCandidates(for: text)
        guard !candidates.isEmpty else { return nil }
        let owner = try? await runCoordinator.suggestOwner(for: text, candidates: candidates, as: workspace.secretary,
                                                           choice: choice, tool: tool, host: self, current: { true })
        return owner.flatMap { picked in active.contains(picked) ? picked : nil }
    }

    /// 最近一条用户消息的编号。派活前后各取一次，就知道这次派活在对话记录里是哪一条。
    func remoteLatestUserEvent() -> UUID? {
        workspace.events.last { if case .user = $0.kind { true } else { false } }?.id
    }

    /// 对话有没有新内容的标记：条数加最后一条的编号。
    func remoteChangeMark() -> String {
        "\(workspace.events.count)|\(workspace.events.last?.id.uuidString ?? "")"
    }

    /// 一页对话记录，从旧到新。member 是空串时取群聊，否则取这位员工的对话，和 Mac 上切换员工看到的一致。
    /// 一页最多 12 条，并控制总大小，保证加密后能放进一条转发消息。
    func remoteHistory(member: String, before: String?) -> (items: [RemotePacket.Item], more: Bool) {
        guard live, !locked else { return ([], false) }
        var role: Role?
        if !member.isEmpty {
            guard let found = active.first(where: { $0.id == member }) else { return ([], false) }
            role = found
        }
        var events = workspace.groupEvents(for: role)
        if let before, let cut = events.firstIndex(where: { $0.id.uuidString == before }) { events = Array(events[..<cut]) }
        var items: [RemotePacket.Item] = []
        var budget = 30_000
        var index = events.count
        while index > 0, items.count < 12 {
            guard let item = remoteItem(events[index - 1], group: role == nil) else { index -= 1; continue }
            let size = item.x.utf8.count + 160
            if !items.isEmpty, size > budget { break }
            budget -= size
            items.append(item)
            index -= 1
        }
        return (items.reversed(), index > 0)
    }

    private func remoteItem(_ event: GroupEvent, group: Bool) -> RemotePacket.Item? {
        func clip(_ text: String) -> String {
            text.count > 6000 ? String(text.prefix(6000)) + "\n\n（内容太长，后面的部分请回 Mac 上看。）" : text
        }
        let id = event.id.uuidString
        switch event.kind {
        case .user(let text):
            let media = remoteMediaSources(event).map(\.media)
            return .init(id: id, r: "u", x: clip(text), ts: event.sentAt.map { ($0.timeIntervalSince1970 * 1000).rounded() },
                         media: media.isEmpty ? nil : media)
        case .report(let role, let text, let file):
            let owner = role == .secretary ? workspace.secretary : active.first { $0 == role } ?? role
            let full = file?.fullReply(for: text) ?? text
            let report = file != nil || full.count > 6000 || Workspace.ReportEntry.structured(full)
                || (event.run != nil && reportEntries.contains { $0.id == event.run && $0.isReport })
            let media = remoteMediaSources(event).map(\.media)
            let excerpt = full.count > 6000 ? String(full.prefix(6000)) + "…" : full
            var item = RemotePacket.Item(id: id, r: "m", m: role.id, who: owner.title, x: excerpt,
                                        avatar: owner.index, document: report ? "event-" + id : nil, media: media.isEmpty ? nil : media)
            item.retryRun = event.run.flatMap { workspace.retryTask($0, for: role) == nil ? nil : $0.uuidString } ?? ""
            return item
        case .dispatch(let tasks):
            // 在某位员工的对话里，「分给了谁」是多余的；群聊里才需要。
            guard group, !tasks.isEmpty else { return nil }
            var names: [String] = []
            for task in tasks where !names.contains(task.role.title) { names.append(task.role.title) }
            return .init(id: id, r: "d", x: names.joined(separator: "、"))
        case .clarify(let text):
            return .init(id: id, r: "c", x: clip(text))
        }
    }

    /// 员工停下来等用户决定的问题。招人、装技能、联网搜集这几类有专门的卡片，只在 Mac 上处理。
    func remoteAsks() -> [RemotePacket.Ask] {
        guard live, !locked else { return [] }
        return workspace.openDecisions.filter {
            HireRequest(question: $0.question) == nil && CapabilityRequest(question: $0.question) == nil && CollectRequest(question: $0.question) == nil
        }.suffix(20).map {
            RemotePacket.Ask(id: $0.id.uuidString, member: $0.employeeID, name: $0.employee, text: String($0.question.prefix(500)), options: $0.options)
        }
    }

    /// Only close the exact pending question. No answer, chat event or run.
    func remoteDismiss(_ id: String) async throws {
        guard remoteAsks().contains(where: { $0.id == id }),
              let decision = workspace.openDecisions.first(where: { $0.id.uuidString == id }),
              DeviceRequest(question: decision.question) == nil, !collecting.contains(decision.id)
        else { throw ClientError("问题已处理或暂时无法跳过，请检查 Mac。") }
        dismiss(decision)
        await waitForSaves()
        guard !locked, !workspace.openDecisions.contains(where: { $0.id == decision.id }) else {
            throw ClientError("未能保存，请在 Mac 上检查。")
        }
    }

    /// 手机回答一个问题，和在 Mac 上点选项是同一条路：回答直接交给提问的员工，不动草稿。
    func remoteAnswer(_ id: String, with text: String, choice: ModelChoice? = nil) throws -> (Role, [Run]) {
        guard live, !locked, plan == nil else { throw ClientError("Mac 上的 Myteam 现在不能接收回答。") }
        guard let decision = remoteAsks().first(where: { $0.id == id }).flatMap({ ask in workspace.openDecisions.first { $0.id.uuidString == ask.id } }) else {
            throw ClientError("这个问题已经回答过了，或者需要回 Mac 上处理。")
        }
        guard let role = active.first(where: { $0.id == decision.employeeID }) else { throw ClientError("提问的员工不在岗，请回 Mac 上处理。") }
        let answer = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !answer.isEmpty else { throw ClientError("回答是空的。") }
        guard answer.count <= RemoteControl.maxTask else { throw ClientError("回答太长了，请控制在 \(RemoteControl.maxTask) 字以内。") }
        var runs: [Run] = []
        guard try dispatchRuns({ archive in
            runs = try archive.answerDecision(decision, text: answer, material: [], choice: choice)
            return runs
        }) else { throw ClientError("回答没能交给 \(role.title)，请回 Mac 上看一下。") }
        return (role, runs)
    }

    /// 这位员工当前任务已经走过的步骤。
    func remoteSteps(of role: Role) -> [AgentStep] { steps[role] ?? [] }

    /// 这次执行留下的回复；还没写出来返回 nil。
    func remoteReply(to run: UUID) -> String? {
        for event in workspace.events.reversed() where event.run == run {
            if case .report(_, let text, _) = event.kind { return text }
        }
        return nil
    }

    func remoteFinished(_ run: UUID, by role: Role) -> Bool {
        workspace.progress(of: run, by: role) == nil
    }
}

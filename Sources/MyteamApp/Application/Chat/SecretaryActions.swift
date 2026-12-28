import Foundation
import MyteamCore

extension AppStore {
    var secretaryModel: ModelChoice {
        chatModel ?? preferredSecretaryModel ?? defaultSecretaryModel
    }

    var defaultSecretaryModel: ModelChoice {
        ModelChoice(engine: [Engine.codex, .claude, .cursor].first { status[$0] == "已登录" } ?? .codex)
    }

    func wantsPreparation(_ item: Todo) -> Bool {
        if draft.contains(/只记|仅记|只排|不准备|不用准备|无需准备|不要准备|不需要准备|仅本机|不要发|不发给|不要调用|不用模型/) { return false }
        if personalOnly { return prepareAgenda }
        return item.preparationRequest != nil || draft.contains(/帮我安排|帮我定好|提前准备|做好准备/)
    }

    func hasConflict(_ item: Todo) -> Bool {
        guard let day = item.due, let minute = item.minute else { return false }
        let start = day.addingTimeInterval(Double(minute * 60))
        let end = start.addingTimeInterval(Double((item.durationMinutes ?? 1) * 60))
        return todos.contains { other in
            guard other.id != item.id, other.done == nil, let date = other.due, let minute = other.minute else { return false }
            let from = date.addingTimeInterval(Double(minute * 60))
            return start < from.addingTimeInterval(Double((other.durationMinutes ?? 1) * 60)) && from < end
        }
    }

    func prepareAgain(_ item: Todo, using choice: ModelChoice) {
        guard !secretaryQueue.contains(item.id), item.done == nil, item.due != nil else { return }
        do {
            try updateBusiness { book in
                guard let index = book.todos?.firstIndex(of: item) else { throw ClientError("日程已变化，请重新打开。") }
                var prep = Todo.Preparation(model: choice)
                prep.result = item.preparation?.result
                book.todos?[index].preparation = prep
            }
            enqueueBriefing(item.id)
        } catch { warning = error.localizedDescription }
    }

    var secretaryQueue: [UUID] { runCoordinator.secretaryQueue }
    var secretaryJob: Task<Void, Never>? { runCoordinator.secretaryJob }

    func enqueueBriefing(_ id: UUID) {
        runCoordinator.enqueueSecretary(id) { [weak self] id in
            await self?.runBriefing(id)
        }
    }

    private func runBriefing(_ id: UUID) async {
        await waitForSaves()
        guard savingError == nil else { return }
        if let turn = business.secretaryTurns?.first(where: { $0.id == id }) {
            await answerPrivateMessage(turn)
            return
        }
        guard let item = todos.first(where: { $0.id == id }),
              item.preparation?.failure == nil,
              item.done == nil, let model = item.preparation?.model else { return }
        var completed = item.preparation
        do {
            completed?.result = try await runCoordinator.prepare(item, using: model, host: self)
        } catch {
            completed?.failure = Task.isCancelled ? "准备已停止" : String(error.localizedDescription.prefix(240))
        }
        // Editing, completing or deleting an event invalidates its in-flight reply.
        guard todos.contains(item) else { return }
        do {
            try updateBusiness { book in
                if let i = book.todos?.firstIndex(of: item) { book.todos?[i].preparation = completed }
            }
        } catch { warning = error.localizedDescription }
    }

    func preparationStatus(_ item: Todo) -> String {
        if secretaryQueue.first == item.id { return "准备中" }
        if secretaryQueue.contains(item.id) { return "排队中" }
        if item.preparation?.failure != nil { return "准备失败 · 可重试" }
        if item.preparation?.result != nil { return "查看准备材料" }
        return item.preparation == nil ? "已安排" : "准备中断 · 可重试"
    }
}

enum SecretaryEntry: Identifiable {
    case turn(SecretaryTurn)
    case appointment(Todo)
    var id: UUID {
        switch self { case .turn(let turn): turn.id; case .appointment(let item): item.id }
    }
    var created: Date {
        switch self { case .turn(let turn): turn.created; case .appointment(let item): item.created }
    }
}

extension AppStore {
    var secretaryEntries: [SecretaryEntry] {
        let turns = business.secretaryTurns ?? []
        let linked = Set(turns.compactMap(\.saved))
        let appointments = todos.filter { $0.personalKind != nil && $0.due != nil && !linked.contains($0.id) }
        return (turns.map(SecretaryEntry.turn) + appointments.map(SecretaryEntry.appointment))
            .sorted { $0.created < $1.created }
    }

    private func answerPrivateMessage(_ turn: SecretaryTurn) async {
        var reply = turn
        do {
            reply = try await runCoordinator.answer(turn, host: self)
        } catch {
            reply = turn
            reply.response.failure = Task.isCancelled ? "已停止" : String(error.localizedDescription.prefix(240))
        }
        guard live, business.secretaryTurns?.contains(turn) == true else { return }
        do {
            try updateBusiness { book in
                if let i = book.secretaryTurns?.firstIndex(of: turn) { book.secretaryTurns?[i] = reply }
            }
            if !Task.isCancelled { inbox.receive(.init(turn.id, .secretary)) }
        } catch { secretaryHint = error.localizedDescription }
    }

    func retrySecretary(_ turn: SecretaryTurn) {
        guard !secretaryQueue.contains(turn.id), turn.response.result == nil else { return }
        if turn.attachments?.contains(where: \.visual) == true && !acceptsImages(secretaryModel) {
            secretaryHint = "请选支持图片的 Codex 或 Claude Code 模型后重试。"
            return
        }
        do {
            try updateBusiness { book in
                guard let i = book.secretaryTurns?.firstIndex(of: turn) else { throw ClientError("对话已变化。") }
                book.secretaryTurns?[i].retry(using: secretaryModel)
            }
            inbox.read(turn.id)
            enqueueBriefing(turn.id)
        } catch { secretaryHint = error.localizedDescription }
    }

    func resolveAppointment(_ turn: SecretaryTurn, save: Bool) {
        guard personalOnly, let item = turn.proposal, turn.saved == nil else { return }
        do {
            try updateBusiness { book in
                guard let i = book.secretaryTurns?.firstIndex(of: turn) else { throw ClientError("对话已变化。") }
                if save {
                    if let existing = book.userTodos.first(where: {
                        $0.done == nil && $0.due == item.due && $0.minute == item.minute && $0.text == item.text
                    }) {
                        book.secretaryTurns?[i].saved = existing.id
                    } else {
                        book.todos = (book.todos ?? []) + [item]
                        book.secretaryTurns?[i].saved = item.id
                    }
                }
                book.secretaryTurns?[i].proposal = nil
            }
        } catch { secretaryHint = error.localizedDescription }
    }
}

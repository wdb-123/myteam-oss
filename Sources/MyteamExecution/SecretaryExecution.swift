import Foundation
import MyteamCore

extension RunCoordinator {
    package func prioritize(_ options: [DailyBrief.Focus], using model: ModelChoice, host: any ExecutionHost) async throws -> DailyBrief.Advice {
        try await takeSlot(.secretary)
        defer { releaseSecretarySlot() }
        guard host.status[model.engine] == "已登录", let tool = locate(model.engine) else {
            throw ClientError("请先登录 \(model.engine.rawValue)，再请秘书统筹。")
        }
        let agent = AgentClient(engine: model.engine, executable: tool)
        return try await TokenCapture.$current.withValue(host.meter(host.workspace.secretary, activity: "日程统筹")) {
            try await agent.prioritize(options, as: host.workspace.secretary, model: model.id)
        }
    }

    package func prepare(_ item: Todo, using model: ModelChoice, host: any ExecutionHost) async throws -> String {
        try await takeSlot(.secretary)
        defer { releaseSecretarySlot() }
        guard host.business.userTodos.contains(item) else { throw CancellationError() }
        guard host.status[model.engine] == "已登录", let tool = locate(model.engine) else {
            throw ClientError("请先登录并检查 \(model.engine.rawValue)，再重试准备。")
        }
        let agent = AgentClient(engine: model.engine, executable: tool)
        let result = try await TokenCapture.$current.withValue(host.meter(host.workspace.secretary, message: item.id, activity: "日程准备")) {
            try await agent.prepare(item, as: host.workspace.secretary, model: model.id)
        }
        try Task.checkCancellation()
        return result
    }

    package func answer(_ turn: SecretaryTurn, host: any ExecutionHost, group: Bool = false) async throws -> SecretaryTurn {
        try await takeSlot(.secretary)
        defer { releaseSecretarySlot() }
        let meter = host.meter(host.workspace.secretary, message: turn.id, activity: group ? "秘书群聊" : "秘书私聊")
        return try await TokenCapture.$current.withValue(meter) {
            try await respond(turn, host: host, group: group)
        }
    }

    private func respond(_ turn: SecretaryTurn, host: any ExecutionHost, group: Bool) async throws -> SecretaryTurn {
        if let offset = SecretaryTurn.summaryDayOffset(turn.message) {
            guard let day = Calendar.current.date(byAdding: .day, value: offset, to: Calendar.current.startOfDay(for: turn.created)) else {
                throw ClientError("无法确定日报日期。")
            }
            secretaryProgress("正在同步 \(day.formatted(date: .numeric, time: .omitted)) 活跃的 Agent 会话…")
            if host.usesLocalFile { await host.keepConversations(atMostEvery: 0) }
            await host.waitForSaves()
            try Task.checkCancellation()
            let batch = try SecretaryHistory.dailySources(database: host.referenceDatabase, workspace: host.workspace, policy: host.business,
                                                          allowed: host.business.level(.talks, for: Role.secretary.duty) != .none,
                                                          now: day)
            let sources = batch.sources
            var sections: [String] = []
            var failures = batch.skipped
            for (index, source) in sources.enumerated() {
                try Task.checkCancellation()
                secretaryProgress("日报 \(index + 1)/\(sources.count) · \(source.label)")
                guard host.status[source.engine] == "已登录", let tool = locate(source.engine) else {
                    failures.append("\(source.label)：\(source.engine.rawValue) 未登录或不可用")
                    continue
                }
                do {
                    let agent = AgentClient(engine: source.engine, executable: tool, trusted: source.engine == .cursor)
                    let text = try await agent.dailyReport(source, day: day, progress: watchSecretary(turn.id))
                    sections.append("## \(source.label)\n\n\(text)\n\n来源：续接原会话；当日索引到 \(source.count) 条问答或执行记录。")
                } catch {
                    if Task.isCancelled { throw CancellationError() }
                    failures.append("\(source.label)：\(String(error.localizedDescription.prefix(160)))")
                }
            }
            let body = sources.isEmpty ? "指定日期没有检索到能续接的活跃 Agent 会话或员工执行记录。" : sections.joined(separator: "\n\n---\n\n")
            let gap = failures.isEmpty ? "" : "\n\n## 未完成的日报\n" + failures.map { "- " + $0 }.joined(separator: "\n")
            var result = try turn.answering(body + gap)
            result.activity = ["\(day.formatted(date: .numeric, time: .omitted)) · 识别 \(sources.count) 个活跃来源", "生成 \(sections.count) 份日报", "失败 \(failures.count) 份"]
            return result
        }
        let chosen = turn.response.model
        let files = try (turn.attachments ?? []).map { try host.attachedFile($0) }
        let duty = Role.secretary.duty
        if turn.needsHistory, host.business.level(.talks, for: duty) != .none {
            secretaryProgress("正在同步本机 Agent 会话…")
            if host.usesLocalFile { await host.keepConversations(atMostEvery: 2) }
            await host.waitForSaves()
            try Task.checkCancellation()
            secretaryProgress("正在核对授权范围与问答记录…")
        }
        let lookup = try await SecretaryHistory.load(turn, database: host.referenceDatabase, workspace: host.workspace,
                                                     allowed: host.business.level(.talks, for: duty) != .none)
        try Task.checkCancellation()
        for line in lookup.activity { secretaryProgress(line) }
        // The chosen model first. When it is down, another signed-in tool answers instead.
        let images = files.contains { $0.ref.visual }
        let order = [chosen] + [Engine.claude, .codex, .cursor].filter { $0 != chosen.engine && (!images || $0.supportsImages) }.map { ModelChoice(engine: $0) }
        var failure: Error?
        for model in order {
            guard host.status[model.engine] == "已登录", let tool = locate(model.engine) else { continue }
            if model != chosen, isExhausted(model.engine) || isUnwell(model.engine) { continue }
            secretaryProgress((model == chosen ? "" : "\(chosen.label) 没有完成，") + "正在使用 \(model.label) 回复…")
            var attempt = turn
            attempt.response.model = model
            do {
                let reply = try await AgentClient(engine: model.engine, executable: tool)
                    .routeSecretary(attempt, history: group ? [] : host.business.secretaryTurns ?? [],
                                    candidates: group ? [] : host.workspace.active, as: host.workspace.secretary, files: files, historyLookup: lookup, group: group,
                                    progress: watchSecretary(turn.id))
                try Task.checkCancellation()
                markWell(model.engine)
                return reply
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { throw error }
                if let quota = error as? QuotaExhausted { markExhausted(quota) }
                else if error is Stalled || StopCause.classify(error.localizedDescription).affectsTool { markUnwell(model.engine) }
                failure = failure ?? error
                guard StopCause.anotherToolHelps(error.localizedDescription) else { break }
            }
        }
        throw failure ?? ClientError("请先登录 \(chosen.engine.rawValue)，或换一个可用模型后重试。")
    }

    package func suggestTeam(for text: String, candidates: [Role], as secretary: Role, choice: ModelChoice,
                             tool: URL, host: any ExecutionHost, current: () -> Bool) async throws -> [Assignment] {
        try await takeSlot(.secretary)
        defer { releaseSecretarySlot() }
        guard current() else { throw CancellationError() }
        let client = AgentClient(engine: choice.engine, executable: tool)
        return try await TokenCapture.$current.withValue(host.meter(secretary, activity: "秘书分派")) {
            try await client.suggestTeam(for: text, candidates: candidates, as: secretary, model: choice.id)
        }
    }

    package func suggestOwner(for text: String, candidates: [Role], as secretary: Role, choice: ModelChoice,
                              tool: URL, host: any ExecutionHost, current: () -> Bool) async throws -> Role? {
        try await takeSlot(.secretary)
        defer { releaseSecretarySlot() }
        guard current() else { throw CancellationError() }
        let client = AgentClient(engine: choice.engine, executable: tool)
        return try await TokenCapture.$current.withValue(host.meter(secretary, activity: "秘书分派")) {
            try await client.suggestOwner(for: text, candidates: candidates, as: secretary, model: choice.id)
        }
    }
}

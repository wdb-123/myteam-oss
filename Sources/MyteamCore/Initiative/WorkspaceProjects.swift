import Foundation

public extension Workspace {
    /// Match the actual roster. A platform engineer may report to the project's technical lead.
    func projectMember(for work: Initiative.Work, in item: Initiative? = nil, owner: String? = nil) -> Role? {
        let available = active.filter { roles[$0]?.directory != nil }
        if let job = item?.job(work) { return available.first { $0.id == job.member } }
        if work.duty == "产品", let id = item?.ownerID ?? owner {
            return available.first { $0.id == id && $0.duty == "产品" }
        }
        if work == .build, let trial = item?.trial {
            return available.first { $0.id == trial.lead && $0.duty == "研发" && lead(of: $0) == nil }
        }
        if work == .operations {
            let tech = item?.trial?.lead ?? item?.steps.first(where: { $0.work == .build })?.member ?? projectMember(for: .build)?.id
            guard let tech else { return nil }
            let candidates = available.filter { role in
                let head = lead(of: role)?.id
                guard role.id != tech, head == nil || head == tech else { return false }
                return role.title.contains("运维") || role.title.uppercased().contains("DEVOPS") ||
                    (role.department == .engineering && role.keywords.contains("运维"))
            }
            return candidates.first { lead(of: $0)?.id == tech } ?? candidates.first
        }
        func rank(_ role: Role) -> Int {
            let state = roles[role]
            return ((work == .tech || work == .build) && state?.access != .workspaceWrite ? 2 : 0) + (state?.current == nil ? 0 : 1)
        }
        return available.filter { $0.duty == work.duty && lead(of: $0) == nil }.min { rank($0) < rank($1) }
    }

    /// Runs or queues one step. A member who cannot take it leaves the step failed, never silently skipped.
    mutating func begin(_ work: Initiative.Work, of item: inout Initiative, with member: Role) -> [Run] {
        let queued = roles[member]?.pending.count ?? 0
        let parent: Initiative.Step?
        switch work {
        case .tech, .market, .sales, .supply, .cost: parent = item.step(.plan)
        case .build, .content, .leads, .actualCost, .purchaseCheck: parent = item.step(.proposal)
        case .operations: parent = item.step(.build)
        default: parent = nil
        }
        let origin = item.correctionReview ?? parent
        let sender = origin?.status == .done && origin?.member != member.id ? origin : nil
        let phase = item.job(work) == nil ? nil : item.phase
        let started = submit(item.instruction(for: work), to: member, context: item.background(for: work),
                             automatic: true, web: work == .research ? item.searchesPublicSources : nil,
                             by: sender?.member ?? phase?.reviewer, parent: sender?.run ?? phase?.source)
        let run = started.first ?? (roles[member].flatMap { $0.pending.count > queued ? $0.pending.last : nil })
        if let run { item.started(work, by: member, run: run.id) }
        else { item.refused(work, reason: "\(member.title) 暂时不能接任务，请检查项目目录。") }
        return started
    }

    /// Moves a finished run's result into its project. Returns the project that may go on.
    func settle(_ run: Run, in items: inout [Initiative]) -> UUID? {
        guard let i = items.firstIndex(where: { $0.steps.contains { $0.run == run.id && $0.status == .running } }),
              let event = events.last(where: { $0.run == run.id }), case .report(let role, let text, _) = event.kind else { return nil }
        if let ask = openDecisions.last(where: { $0.employeeID == role.id && text.hasSuffix("**等你决定：** " + $0.question) }) {
            items[i].asked(run.id, question: ask.id)
            return nil
        }
        items[i].finished(run.id, result: text)
        return items[i].id
    }

    func refresh(_ items: inout [Initiative]) {
        let alive = Set(roles.values.flatMap { ($0.current.map { [$0] } ?? []) + $0.pending }.map(\.id))
        let questions = Set(openDecisions.map(\.id))
        for i in items.indices { items[i].lost(alive: alive, questions: questions) }
    }

    /// The run that carries an answer, started or still waiting behind another task.
    func latestRun(of employee: String) -> UUID? {
        roles.first { $0.key.id == employee }.flatMap { ($0.value.pending.last ?? $0.value.current)?.id }
    }
}

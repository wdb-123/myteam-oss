import Foundation
import MyteamCore

extension MemberExecution {
    /// The lead's helpers, started by Myteam itself so that every tool can lead a team.
    func lead(_ squad: Squad, for task: Assignment, reply: AgentReply, engine: Engine, tool: URL, context: ProjectContext, access: EmployeeAccess, memberChat: Bool,
                      progress: @escaping @Sendable ([AgentStep]) -> Void) async throws -> AgentReply {
        let role = task.role
        coordinator.squads[role] = squad.helpers.map(\.name)
        defer { coordinator.squads[role] = nil }
        // The lead waits meanwhile, so its own place is free for one helper, and any unused place for another.
        let width = coordinator.occupied.count + coordinator.extra < RunCoordinator.parallelLimit ? 2 : 1
        coordinator.extra += width - 1
        var reports: [Int: String] = [:]
        do {
            defer { coordinator.extra -= width - 1 }
            let model = workspace.modelID(for: task, on: engine)
            let client = AgentClient(engine: engine, executable: tool, trusted: host.isTrusted(context.directory))
            try await withThrowingTaskGroup(of: (Int, String?).self) { group in
                var next = 0
                func add() {
                    guard next < squad.helpers.count else { return }
                    let (i, job) = (next, Assignment(role: role, instruction: Squad.instruction(for: squad.helpers[next], lead: task.instruction), references: task.references ?? []))
                    next += 1
                    group.addTask {
                        do { return (i, try await client.run(job, directory: context.directory, thread: nil, model: model, memberChat: memberChat).text) }
                        catch { try Task.checkCancellation(); return (i, nil) }
                    }
                }
                for _ in 0..<width { add() }
                while let (i, text) = try await group.next() { reports[i] = text; add() }
            }
        }
        let results = squad.helpers.enumerated().map { ($0.element, reports[$0.offset]) }
        let final = try await AgentClient(engine: engine, executable: tool, trusted: host.isTrusted(context.directory))
            .run(Assignment(role: role, instruction: Squad.report(results), references: task.references ?? []), directory: context.directory, thread: reply.thread, source: context.source,
                 access: access, timeout: .seconds(1_800), model: workspace.modelID(for: task, on: engine), memberChat: memberChat, progress: progress)
        let failed = results.filter { $0.1 == nil }.count
        let note = "带了 \(results.count) 名助手：\(squad.helpers.map(\.name).joined(separator: "、"))" + (failed > 0 ? "，其中 \(failed) 名没有完成" : "") + "。"
        return AgentReply(text: note + "\n\n" + final.text, thread: final.thread)
    }
    /// The lead's own people do the work as themselves; the lead checks it and writes the summary.
    func manage(_ first: Delegation, for run: Run, team: [Role], reply: AgentReply, engine: Engine, tool: URL, context: ProjectContext, access: EmployeeAccess, memberChat: Bool = false) async throws -> AgentReply {
        let role = run.assignment.role
        var (plan, current, names) = (first, reply, [String]())
        defer { coordinator.squads[role] = nil }
        for round in 1...Delegation.rounds {
            coordinator.squads[role] = plan.items.map(\.member.shortName)
            for item in plan.items where !names.contains(item.member.title) { names.append(item.member.title) }
            // The lead only waits now, so its place goes to its people.
            coordinator.occupied.remove(role)
            let results = try await handOut(plan, for: run)
            coordinator.squads[role] = nil
            try await coordinator.takeSlot(role)
            let last = round == Delegation.rounds
            let report = Delegation.report(results, last: last)
            handoffReport = (handoffReport.map { $0 + "\n\n" } ?? "") + report
            current = try await AgentClient(engine: engine, executable: tool, trusted: host.isTrusted(context.directory))
                .run(Assignment(role: role, instruction: report, references: run.assignment.references ?? []), directory: context.directory, thread: current.thread, source: context.source,
                     access: access, team: last ? [] : team, timeout: .seconds(1_800), model: workspace.modelID(for: run.assignment, on: engine), memberChat: memberChat, progress: coordinator.watch(run, host: host))
            guard !last, let next = Delegation(reply: current.text, team: team) else { break }
            plan = next
        }
        return AgentReply(text: "派给了 \(names.joined(separator: "、"))。\n\n" + Delegation.closing(current.text), thread: current.thread)
    }

    /// Readers work side by side within the usual limit; those who may write files go one after another.
    func handOut(_ plan: Delegation, for run: Run) async throws -> [(member: Role, text: String?)] {
        var runs: [Role: UUID] = [:]
        func begin(_ item: Delegation.Item) {
            if let id = host.delegate(item, from: run) { runs[item.member] = id }
        }
        func busy(_ item: Delegation.Item) -> Bool { runs[item.member].map { workspace.progress(of: $0, by: item.member) != nil } ?? false }
        let trial = projects.first { $0.steps.contains { $0.work == .build && $0.run == run.id } }?.trial
        let writes = { (item: Delegation.Item) in
            if let trial { return trial.writers.contains(item.member.id) }
            return self.workspace.roles[item.member]?.access == .workspaceWrite
        }
        var writers = plan.items.filter(writes)
        plan.items.filter { !writes($0) }.forEach(begin)
        var writing: Delegation.Item?
        do {
            while true {
                if writing.map(busy) != true {
                    writing = writers.isEmpty ? nil : writers.removeFirst()
                    if let writing { begin(writing) }
                }
                if writing == nil, writers.isEmpty, !plan.items.contains(where: busy) { break }
                try await Task.sleep(for: .milliseconds(250))
            }
        } catch {
            // All at once: waiting for one must not give the next one time to go on.
            let stops = plan.items.compactMap { item in
                runs[item.member].flatMap { id in busy(item) ? Task { await coordinator.halt(id, by: item.member, note: "负责人的任务已停止。", host: host) } : nil }
            }
            for stop in stops { await stop.value }
            throw error
        }
        return plan.items.map { item in (item.member, runs[item.member].flatMap { workspace.outcome(of: $0) }) }
    }
}

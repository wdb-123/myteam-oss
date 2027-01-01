import Foundation
import MyteamCore

/// Short-lived state for a single run. Relay attempts reuse the same report
/// so a backup engine never dispatches completed subordinate work twice.
@MainActor final class MemberExecution {
    let host: any ExecutionHost
    let coordinator: RunCoordinator
    var workspace: Workspace { host.workspace }
    var business: Business { host.business }
    var projects: [Initiative] { business.initiatives ?? [] }
    var handoffReport: String?
    var lastFiles: [String]?

    init(host: any ExecutionHost, coordinator: RunCoordinator) {
        self.host = host
        self.coordinator = coordinator
    }

    /// What the next tool must know: the one before it may have stopped halfway.
    private static func resume(after engine: Engine, files: [String]?) -> String {
        let changed = (files ?? []).prefix(40).joined(separator: "、")
        return """
        \(engine.displayName) 刚才做这个任务时中断了，由你接着做完。它可能已经做了一部分\(changed.isEmpty ? "" : "，期间改动过的文件：" + changed)。
        先核对本地文件和远程环境的当前状态，已经完成的不要重做。发送、付款、发布、删除、部署这类操作，先确认有没有执行过，无法确认就停下说明，不要再做一次。
        """
    }

    private static func failure(_ error: Error, after failures: [(engine: Engine, message: String)]) -> Error {
        guard !Task.isCancelled, !(error is CancellationError) else { return error }
        guard failures.count > 1, let first = failures.first else {
            guard let quota = error as? QuotaExhausted else { return error }
            return ClientError("\(quota.engine.displayName) 额度已用完，也没有其他已登录的 AI 工具能接手。可在「AI 状态」登录另一个工具，以后会自动换过去。")
        }
        let rest = failures.dropFirst().map { "\($0.engine.displayName)：\($0.message)" }.joined(separator: "\n")
        return ClientError("\(first.engine.displayName)：\(first.message)\n已自动换工具再试，也没有完成。\n\(rest)")
    }

    func execute(_ run: Run, as role: Role, started: Date) async throws -> AgentAnswer {
        var task = run.assignment
        // The lid still puts a laptop to sleep; idling no longer does while someone works.
        let awake = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled, .suddenTerminationDisabled], reason: "成员正在执行任务")
        defer { ProcessInfo.processInfo.endActivity(awake) }
        let choices = workspace.lineup(for: task)
        let own = task.modelChoice?.engine ?? workspace.roles[role]?.engine ?? .codex
        // Cursor only enters folders the owner allowed it into.
        let lineup = choices.filter {
            $0 != .cursor || $0 == own || !host.usesLocalFile || workspace.roles[role]?.directory.map { host.isTrusted($0) } == true
        }
        let preferred = task.web == true ? lineup.first { coordinator.locate($0) != nil } ?? own : own
        let attachments = try (task.attachments ?? []).map { try host.attachedFile($0) }
        var requestedSwitch = false
        var tried: Set<Engine> = []
        var failures: [(engine: Engine, message: String)] = []
        // Skip an unavailable primary before starting a CLI.
        let first = host.availableEngine(for: task)
        let missing = coordinator.locate(preferred) == nil
        let unavailable = host.status[preferred].map { $0 != "已登录" } ?? false
        if let first, first != preferred {
            tried.formUnion(lineup.prefix { $0 != first })
        } else if missing || unavailable {
            tried.insert(preferred)
        }
        guard var (engine, tool) = await coordinator.nextEngine(lineup, tried: tried, preferred: preferred, chosen: task.modelChoice != nil) else {
            throw ClientError(task.web == true ? "没有找到能联网查资料的 Codex 或 Claude Code。" : "未找到项目目录或 \(preferred.rawValue) CLI。")
        }
        if engine != preferred {
            let reason = missing ? "未安装" : unavailable ? (host.status[preferred] ?? "未就绪") :
                coordinator.isExhausted(preferred) ? "额度已用完" : coordinator.isUnwell(preferred) ? "刚才没能执行" : "当前不可用"
            try host.recordHandoff(run, from: preferred, to: engine, because: reason, started: nil, files: nil)
        }
        while true {
            try Task.checkCancellation()
            coordinator.working[role] = engine
            tried.insert(engine)
            if let branch = task.branch {
                let (message, thread) = try workspace.branchExecution(for: task, allowArchive: AgentClient.supportsBranchArchive(engine))
                if message.references?.contains(where: { $0.id.hasPrefix("branch:") }) == true {
                    await host.waitForSaves()
                    try Task.checkCancellation()
                    guard workspace.roles[role]?.current?.id == run.id else { throw ClientError("分支未保存，已取消执行。") }
                }
                guard engine == branch.choice.engine, let seat = workspace.roles[role]?.chatSeat(task.modelChoice) else {
                    throw ClientError("分支的接手工具已变更。")
                }
                let directory = branch.directory
                let trusted = host.isTrusted(directory)
                if engine == .cursor, host.usesLocalFile, !trusted {
                    throw ClientError("请先在连接设置中允许 Cursor 访问该项目。")
                }
                let before = seat.access == .workspaceWrite ? await FileSnapshot.capture(directory) : nil
                let reply = try await AgentClient(engine: engine, executable: tool, trusted: trusted)
                    .run(message, directory: directory, thread: thread, access: seat.access, files: attachments,
                         handbook: seat.handbook, lessons: workspace.lessonBrief(for: role, directory: directory, task: task.instruction), referenceDatabase: host.referenceDatabase,
                         model: branch.choice.id, memberChat: true, progress: coordinator.watch(run, host: host))
                if let before, let after = await FileSnapshot.capture(directory) { lastFiles = before.changes(to: after) }
                return AgentAnswer(isolated: true, engine: engine, reply: reply, sync: nil,
                                   origin: nil, memory: nil, files: lastFiles)
            }
            if let (item, trial, work, delegated) = try trialContext(run) {
                return try await executeTrial(run, item: item, trial: trial, work: work, delegated: delegated, engine: engine, tool: tool)
            }
            let project = projects.first { $0.steps.contains { $0.run == run.id } }
            let parent = project == nil ? workspace.projectParent(of: run, in: projects) : nil
            if project == nil, parent == nil, workspace.reviewMethod(for: task) != nil, task.readOnly == true {
                let client = AgentClient(engine: engine, executable: tool)
                let result = try await client.reviewSkills(task, in: workspace, history: business.skillRuns ?? [], projects: projects)
                let record = SkillRun(run: run, methods: workspace.capabilities(for: task), engine: engine,
                                      usage: result.usage, comparison: result.comparison, review: true)
                return AgentAnswer(engine: engine, reply: AgentReply(text: result.text, thread: UUID()),
                              sync: nil, origin: nil, memory: nil, files: nil, skillRun: record)
            }
            let finished = handoffReport
            if let finished { task = run.assignment.adding("同事已经做完，不要再派活，直接核对并汇总：\n" + finished) }
            let alone = task.readOnly == true
            let memberChat = project == nil && parent == nil && !alone && task.web != false
            let step = project?.steps.first { $0.run == run.id }?.work
            let skillStep: Initiative.Work? = parent == nil ? step : .build
            let reviewing = step != nil && step != .build && step != .operations
            let ownerTask = memberChat && workspace.canRequestHandoff(run)
            let canSwitch = ownerTask && !requestedSwitch && finished == nil
            let candidates = ownerTask ? workspace.collaborators(for: run) : (project != nil ? workspace.hands(of: role) : [])
            let team = finished == nil && !alone && !reviewing ? candidates.filter {
                step != .build || $0 != workspace.projectMember(for: .operations, in: project)
            } : []
            guard let seat = workspace.roles[task.role]?.chatSeat(task.modelChoice).seat(on: engine) else { throw ClientError("员工记录已变更。") }
            await host.resolveSource(seat)
            let context = try host.context(for: seat)
            if engine == .cursor, host.usesLocalFile, !host.isTrusted(context.directory) {
                throw ClientError("Cursor 还没得到你的允许，不能进入这个项目文件夹。请点「AI 状态」→「连接设置」，勾选后确认，再重试。")
            }
            var sync: CodexDelta?
            if !alone, let source = context.source, let branch = context.thread {
                coordinator.syncStatus[role] = "正在同步"
                sync = try await CodexHistory.delta(source:source.id,branch:branch,checkpoint:seat.syncedTurn)
                coordinator.syncStatus[role] = "已带入 \(sync?.messages.count ?? 0) 条"
            }
            let access = alone || reviewing ? EmployeeAccess.readOnly : seat.access
            let before = access == .workspaceWrite ? await FileSnapshot.capture(context.directory) : nil
            /// Files moved while this tool ran. Another writer in the same folder may be included.
            func changedFiles() async -> [String]? {
                guard let before, let after = await FileSnapshot.capture(context.directory) else { return nil }
                return before.changes(to: after)
            }
            let demand = task.memoryDemand
            let includeMemory = !task.isSmallTalk && (demand != .continuation || task.looksUp)
            if includeMemory { host.receiveNotes() }
            let client = AgentClient(engine: engine, executable: tool, trusted: host.isTrusted(context.directory))
            var recall = workspace.recall(for: task, business: business)
            if role.duty == "HR" { recall?.includeTokenReport(host.tokenBook, for: role) }
            // Never advance the delivered-memory checkpoint for material merely available for lookup.
            let onDemand = memberChat && recall != nil && client.canLookup
            let memory = !includeMemory || onDemand ? nil : workspace.memoryBrief(for: role, on: engine, skipping: task.skipped ?? [],
                includeOpen: context.thread == nil || demand == .history || alone)
            // Read-only work and reviews may look history up too. A greeting, a branch or an
            // explicitly scoped task must never inherit extra conversation excerpts.
            // A stand-in has none of what the user did with the preferred tool directly, so it may always look that up.
            let takingOver = requestedSwitch || (engine != own && !alone)
            let discover = task.looksUp && (takingOver || memberChat || demand != .continuation) && (task.skipped ?? []).isEmpty && (task.references ?? []).isEmpty &&
                business.level(.talks, for: role.duty) != .none
            if discover || (engine == .claude && !(task.references ?? []).isEmpty) {
                if demand == .history {
                    await host.keepConversations(atMostEvery: 2)
                    try Task.checkCancellation()
                }
                await host.waitForSaves()
                try Task.checkCancellation()
            }
            let company = task.isSmallTalk ? "" : try host.companyBackground(for: role, task: task, onDemand: onDemand)
            var origin: OriginHistory?
            if !alone, let link = workspace.origin(for: role, on: engine) {
                coordinator.syncStatus[role] = "正在带入原对话"
                // Losing it silently would leave the member with half a memory, so the task stops instead.
                do { origin = try await CodexHistory.origin(link.source, after: link.checkpoint) }
                catch { throw ClientError("没能读到 \(role.shortName) 关联的 Codex 原对话，\(engine.rawValue) 接手会缺少之前的内容，所以没有继续。请检查 Codex 会话，或在员工窗口重新关联。") }
            }
            var delegating = false
            do {
                let leads = role.duty == "研发" && !alone && !reviewing
                let methods = workspace.capabilities(for: task, projectWork: skillStep, canWrite: access == .workspaceWrite)
                if let skillStep { task = task.adding(skillStep.riskCheck) }
                let called = finished == nil ? try host.pluginSkills(for: task) : []
                let excerpt = ownerTask && finished == nil ? workspace.namedConversation(for: task, business: business) : nil
                let input = excerpt.map { task.adding($0) } ?? task
                var multipleCalls = false
                var reply = try await client
                    .run(input, directory: context.directory, thread: alone ? nil : context.thread, source: alone ? nil : context.source, access: access,
                         files: attachments, sync: sync, memory: memory,
                         handoff: alone ? nil : workspace.handoff(for: role, on: engine, continuing: task, origin: origin),
                         capabilities: methods.map { $0.filling(host.guideFacts.merging(workspace.methodFacts(for: task.instruction)) { old, _ in old }) } + called, handbook: workspace.roles[role]?.handbook,
                         lessons: workspace.lessonBrief(for: role, directory: context.directory, task: task.instruction),
                         company: company, records: Governance.instruction(for: role, business: business),
                         lead: leads, team: team, timeout: alone ? .seconds(1_200) : leads && access == .workspaceWrite ? .seconds(1_800) : .seconds(600),
                         referenceDatabase: host.referenceDatabase, discoverConversations: discover, takingOver: takingOver, recall: recall,
                         routines: MemberRoutines(member: role.id, routines: business.routines ?? []),
                         model: workspace.modelID(for: task, on: engine), memberChat: memberChat, allowHandoff: canSwitch, live: memberChat ? coordinator.inputs[role] : nil,
                         progress: coordinator.watch(run, host: host))
                if canSwitch, let request = AgentHandoff(reply: reply.text) {
                    let target = request.engine
                    guard !tried.contains(target), let executable = coordinator.locate(target) else {
                        throw ClientError("无法转交给 \(target.displayName)，该工具本轮已用过或尚未安装。")
                    }
                    guard target.supportsImages || !attachments.contains(where: { $0.ref.visual }) else {
                        throw ClientError("\(target.displayName) 无法接收这次的图片，未转交。")
                    }
                    let files = await changedFiles()
                    try Task.checkCancellation()
                    guard workspace.canRequestHandoff(run) else { throw CancellationError() }
                    try host.recordHandoff(run, from: engine, to: target, because: "按你的要求转交", started: started, files: files)
                    task = task.adding("""
                    已从 \(engine.displayName) 切换到 \(target.displayName)，本次转交已完成。请直接接着做，不要重复转交。
                    同事交接资料，仅供参考，以用户本轮原话为准：
                    \(request.note)
                    """)
                    requestedSwitch = true
                    (engine, tool) = (target, executable)
                    continue
                }
                if !team.isEmpty, let plan = Delegation(reply: reply.text, team: team) {
                    multipleCalls = true
                    delegating = true
                    reply = try await manage(plan, for: run, team: team, reply: reply, engine: engine, tool: tool, context: context, access: seat.access, memberChat: memberChat)
                } else if leads, let squad = Squad(reply: reply.text) {
                    multipleCalls = true
                    reply = try await lead(squad, for: task, reply: reply, engine: engine, tool: tool, context: context, access: seat.access, memberChat: memberChat, progress: coordinator.watch(run, host: host))
                }
                if (step == .proposal || step == .research), ProjectTrial.needsReview(reply.text) {
                    multipleCalls = true
                    reply = try await AgentClient(engine: engine, executable: tool, trusted: host.isTrusted(context.directory))
                        .run(Assignment(role: role, instruction: ProjectTrial.resolve + "\n使用本地资料完成正文，立项由系统单独确认。"),
                             directory: context.directory, thread: reply.thread, access: .readOnly,
                             model: workspace.modelID(for: task, on: engine), progress: coordinator.watch(run, host: host))
                }
                coordinator.markWell(engine)
                // A final reply alone would undercount a delegated or retried task.
                let usage = multipleCalls || tried.count > 1 || finished != nil ? nil : reply.usage
                let item = methods.isEmpty && skillStep == nil ? nil : SkillRun(run: run, methods: methods, engine: engine, modelID: workspace.modelID(for: task, on: engine), usage: usage,
                    projectID: (project ?? parent)?.id, work: skillStep)
                return AgentAnswer(engine: engine, reply: reply, sync: sync, origin: origin, memory: memory,
                              files: await changedFiles(), skillRun: item,
                              measured: !multipleCalls && tried.count == 1 && finished == nil && !alone && !reviewing)
            } catch {
                let files = await changedFiles()
                lastFiles = files
                let quota = error as? QuotaExhausted
                if let quota { coordinator.markExhausted(quota) }
                let message = error.localizedDescription
                let cause: StopCause = quota != nil ? .quota : error is Stalled ? .unresponsive : StopCause.classify(message)
                failures.append((engine, message))
                // Colleagues may already be at work for this task; only their finished report makes a second start safe.
                guard !Task.isCancelled, !(error is CancellationError), !delegating || handoffReport != nil,
                      StopCause.anotherToolHelps(message),
                      let next = await coordinator.nextEngine(lineup, tried: tried, preferred: preferred) else {
                    throw Self.failure(error, after: failures)
                }
                try Task.checkCancellation()
                if cause.affectsTool { coordinator.markUnwell(engine) }
                try host.recordHandoff(run, from: engine, to: next.0, because: cause.handoverReason, started: started, files: files)
                if !alone { task = task.adding(Self.resume(after: engine, files: files)) }
                (engine, tool) = next
            }
        }
    }
}

import Foundation

extension Workspace {
    /// Preferred tool first, then the stand-ins that are able and allowed to do this task.
    public func lineup(for task: Assignment) -> [Engine] {
        guard let state = roles[task.role] else { return [] }
        // A branch continues one tool's own conversation.
        if let branch = task.branch { return [branch.choice.engine] }
        let images = task.attachments?.contains(where: \.visual) == true
        // The chosen or usual tool, the order the owner set, then whatever else is there: a failure never ends the task
        // while another tool can do it.
        let first = task.modelChoice?.engine ?? state.engine
        var all = [first]
        for engine in [state.engine] + state.backups.map(\.engine) + [.claude, .codex, .cursor]
        where !all.contains(engine) && (!images || engine.supportsImages) { all.append(engine) }
        guard task.web == true else { return all }
        // Cursor refuses web search while it is read-only. The form tells the user who steps in.
        let able = all.filter(\.searchesWeb)
        return able.isEmpty ? [.codex, .claude] : able
    }

    /// Keep the task running with another tool, and tell the user why.
    public mutating func handOver(_ run: Run, from engine: Engine, to next: Engine, because reason: String = "额度已用完", started: Date? = nil, files: [String]? = nil) {
        let role = run.assignment.role
        guard live, let state = roles[role], state.current?.id == run.id else { return }
        let attempt = UUID()
        record(run, .stopped, id: attempt, as: state.seat(on: engine), started: started, files: files)
        let notice = "\(engine.rawValue) \(reason)，由 \(next.rawValue) 带着对话记录接手，任务继续。"
        roles[role]?.history.append(notice)
        events.append(GroupEvent(kind: .report(role, notice, nil), run: attempt))
    }

    public mutating func dismiss(_ decision: Decision) {
        guard let i = decisions.firstIndex(where: { $0.id == decision.id && $0.status == .open }) else { return }
        decisions[i].status = .dismissed
    }

    /// Send the answer straight to the member who asked. Queued if they are busy.
    public mutating func answer(_ decision: Decision, with text: String, material: [SearchHit] = [], context: String? = nil, choice: ModelChoice? = nil) throws -> [Run] {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let i = decisions.firstIndex(where: { $0.id == decision.id && $0.status == .open }) else {
            throw ClientError("这个问题已处理，或回答为空。")
        }
        guard let role = employees.first(where: { $0.id == decision.employeeID }), let state = roles[role], !state.isCached else {
            throw ClientError("\(decision.employee) 不在岗，请先调回再回答。")
        }
        guard state.directory == decision.project else { throw ClientError("\(role.title) 已换到其他项目，请换回后再回答，或忽略这个问题。") }
        let hire = HireRequest(question: decision.question)
        let skill = CapabilityRequest(question: decision.question)
        let message = skill.map { "关于「\($0.name)」能力草案：\(text)\n请据此修改，重新给出完整草案。" } ?? hire.map { "关于\($0.notice)：\(text)\n请据此修改，重新给出完整档案。" } ?? "你之前提出的问题：\(decision.question)\n我的决定：\(text)\n请据此继续。"
        let context = context ?? hire?.question ?? skill?.question
        guard case .dispatch = plan(message, to: role) else { throw ClientError("暂时无法发送给 \(role.title)。") }
        if !material.isEmpty { events.append(GroupEvent(kind: .clarify("按你的批准查了公开资料，共 \(material.count) 条，已交给 \(role.title) 分析。"), hits: material)) }
        let started = submit(message, to: role, material: material, context: context, choice: choice)
        // A profile under revision stays open. The new version replaces it.
        if hire == nil, skill == nil {
            decisions[i].status = .answered
            decisions[i].answer = text
        }
        return started
    }

    private mutating func record(_ run: Run, _ outcome: RunRecord.Outcome, id: UUID? = nil, as state: RoleState,
                                 started: Date?, files: [String]?, cause: StopCause? = nil) {
        let role = run.assignment.role
        guard live, let directory = state.directory else { return }
        runs.append(RunRecord(id: id ?? run.id, employeeID: role.id, employee: role.title, engine: state.engine, directory: directory,
                              thread: state.thread, started: started, finished: Date(), outcome: outcome,
                              instruction: run.assignment.instruction, files: files, reason: outcome == .stopped ? cause : nil))
    }

    /// Memories a member suggested through the memory interface. Unlike its memory block they wait for the user,
    /// because the tool call can be driven by whatever the member read during the task.
    private mutating func hold(_ proposals: [MemberProposal], from run: Run, as state: RoleState) {
        let role = run.assignment.role
        guard let directory = state.directory else { return }
        for item in proposals.prefix(MemberRecall.proposalLimit)
        where !memories.contains(where: { !$0.hidden && $0.project == directory && $0.kind == item.kind && $0.text == item.text }) {
            memories.append(ProjectMemory(seq: (memories.last?.seq ?? 0) + 1, project: directory, kind: item.kind, text: item.text,
                                          employeeID: role.id, employee: role.title, engine: state.engine, thread: state.thread,
                                          run: run.id, created: Date(), pending: true))
        }
    }

    private mutating func store(_ notes: [MemoryNotes.Note], from run: Run, as state: RoleState) {
        let role = run.assignment.role
        guard let directory = state.directory else { return }
        // A daily task files its notes under its own name, not in the project the member happens to sit in.
        let shelf = Routine.shelf(for: run.assignment), place = shelf ?? directory
        let concerned = concerns(role)
        for note in notes {
            // A member's own lesson waits for the user and never becomes team memory.
            if note.lesson != nil { continue }
            if let topic = note.topic {
                propose(note.text, topic: topic, by: role, engine: state.engine, thread: state.thread, run: run.id)
                continue
            }
            // A member can only close what their own job sees.
            for i in memories.indices where note.replaces.contains(memories[i].seq) && (memories[i].project == directory || memories[i].project == shelf) && concerned(memories[i]) { memories[i].retired = true }
            guard !memories.contains(where: { !$0.hidden && !$0.retired && $0.project == place && $0.kind == note.kind && ProjectMemory.same($0.text, note.text) }) else { continue }
            memories.append(ProjectMemory(seq: (memories.last?.seq ?? 0) + 1, project: place, kind: note.kind, text: note.text,
                                          employeeID: role.id, employee: role.title, engine: state.engine, thread: state.thread,
                                          run: run.id, created: Date(), readers: note.readers))
        }
        // Progress goes stale. Each member keeps its latest few per project; older ones are archived, not deleted.
        let open = memories.indices.filter { memories[$0].kind == .progress && memories[$0].employeeID == role.id
            && memories[$0].project == place && !memories[$0].hidden && !memories[$0].retired }
        for i in open.dropLast(ProjectMemory.progressKept) { memories[i].retired = true }
    }

    @discardableResult
    public mutating func submit(_ message: String, attachments: [ChatAttachment] = [], to recipient: Role? = nil, material: [SearchHit] = [],
                                context: String? = nil, automatic: Bool = false, web: Bool? = nil, skipping: [String: [Int]] = [:], by: String? = nil, parent: UUID? = nil, references: [ConversationReference] = [], choice: ModelChoice? = nil,
                                branch: ConversationBranch? = nil, history: BranchHistory? = nil) -> [Run] {
        guard !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let decision = plan(message, attachments: attachments, to: recipient, choice: automatic ? nil : choice)
        if let branch {
            guard live, !automatic, let recipient, branch.employeeID == recipient.id,
                  roles[recipient]?.directory == branch.directory, choice == branch.choice,
                  case .dispatch(let tasks) = decision, tasks.count == 1, tasks.first?.role == recipient,
                  history != nil || events.contains(where: {
                      if case .dispatch(let tasks) = $0.kind { return tasks.first?.branch == branch && tasks.first?.branchHistory != nil }
                      return false
                  }) else { return [] }
        }
        if recipient != nil, case .clarify = decision { return [] }
        if !automatic { events.append(GroupEvent(kind: .user(message), sentAt: Date(), branchID: branch?.id)) }
        switch decision {
        case let .clarify(reason):
            events.append(GroupEvent(kind: .clarify(reason)))
            return []
        case .dispatch(var assignments):
            if let branch {
                assignments[0].branch = branch
                assignments[0].branchHistory = history
            } else if !automatic, assignments.count == 1, assignments[0].role.duty == "HR",
               context == nil, material.isEmpty, attachments.isEmpty, references.isEmpty {
                assignments[0].transfers = Transfer.orders(assignments[0].instruction, roster: employees)
            }
            if !material.isEmpty { for i in assignments.indices { assignments[i].material = material } }
            if let context { for i in assignments.indices { assignments[i].context = context } }
            if let web { for i in assignments.indices { assignments[i].web = web ? true : nil; assignments[i].readOnly = true } }
            if assignments.count > 1 {
                let roster = assignments.map { "\($0.role.title)：\($0.instruction.prefix(180))" }.joined(separator: "\n")
                for i in assignments.indices {
                    let others = assignments.enumerated().filter { $0.offset != i }.map { "\($0.element.role.title)" }.joined(separator: "、")
                    let brief = "这是一组协作任务。其他成员：\(others)。本成员只负责自己的交付，完成后写明结论、依据、文件位置和未完成项，供同组成员和用户汇总。\n同组任务：\n\(roster)"
                    assignments[i].context = [assignments[i].context, brief].compactMap { $0 }.joined(separator: "\n\n")
                }
            }
            for i in assignments.indices { assignments[i].skipped = skipping[assignments[i].role.id] }
            if !references.isEmpty { for i in assignments.indices { assignments[i].references = references } }
            for i in assignments.indices where branch == nil && reviewMethod(for: assignments[i]) != nil { assignments[i].readOnly = true }
            // A busy member gets the owner's words as one 补充 bundle, not as another queued turn.
            // Addressed to them: their own chat, or an @mention of them in the group.
            let addressed = recipient ?? (assignments.count == 1 && SecretaryRouter(roster: employees, secretary: secretary)
                .mention(in: message.trimmingCharacters(in: .whitespacesAndNewlines))?.name == assignments[0].role.title ? assignments[0].role : nil)
            if live, !automatic, by == nil, parent == nil, branch == nil, let addressed, assignments.count == 1,
               assignments[0].role == addressed, roles[addressed]?.current != nil, Self.joinsBundle(assignments[0]),
               bundle(of: addressed).map({ $0.assignment.modelChoice == assignments[0].modelChoice }) ?? true {
                let event = UUID()
                let id = join(assignments[0], event: event, to: addressed)
                events.append(GroupEvent(id: event, kind: .dispatch(assignments), direct: true, runs: [id]))
                return []
            }
            let handed = assignments.map(Run.init)
            events.append(GroupEvent(kind: .dispatch(assignments),direct:recipient == nil || automatic ? nil : true,automatic:automatic ? true : nil,runs:handed.map(\.id),by:by,parent:parent,branchID:branch?.id))
            var started: [Run] = []
            for run in handed {
                let assignment = run.assignment
                roles[assignment.role]?.history.append("收到：\(assignment.instruction)")
                if roles[assignment.role]?.current == nil {
                    roles[assignment.role]?.current = run
                    started.append(run)
                } else {
                    roles[assignment.role]?.pending.append(run)
                    roles[assignment.role]?.history.append("已排队，当前任务继续运行。")
                }
            }
            return started
        }
    }

    @discardableResult
    public mutating func finish(_ run: Run, summary: String, on engine: Engine? = nil, thread: UUID? = nil, sync: CodexDelta? = nil, origin: OriginHistory? = nil,
                                memory: MemoryBrief? = nil, started: Date? = nil, files: [String]? = nil, filed: String? = nil, isolated: Bool = false,
                                proposals: [MemberProposal] = []) -> Run? {
        let role = run.assignment.role
        guard let member = roles[role], member.current?.id == run.id else { return nil }
        roles[role]?.retry = nil
        let previousDecisions = decisions.count
        var text = "演示完成：\(summary)"
        if live {
            let parts = MemoryNotes.split(summary)
            text = parts.text + (filed.map { "\n\n**已归档：** \($0)" } ?? "")
            let edit = MemoryNotes.cut(parts.text.trimmingCharacters(in: .whitespacesAndNewlines), "myteam-transfer")
            if !isolated && (edit != nil || run.assignment.transfers != nil) {
                do { text = try transfer(run, body: edit?.inner ?? "") }
                catch { text = "未调岗，所有员工卡片保持原样。" + error.localizedDescription }
            }
            var seat = member.seat(on: engine ?? member.engine)
            seat.thread = thread
            if let sync, sync.branch == thread, sync.source == seat.linkedSource { seat.syncedTurn = sync.through }
            if let origin, !seat.engine.supportsLinkedHistory { seat.syncedTurn = origin.through }
            if let memory { seat.readMemory = memory.through; seat.owedMemory = memory.owed.isEmpty ? nil : memory.owed }
            record(run, .completed, as: seat, started: started, files: files)
            let editing = isolated || edit != nil || run.assignment.transfers != nil
            let notes = editing ? nil : parts.notes
            if !isolated { store(notes ?? (Routine.shelf(for: run.assignment) == nil ? MemoryNotes.fallback(task: run.assignment.instruction, reply: text) : []), from: run, as: seat) }
            if !isolated && !editing { hold(proposals, from: run, as: seat) }
            // A daily task has its own conversation, so web pages never enter the one that may change files.
            roles[role] = isolated || run.assignment.readOnly == true ? member : seat.seat(on: member.engine)
            // A temporary provider must not erase the primary model when returning the seat.
            roles[role]?.preferredModelID = member.preferredModelID
            roles[role]?.retry = nil
            // After the seat is put back, which would otherwise undo it.
            if let notes, !isolated { hold(notes, for: role, said: run.assignment.instruction, project: member.directory) }
            for hire in parts.hires where !editing {
                guard let directory = member.directory else { break }
                for i in decisions.indices where decisions[i].status == .open && decisions[i].employeeID == role.id
                    && (HireRequest(question: decisions[i].question)?.name == hire.name || decisions[i].question == run.assignment.context) { decisions[i].status = .dismissed }
                text += "\n\n**等你决定：** " + hire.notice
                decisions.append(Decision(id: UUID(), employeeID: role.id, employee: role.title, project: directory,
                                          question: hire.question, options: [], created: Date()))
            }
            for skill in parts.skills where !editing {
                guard let directory = member.directory else { break }
                switch skill.flatMap({ item in Result { try check(item); return item }.mapError { $0 as? ClientError ?? ClientError($0.localizedDescription) } }) {
                case .failure(let problem): text += "\n\n**能力草案没有通过检查：** " + problem.localizedDescription
                case .success(let skill):
                    if reviewMethod(for: run.assignment) != nil, openDecisions.contains(where: {
                        guard let pending = CapabilityRequest(question: $0.question) else { return false }
                        return CapabilityShelf.same(pending.name, pending.duty, skill)
                    }) {
                        text += "\n\n同名草案仍在审核，保留原草案。"
                        continue
                    }
                    // A newer draft replaces the one it came from and any with the same name.
                    for i in decisions.indices where decisions[i].status == .open {
                        guard let old = CapabilityRequest(question: decisions[i].question) else { continue }
                        if old.name == skill.name && old.duty == skill.duty || decisions[i].question == run.assignment.context { decisions[i].status = .dismissed }
                    }
                    text += "\n\n**等你决定：** " + skill.notice
                    decisions.append(Decision(id: UUID(), employeeID: role.id, employee: role.title, project: directory,
                                              question: skill.question, options: [], created: Date()))
                }
            }
            if run.assignment.branch == nil, let ask = parts.ask, let directory = member.directory {
                text += "\n\n**等你决定：** " + ask.question
                if !openDecisions.contains(where: { $0.employeeID == role.id && $0.project == directory && $0.question == ask.question }) {
                    decisions.append(Decision(id: UUID(), employeeID: role.id, employee: role.title, project: directory,
                                              question: ask.question, options: ask.options, created: Date()))
                }
            }
        }
        var routing: GroupEvent.Routing?
        if live, run.assignment.branch == nil, let directory = roles[role]?.directory {
            let first = run.assignment.instruction.components(separatedBy: "\n\n").first ?? ""
            let topics = SecretaryRouter.terms(String(first.prefix(512)))
            routing = .init(directory: directory, topics: topics)
            remember(role, topics: topics)
        }
        // A member that answered the owner's mid-task words only in its result: that answer is its own reply.
        if live, run.assignment.branch == nil, let split = LiveInput.answer(in: text), !split.rest.isEmpty {
            answerInterjection(split.answer, by: role)
            text = split.rest
        }
        roles[role]?.history.append(text)
        var reply = GroupEvent(kind: .report(role, text, nil), routing: routing, run: live ? run.id : nil, branchID: run.assignment.branch?.id)
        if decisions.count > previousDecisions {
            reply.decisionIDs = decisions.dropFirst(previousDecisions).map(\.id)
        }
        events.append(reply)
        let following = roles[role]?.pending.isEmpty == false ? roles[role]?.pending.removeFirst() : nil
        roles[role]?.delivered = nil
        roles[role]?.applyPendingSwitch()
        roles[role]?.current = following
        return following
    }

    public enum Progress: Equatable, Sendable { case running, queued }
    public func progress(of run: UUID, by role: Role) -> Progress? {
        guard let state = roles[role] else { return nil }
        if state.current?.id == run { return .running }
        return state.pending.contains { $0.id == run } ? .queued : nil
    }

    /// Takes back a task that has not started. The others keep their places.
    @discardableResult
    public mutating func withdraw(_ run: UUID, from role: Role, reason: String = "已撤回，还没有开始执行。") -> Bool {
        guard let i = roles[role]?.pending.firstIndex(where: { $0.id == run }) else { return false }
        let branch = roles[role]?.pending.remove(at: i).assignment.branch
        roles[role]?.history.append(reason)
        events.append(GroupEvent(kind: .report(role, reason, nil), run: live ? run : nil, branchID: branch?.id))
        return true
    }

    /// Stops one task that the user did not want. Waiting tasks were asked for separately and go on.
    public mutating func halt(_ run: Run, reason: String, on engine: Engine? = nil, started: Date? = nil, files: [String]? = nil,
                              cause: StopCause? = nil) -> Run? {
        let role = run.assignment.role
        guard let member = roles[role], member.current?.id == run.id else { return nil }
        let queue = member.pending
        roles[role]?.pending = []
        stop(run, reason: reason, on: engine, started: started, files: files, cause: cause)
        guard let next = queue.first else { return nil }
        roles[role]?.current = next
        roles[role]?.pending = Array(queue.dropFirst())
        return next
    }

    /// The saved assignment belongs to one stopped run, never a later message with similar text.
    package func retryTask(_ id: UUID, for role: Role) -> Assignment? {
        guard live, let seat = roles[role], let task = seat.retry, !seat.isCached,
              seat.current == nil, seat.pending.isEmpty, task.role == role,
              let last = runs.last(where: { $0.employeeID == role.id }), last.id == id,
              last.outcome == .stopped, last.reason != .owner, last.reason != .replaced,
              last.instruction == task.instruction,
              let dispatch = events.last(where: { $0.runs?.contains(id) == true }),
              dispatch.automatic != true, dispatch.parent == nil, dispatch.routineOccurrence == nil else { return nil }
        return task
    }

    /// On a retry only the default tool may be overridden, never the payload.
    package func matchesRetry(_ id: UUID, task: Assignment) -> Bool {
        guard let original = retryTask(id, for: task.role) else { return false }
        if original == task { return true }
        guard let choice = task.modelChoice else { return false }
        return original.selecting(choice.engine) == task
    }

    package mutating func retryStopped(_ id: UUID, task: Assignment, skipping: [Int]) throws -> Run {
        let role = task.role
        guard matchesRetry(id, task: task),
              case .dispatch(let checked) = plan(task.instruction, attachments: task.attachments ?? [], to: role, choice: task.modelChoice),
              checked.count == 1, checked.first?.role == role else { throw ClientError("任务或项目已变化，请核对后重新发送。") }
        var original = task
        if !skipping.isEmpty { original.skipped = Array(Set((original.skipped ?? []) + skipping)).sorted() }
        let run = Run(original)
        roles[role]?.retry = nil
        roles[role]?.current = run
        roles[role]?.history.append("收到：" + original.instruction)
        events.append(GroupEvent(kind: .user(original.instruction), sentAt: Date(), branchID: original.branch?.id))
        events.append(GroupEvent(kind: .dispatch([original]), direct: true, runs: [run.id], branchID: original.branch?.id))
        return run
    }

    /// Abort a whole role queue. Never replay a follow-up against unknown state.
    public mutating func stop(_ run: Run, reason: String, on engine: Engine? = nil, started: Date? = nil, files: [String]? = nil,
                              cause: StopCause? = nil) {
        let role = run.assignment.role
        guard let member = roles[role], member.current?.id == run.id else { return }
        record(run, .stopped, as: member.seat(on: engine ?? member.engine), started: started, files: files,
               cause: cause ?? (reason.hasPrefix("已停止") ? .owner : StopCause.classify(reason)))
        let count = roles[role]?.pending.count ?? 0
        let notice = reason + (count > 0 ? "；另有 \(count) 项未执行，原文保留在角色会话。" : "")
        roles[role]?.current = nil
        roles[role]?.applyPendingSwitch()
        roles[role]?.delivered = nil
        roles[role]?.pending.removeAll()
        roles[role]?.retry = run.assignment
        roles[role]?.history.append(notice)
        events.append(GroupEvent(kind: .report(role, notice, nil), run: live ? run.id : nil, branchID: run.assignment.branch?.id))
    }

    public mutating func recover() {
        completed.removeAll()
        restoreTopics()
        for role in employees {
            if let run = roles[role]?.current { stop(run, reason: "上次退出时未收到结果，未自动重发", cause: .interrupted) }
        }
    }
}

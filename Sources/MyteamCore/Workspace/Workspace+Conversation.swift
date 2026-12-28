import Foundation

extension Workspace {
    /// The Codex conversation a member grew out of. Codex inherits it by itself; other tools have to be given it.
    public func origin(for role: Role, on engine: Engine) -> (source: UUID, checkpoint: String?)? {
        guard live, !engine.supportsLinkedHistory, let member = roles[role], let directory = member.directory,
              let source = member.linkedSource ?? member.sessions.first(where: { $0.engine.supportsLinkedHistory && $0.directory == directory })?.source else { return nil }
        return (source, member.seat(on: engine).syncedTurn)
    }

    /// The member's conversation in one project, across all tools.
    /// "New session" starts a conversation over for the tools. The record of what happened keeps everything.
    func turns(of role: Role, in directory: String, everything: Bool = false) -> [MemberTurn] {
        let start = everything ? 0 : roles[role]?.freshStart?[directory] ?? 0
        let records = Dictionary(runs.lazy.filter { $0.employeeID == role.id }.map { ($0.id, $0) }) { a, _ in a }
        var waiting: [String] = []
        var result: [MemberTurn] = []
        for (index, event) in events.enumerated() where event.branchID == nil {
            switch event.kind {
            case .dispatch(let tasks):
                waiting += tasks.filter { $0.role == role }.map(\.instruction)
            case .report(let owner, let text, let artifact) where owner == role:
                if let id = event.run {
                    if index >= start, let run = records[id], run.directory == directory {
                        result.append(MemberTurn(instruction: run.instruction, reply: text, run: run))
                    }
                } else if let routing = event.routing {
                    // Older replies carry no run. One queue per member, so they answer in order.
                    guard !waiting.isEmpty else { continue }
                    let task = waiting.removeFirst()
                    if index >= start, routing.directory == directory {
                        result.append(MemberTurn(instruction: task, reply: text, run: nil))
                    }
                } else if let artifact, let old = artifact.exchange(in: directory, reply: text) {
                    // The first versions kept the task and the whole reply in a report.
                    let task = waiting.isEmpty ? old.task : waiting.removeFirst()
                    if index >= start { result.append(MemberTurn(instruction: task, reply: old.reply, run: nil)) }
                } else { waiting.removeAll() }
            default: continue
            }
        }
        return result
    }

    /// Everything said since this tool last completed a task in the member's conversation.
    public func handoff(for role: Role, on engine: Engine? = nil, continuing task: Assignment? = nil, origin: OriginHistory? = nil) -> Handoff? {
        guard live, let member = roles[role], let directory = member.directory else { return nil }
        let seat = member.seat(on: engine ?? member.engine)
        var unseen = turns(of: role, in: directory)
        if let thread = seat.thread {
            if let last = unseen.lastIndex(where: { $0.run?.engine == seat.engine && $0.run?.thread == thread && $0.run?.outcome == .completed }) {
                unseen.removeFirst(last + 1)
            } else {
                // A conversation older than the run records: its own thread already holds the unlinked turns.
                unseen.removeAll { $0.run == nil }
            }
        }
        return Handoff(unseen, continuing: task?.instruction, origin: origin)
    }

    /// Display only: never change the roster order used for routing or scheduling.
    public var recentRecipients: [String] {
        var seen = Set<String>()
        var ids: [String] = []
        for event in events.reversed() {
            guard event.automatic != true, case .dispatch(let assignments) = event.kind else { continue }
            for assignment in assignments where seen.insert(assignment.role.id).inserted {
                ids.append(assignment.role.id)
            }
        }
        return ids
    }

    public func activeByConversation(_ recent: [String]) -> [Role] {
        let roster = active
        var remaining = Dictionary(uniqueKeysWithValues: roster.map { ($0.id, $0) })
        let contacted = recent.compactMap { remaining.removeValue(forKey: $0) }
        return contacted + roster.filter { remaining[$0.id] != nil }
    }

    /// Project the recorded recipients, never re-route historical messages.
    /// submit appends a user request immediately followed by dispatch or clarification.
    public func groupEvents(for member: Role?) -> [GroupEvent] {
        guard let member else { return events.filter { $0.branchID == nil } }
        let secretary = member == .secretary
        var result: [GroupEvent] = []
        var request: GroupEvent?
        for event in events where event.branchID == nil {
            switch event.kind {
            case .user:
                if event.secretaryReplyID != nil {
                    if secretary { result.append(event) }
                    request = nil
                    continue
                }
                request = event
                continue
            case .dispatch(let tasks):
                let selected = secretary ? (event.direct == true ? [] : tasks) : tasks.filter { $0.role == member }
                if !selected.isEmpty {
                    if let request {
                        if selected.count == tasks.count {
                            result.append(request)
                        } else {
                            let text = selected.map(\.instruction).joined(separator:"\n")
                            result.append(GroupEvent(id: request.id, kind: .user(text), sentAt: request.sentAt))
                        }
                    }
                    let ids = event.runs.flatMap { $0.count == tasks.count ? zip($0, tasks).filter { selected.contains($0.1) }.map(\.0) : nil }
                    result.append(GroupEvent(id:event.id,kind:.dispatch(selected),direct:event.direct,automatic:event.automatic,runs:ids,by:event.by,parent:event.parent))
                }
            case .clarify:
                if secretary {
                    if let request { result.append(request) }
                    result.append(event)
                }
            case .report(let owner,_,_):
                if owner == member {
                    result.append(event)
                }
            }
            request = nil
        }
        return result
    }

    public func question(before event: GroupEvent) -> String? {
        if case .report(let role, _, _) = event.kind, role == .secretary,
           let question = events.last(where: { $0.secretaryReplyID == event.id }), case .user(let text) = question.kind { return text }
        guard let i = events.lastIndex(where: { $0.id == event.id }), i > 0, case .user(let text) = events[i - 1].kind else { return nil }
        return text
    }

    package mutating func postGroupQuestion(_ question: String, turn: SecretaryTurn) {
        var event = GroupEvent(kind: .user(question), sentAt: turn.created)
        event.secretaryReplyID = turn.id
        event.secretaryFiles = turn.attachments
        events.append(event)
    }

    package mutating func recordGroupAnswer(turn: SecretaryTurn, answer: String) {
        guard events.contains(where: { $0.secretaryReplyID == turn.id }) else { return }
        var event = GroupEvent(id: turn.id, kind: .report(secretary, answer, nil))
        event.secretaryActivity = turn.activity
        events.append(event)
    }

    /// The secretary answers from the records. No member is involved and no model is called.
    public mutating func recordSearch(_ question: String, answer: String, hits: [SearchHit], sentAt: Date = Date()) {
        events.append(GroupEvent(kind: .user(question), sentAt: sentAt))
        events.append(GroupEvent(kind: .clarify(answer), hits: hits))
    }
}

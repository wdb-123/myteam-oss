import Foundation

extension Workspace {
    public enum Preview {
        case ready([Assignment])
        case recall(Role)
        case clarify(String)
    }

    private func recipients(_ message: String, to recipient: Role?) -> RouteDecision {
        let team = employees
        if team.isEmpty { return .clarify("没有在岗员工，请先新增员工或从缓存区调回。") }
        if let recipient {
            guard recipient != .secretary else { return .clarify("这里是秘书记录，请选择全部成员后发送。") }
            guard let employee = team.first(where: { $0 == recipient }) else {
                return .clarify("所选成员已不在名册，请重新选择。")
            }
            // Direct turns are one message, even with multiple lines or routing keywords.
            var body = message.trimmingCharacters(in:.whitespacesAndNewlines)
            if SecretaryRouter.mentionStarts(in: body).count > 1 {
                return .clarify("请回到团队群聊再同时 @ 多位员工。")
            }
            if body.first == "@" || body.first == "＠" {
                guard let mention = SecretaryRouter(roster:team,secretary:secretary).mention(in:body), mention.name == employee.title else {
                    return .clarify("当前直发给 \(employee.title)。请切换成员或移除开头的 @ 指定。")
                }
                body = mention.body
            }
            guard !body.isEmpty else { return .clarify("请输入要发给 \(employee.title) 的消息。") }
            return .dispatch([Assignment(role:employee,instruction:body)])
        }
        return router.route(message)
    }

    /// What the secretary knows when a message arrives: the team and the conversation so far.
    private var router: SecretaryRouter {
        let team = employees
        var previous: Role?, recent = Set<String>()
        if live {
            var reply: (role: Role, text: String)?
            for event in events.reversed() where event.branchID == nil {
                // A question that nobody took, a lookup or a project step does not end the conversation.
                if event.automatic == true { continue }
                if reply == nil, case .report(let role, let text, _) = event.kind, event.run != nil { reply = (role, text) }
                guard case .dispatch(let tasks) = event.kind, let first = tasks.first else { continue }
                let same = tasks.allSatisfy { $0.role == first.role }
                let last = same ? first.role : reply.map(\.role)
                previous = team.first { $0 == last && roles[$0]?.directory != nil && (roles[$0]?.thread != nil || roles[$0]?.current != nil) }
                if previous != nil { recent = SecretaryRouter.terms(String(((reply?.role == previous ? reply?.text : nil) ?? "").prefix(1_500)) + " " + first.instruction.prefix(500)) }
                break
            }
        }
        return SecretaryRouter(roster: team, previous: previous, cached: Set(cached), completed:completed, capabilities:capabilities,
                               leads: Dictionary(uniqueKeysWithValues: team.compactMap { role in lead(of: role).map { (role, $0) } }),
                               asking: waitingQuestion.flatMap { item in team.first { $0.id == item.employeeID }.map { ($0, item.question, item.options) } }, recent: recent, secretary: secretary)
    }

    /// The open question in the newest reply. Once the user has sent something else it is no longer what the chat is about.
    private var waitingQuestion: Decision? {
        guard live else { return nil }
        for event in events.reversed() where event.branchID == nil {
            if event.automatic == true { continue }
            switch event.kind {
            case .report(let role, let text, _):
                return decisions.last { item in
                    let notice = HireRequest(question: item.question)?.notice ?? CapabilityRequest(question: item.question)?.notice ?? item.question
                    return item.status == .open && item.employeeID == role.id && text.contains(notice)
                }
            case .dispatch: return nil
            default: continue
            }
        }
        return nil
    }

    /// The question this message answers, so that it is sent and closed like an answer on the card.
    public func questionAnswered(by message: String) -> Decision? {
        guard let item = waitingQuestion, router.answers(message) else { return nil }
        return item
    }

    /// Routes every message of the chat again, each with only what was known then. For checking the rules against real use.
    public func replay() -> [(message: String, then: [Role], now: RouteDecision)] {
        var result: [(message: String, then: [Role], now: RouteDecision)] = []
        for (i, event) in events.enumerated() {
            guard case .user(let text) = event.kind else { continue }
            var past = self
            past.events = Array(events[..<i])
            past.artifacts = []
            for n in past.decisions.indices { past.decisions[n].status = .open }
            past.completed.removeAll()
            past.restoreTopics()
            var then: [Role] = []
            if events.indices.contains(i + 1), case .dispatch(let tasks) = events[i + 1].kind { then = tasks.map(\.role) }
            result.append((text, then, past.plan(text)))
        }
        return result
    }

    /// Who the user is talking to, for the hint next to the recipient.
    public var talkingTo: Role? { router.previous }

    public func preview(_ message: String, attachments: [ChatAttachment] = [], to recipient: Role? = nil, choice: ModelChoice? = nil) -> Preview {
        switch recipients(message,to:recipient) {
        case .clarify(let reason): return .clarify(reason)
        case .dispatch(var assignments):
            for i in assignments.indices { assignments[i].modelChoice = choice }
            if let match = assignments.map(\.role).first(where: { roles[$0]?.isCached == true }) { return .recall(match) }
            for role in assignments.map(\.role) where live && roles[role]?.directory == nil {
                return .clarify("请先点开 \(role.title) 的角色窗口，选择项目目录。整条消息尚未分派。")
            }
            guard !attachments.isEmpty else { return .ready(assignments) }
            guard live, assignments.count == 1, let task = assignments.first else {
                return .clarify("带附件时请用 @ 指定一位员工，避免把文件发给多人。")
            }
            guard (choice?.engine ?? roles[task.role]?.engine)?.supportsImages == true || !attachments.contains(where: \.visual) else {
                return .clarify("请选支持图片的 Codex 或 Claude Code 模型。未发送，附件仍留在输入框。")
            }
            var withFiles = Assignment(role: task.role, instruction: task.instruction, attachments: attachments)
            withFiles.modelChoice = choice
            return .ready([withFiles])
        }
    }

    public func routingCandidates(for message: String) -> [Role] {
        router.suggestions(for: message)
    }

    public func plan(_ message: String, attachments: [ChatAttachment] = [], to recipient: Role? = nil, choice: ModelChoice? = nil) -> RouteDecision {
        switch preview(message, attachments: attachments, to: recipient, choice: choice) {
        case .ready(let tasks): return .dispatch(tasks)
        case .recall(let role): return .clarify("\(role.title) 在缓存区，请先调回在岗。消息还没发送。")
        case .clarify(let reason): return .clarify(reason)
        }
    }
}

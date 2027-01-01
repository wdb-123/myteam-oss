import Foundation

/// What the owner says while a member works joins one 补充 bundle instead of becoming separate turns.
extension Workspace {
    /// Only plain words from the owner join a bundle. Files, references, approved material and daily work keep their own task.
    static func joinsBundle(_ task: Assignment) -> Bool {
        task.attachments == nil && task.references == nil && task.material == nil && task.context == nil && task.web == nil
            && task.readOnly != true && task.transfers == nil && task.branch == nil && task.followups == nil
    }

    /// The pending bundle of a busy member, if any.
    public func bundle(of role: Role) -> Run? {
        roles[role]?.pending.first { $0.assignment.followups != nil }
    }

    /// The text sent as one turn. Later items win where they disagree with earlier ones.
    public static func bundleText(_ items: [Followup], redirected: String? = nil) -> String {
        let suffix = "\n请据此继续。"
        let lines = items.enumerated().map { index, item in
            var text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.hasSuffix(suffix) { text = String(text.dropLast(suffix.count)) }
            return items.count == 1 ? text : "\(index + 1). " + text.replacingOccurrences(of: "\n", with: "\n   ")
        }.joined(separator: "\n")
        var head = ""
        if let redirected {
            head = "老板中途叫停了上一轮，要你改方向。上一轮的任务是：\n" + String(redirected.prefix(600)) + "\n"
                + "工作区里已经做的改动都保留着，先看清当前状态，不要回退，也不要重做已完成的部分。\n\n"
        }
        if items.isEmpty { return head + "请按老板的意思调整后继续。" }
        let order = items.count > 1 ? "（按时间顺序，前后不一致时以后面的为准）" : ""
        return head + "你工作时老板补充了\(order)：\n" + lines + "\n请结合这些补充继续，已经完成的部分不用重做。"
    }

    private mutating func store(_ items: [Followup], redirected: String?, into run: Run, of role: Role) {
        guard let i = roles[role]?.pending.firstIndex(where: { $0.id == run.id }) else { return }
        var task = run.assignment
        task.followups = items
        task.redirected = redirected
        task.instruction = Self.bundleText(items, redirected: redirected)
        roles[role]?.pending[i] = Run(id: run.id, assignment: task)
    }

    /// Adds one message to the member's bundle, which waits right behind the running task. Returns the bundle's run.
    mutating func join(_ task: Assignment, event: UUID, to role: Role) -> UUID {
        let item = Followup(id: event, text: task.instruction)
        if let run = bundle(of: role), run.assignment.modelChoice == task.modelChoice {
            store((run.assignment.followups ?? []) + [item], redirected: run.assignment.redirected, into: run, of: role)
            roles[role]?.history.append("收到补充，并入待发的补充：\(task.instruction)")
            return run.id
        }
        var first = Assignment(role: task.role, instruction: task.instruction)
        first.modelChoice = task.modelChoice
        first.followups = []
        let run = Run(first)
        // The bundle is about the work in progress, so it goes before other waiting tasks.
        roles[role]?.pending.insert(run, at: 0)
        store([item], redirected: nil, into: run, of: role)
        roles[role]?.history.append("收到补充，等当前任务结束后一并发出：\(task.instruction)")
        return run.id
    }

    /// The owner rewrote or removed items. An empty bundle is withdrawn.
    @discardableResult
    public mutating func revise(_ bundle: UUID, of role: Role, texts: [UUID: String]) -> Bool {
        guard let run = roles[role]?.pending.first(where: { $0.id == bundle }), let items = run.assignment.followups else { return false }
        let kept = items.compactMap { item -> Followup? in
            var item = item
            if let text = texts[item.id] { item.text = text }
            return item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : item
        }
        if kept.isEmpty && run.assignment.redirected == nil { return withdraw(bundle, from: role, reason: "补充已全部撤回，还没有发出。") }
        store(kept, redirected: run.assignment.redirected, into: run, of: role)
        roles[role]?.history.append("补充已修改，共 \(kept.count) 条。")
        return true
    }

    /// The running task received these messages itself. They leave the bundle and are not sent again.
    @discardableResult
    public mutating func absorb(_ ids: [UUID], into running: UUID, of role: Role) -> Bool {
        guard roles[role]?.current?.id == running, let run = bundle(of: role), let items = run.assignment.followups else { return false }
        let taken = items.filter { ids.contains($0.id) }
        guard !taken.isEmpty else { return false }
        let left = items.filter { !ids.contains($0.id) }
        if left.isEmpty && run.assignment.redirected == nil { roles[role]?.pending.removeAll { $0.id == run.id } }
        else { store(left, redirected: run.assignment.redirected, into: run, of: role) }
        let heard = (roles[role]?.delivered ?? []) + taken.map(\.id)
        roles[role]?.delivered = heard
        roles[role]?.history.append("补充已送到正在运行的任务：" + taken.map(\.text).joined(separator: "；"))
        return true
    }

    /// The member answered words the owner added mid-task. The answer is a reply of its own, right where it
    /// was given; the task keeps running and its result comes as usual.
    public mutating func answerInterjection(_ text: String, by role: Role) {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard live, roles[role]?.current != nil, !words.isEmpty else { return }
        events.append(GroupEvent(kind: .report(role, words, nil)))
        roles[role]?.history.append(words)
    }

    /// Whether this owner message went straight into the running task.
    public func delivered(_ event: UUID, to role: Role) -> Bool {
        roles[role]?.current != nil && roles[role]?.delivered?.contains(event) == true
    }

    /// Messages sent before the held task even started become part of it.
    @discardableResult
    public mutating func fold(into running: UUID, of role: Role) -> Bool {
        guard let current = roles[role]?.current, current.id == running, current.assignment.followups == nil,
              current.assignment.branch == nil, current.assignment.transfers == nil, current.assignment.readOnly != true, current.assignment.web == nil,
              let run = bundle(of: role), run.assignment.redirected == nil, run.assignment.modelChoice == current.assignment.modelChoice,
              let items = run.assignment.followups, !items.isEmpty else { return false }
        var task = current.assignment
        task.instruction = ([task.instruction] + items.map(\.text)).joined(separator: "\n\n")
        roles[role]?.current = Run(id: current.id, assignment: task)
        roles[role]?.pending.removeAll { $0.id == run.id }
        let heard = (roles[role]?.delivered ?? []) + items.map(\.id)
        roles[role]?.delivered = heard
        roles[role]?.history.append("连续发来的话合成一条任务。")
        return true
    }

    /// Prepares 插话并改方向: the bundle, with a note about the cut-short task, goes first. The caller stops the run.
    /// A session the tool opened during this run is kept, so the restart continues it.
    @discardableResult
    public mutating func redirect(_ running: Run, text: String?, thread: UUID?, engine: Engine?) -> UUID? {
        let role = running.assignment.role
        guard live, roles[role]?.current?.id == running.id, running.assignment.branch == nil else { return nil }
        let words = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var id: UUID
        if !words.isEmpty {
            let event = UUID()
            var task = Assignment(role: role, instruction: words)
            task.modelChoice = bundle(of: role)?.assignment.modelChoice ?? running.assignment.modelChoice
            events.append(GroupEvent(kind: .user(words), sentAt: Date()))
            id = join(task, event: event, to: role)
            events.append(GroupEvent(id: event, kind: .dispatch([task]), direct: true, runs: [id]))
        } else if let run = bundle(of: role) {
            id = run.id
        } else { return nil }
        guard let i = roles[role]?.pending.firstIndex(where: { $0.id == id }), let run = roles[role]?.pending.remove(at: i) else { return nil }
        roles[role]?.pending.insert(run, at: 0)
        store(run.assignment.followups ?? [], redirected: running.assignment.instruction, into: run, of: role)
        if let thread, let engine, roles[role]?.thread == nil, roles[role]?.engine == engine, running.assignment.readOnly != true,
           running.assignment.modelChoice == nil {
            roles[role]?.thread = thread
        }
        roles[role]?.history.append("老板插话改方向，当前任务停下后带着补充马上重新开始。")
        return id
    }
}

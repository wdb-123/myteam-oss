import Foundation

/// Local routing handles explicit instructions before any optional model suggestion.
///
/// The parts live next to this file: `Mentions.swift` (@ names and directed tasks),
/// `TaskSplitting.swift` (several tasks in one message), `RecipientEvidence.swift`
/// (signs that point at a member) and `RoutingTerms.swift` (word matching).
public struct SecretaryRouter: Sendable {
    let roster: [Role]
    let previous: Role?
    let cached: Set<Role>
    let completed: [Role:[Set<String>]]
    let capabilities: [Capability]
    /// Members who get their work from a lead, with that lead.
    let leads: [Role: Role]
    /// The question that the last reply ended with.
    let asking: (role: Role, question: String, options: [String])?
    /// Words of the last exchange with `previous`.
    let recent: Set<String>
    /// What the secretary is called. Writing to it means: choose for me.
    let callNames: [String]
    public init(roster: [Role] = Role.allCases, previous: Role? = nil, cached: Set<Role> = [],
                completed: [Role:[Set<String>]] = [:], capabilities: [Capability] = [], leads: [Role: Role] = [:],
                asking: (role: Role, question: String, options: [String])? = nil, recent: Set<String> = [], secretary: Role = .secretary) {
        callNames = secretary.callNames
        self.asking = asking
        self.recent = recent
        self.leads = leads
        self.roster = roster
        self.previous = previous
        self.cached = cached
        self.completed = completed
        self.capabilities = capabilities
    }

    public func route(_ message: String) -> RouteDecision {
        var text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .clarify("请先输入要处理的问题。") }
        if let first = mention(in: text), callNames.contains(first.name) {
            text = first.body
            guard !text.isEmpty else { return .clarify("你希望秘书做什么？") }
        }
        text = text.replacing(/^(?:请|帮我|麻烦)?(?:统筹|协调|分派|分配|分工|拆分)(?:一下)?(?:以下|这些)?(?:工作|任务)?\s*[：:，,]\s*/, with: "")
        let starts = Self.mentionStarts(in: text)
        if !starts.isEmpty {
            guard starts.first == text.startIndex else { return .clarify("请把 @ 姓名放在每项任务的开头。") }
            return directed(text, starts: starts)
        }

        if Transfer.orders(text, roster: roster) != nil {
            let hr = roster.filter { $0.duty == "HR" && !cached.contains($0) }
            if hr.count == 1 { return .dispatch([Assignment(role: hr[0], instruction: text)]) }
            return .clarify("请用 @ 指定负责调岗的 HR。")
        }

        if capabilities.contains(where: { $0.requestsSkillReview(text) }) {
            let available = roster.filter { $0.duty == "HR" && !cached.contains($0) }
            guard available.count == 1 else { return .clarify("请用 @ 指定一位在岗 HR 做技能评测。") }
            return .dispatch([Assignment(role: available[0], instruction: text)])
        }

        if let answer = answering(text) { return answer }

        // A new task may start after explicit coordination words. Plain commas
        // are not enough: they frequently separate details of a single task.
        var result: [Assignment] = [], spans: [Range<String.Index>] = [], material = false
        for span in taskParts(of: text) {
            let part = String(text[span]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !part.isEmpty else { continue }
            if let last = result.last, let before = spans.last {
                // Only a clear sign of somebody else's job starts a second task. After a colon comes material, not more tasks.
                let owner = addressed(in: part)
                guard owner != nil || (!material && !evidence(for: part).isEmpty && vacancy(for: part) == nil) else {
                    let joined = before.lowerBound..<span.upperBound
                    spans[spans.count - 1] = joined
                    result[result.count - 1] = Assignment(role: last.role, instruction: String(text[joined]).trimmingCharacters(in: .whitespacesAndNewlines))
                    continue
                }
            }
            material = material || part.contains("：") || part.contains(":")
            if let collaborators = collaborators(in: part) {
                for role in collaborators {
                    result.append(Assignment(role: role, instruction: part))
                    spans.append(span)
                }
                continue
            }
            switch recipient(of: part) {
            case .one(let role):
                result.append(Assignment(role: role, instruction: part))
                spans.append(span)
            case .choose(let roles):
                return .clarify(taskParts(of: text).count > 1 ? "「\(part)」\(Self.choice(roles))" : Self.choice(roles))
            case .unclear(let reason):
                return .clarify(taskParts(of: text).count > 1 ? "「\(part)」\(reason)" : reason)
            }
        }
        return result.isEmpty ? .clarify("请说明需要处理的任务。") : .dispatch(result)
    }

    enum Finding { case one(Role), unclear(String), choose([Role]) }

    // Only an unresolved single task may use a model. Never override a mention,
    // vacancy, multi-task split, personnel change or the reporting hierarchy.
    func suggestions(for text: String) -> [Role] {
        guard !text.contains(/[@＠]/), !text.hasPrefix("/"), taskParts(of: text).count == 1,
              Transfer.orders(text, roster: roster) == nil,
              case .choose(let matches) = recipient(of: text) else { return [] }
        return chain(matches.isEmpty ? roster : matches).filter { !cached.contains($0) }
    }

    /// Clear signs first, then weak ones, then whoever the user is talking to. Asking is the last resort.
    func recipient(of part: String) -> Finding {
        if let role = addressed(in: part) { return .one(role) }
        if ["继续", "继续吧", "再来", "再说", "具体点", "展开说", "详细点", "还有呢", "这个呢", "然后呢", "接着做", "再试试", "怎么样了", "上面那个呢"]
            .contains(part.trimmingCharacters(in: .punctuationCharacters)), let current { return .one(current) }
        var matches = present(evidence(for: part))
        if let vacant = vacancy(for: part) { return .unclear(vacant) }
        // "你…", "那…", "不行…" is said to the person of the last exchange.
        if let current, part.contains(/^(那?你|那|是的|不行|不对|我觉得|继续(?!看)|执行)/), !part.contains("帮我") { return .one(current) }
        if matches.isEmpty {
            let request = Self.terms(part)
            let weak = present(chain(weakly(request)))
            // Words from the last exchange weigh as much as words from somebody's job.
            if let current, weak.isEmpty || weak.contains(current) || request.intersection(recent).count >= 2 { return .one(current) }
            // One or two common words in a long message say little. Better one click than the wrong member.
            if let best = weak.first, request.count >= 12, (family(of: [best]).map { request.intersection(Self.terms($0.responsibility)).count }.max() ?? 0) < 3 {
                return .choose(weak + [current].compactMap { $0 })
            }
            matches = weak
        }
        if matches.count > 1 {
            if let current, matches.contains(current) { return .one(current) }
            let request = Self.terms(part)
            let specialists = chain(byResponsibility(in: family(of: matches), request: request))
            if !specialists.isEmpty { matches = specialists }
            if matches.count > 1 {
                let owners = chain(experienced(in: family(of: matches), request: request))
                if !owners.isEmpty { matches = owners }
            }
        }
        if matches.count == 1 { return .one(matches[0]) }
        return .choose(matches)
    }

    static func choice(_ roles: [Role]) -> String {
        (roles.isEmpty ? "暂未确定收件人" : "可能涉及 \(roles.map(\.title).joined(separator: "、"))") + "，请选一位，或用 @ 指定员工。"
    }

    var current: Role? { previous.flatMap { cached.contains($0) ? nil : $0 } }

    /// The member who asked last is waiting for this answer, unless it is clearly work for somebody else.
    /// `strict` is for closing the question: a new task for the same member goes there too, but answers nothing.
    func answering(_ text: String, strict: Bool = false) -> RouteDecision? {
        guard let asking, let asker = current, asker == asking.role else { return nil }
        if let named = addressed(in: text), named != asker { return nil }
        let others = present(evidence(for: text))
        let shared = Self.terms(text).intersection(Self.terms(asking.question).union(recent)).count
        let reply = text.contains(/^(好|可以|行|是的|对|不|嗯|同意|允许|选|用|就|先|按|第[一二三四五\d]|[A-Da-d][、，。\s]|[A-Da-d]$)/) && !text.contains("帮我")
        let related = reply || shared >= 2 || asking.options.contains { $0.count > 1 && text.contains($0) }
        // "现在有哪些产品？" asks something new. It only goes back to the asker when the usual rules say so.
        let asks = text.contains(/([？?]|吗|呢|哪些|多少)\s*$/)
        guard related || !asks && (others.isEmpty || !strict && others.contains(asker)) else { return nil }
        return .dispatch([Assignment(role: asker, instruction: text)])
    }

    /// True when the decision above was made because of an open question.
    func answers(_ message: String) -> Bool {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        return !text.isEmpty && !text.contains("@") && !text.contains("＠") && Transfer.orders(text, roster: roster) == nil && answering(text, strict: true) != nil
    }
}

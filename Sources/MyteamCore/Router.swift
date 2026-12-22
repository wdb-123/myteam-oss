import Foundation
import NaturalLanguage

public struct Assignment: Equatable, Sendable, Codable {
    public let role: Role
    /// Frozen at dispatch, including when waiting behind another message.
    public internal(set) var modelChoice: ModelChoice?
    public internal(set) var branch: ConversationBranch?
    public internal(set) var branchHistory: BranchHistory?
    var transfers: [Transfer]?
    public let instruction: String
    public let attachments: [ChatAttachment]?
    public internal(set) var references: [ConversationReference]?
    /// Public findings the user approved for this task.
    public internal(set) var material: [SearchHit]?
    /// Background a project step hands to the member. The chat shows the instruction only.
    public internal(set) var context: String?
    /// A daily task the user allowed to search the web. It always runs read-only.
    public internal(set) var web: Bool?
    /// A daily task never changes the project, whatever the member may do otherwise.
    public internal(set) var readOnly: Bool?
    /// Memories the user left out of this task. They stay owed.
    public internal(set) var skipped: [Int]?
    public init(role: Role, instruction: String, attachments: [ChatAttachment] = [], references: [ConversationReference] = []) {
        self.role = role
        self.instruction = instruction
        self.attachments = attachments.isEmpty ? nil : attachments
        self.references = references.isEmpty ? nil : references
    }
}

public enum RouteDecision: Equatable, Sendable {
    case dispatch([Assignment])
    case clarify(String)
}

/// Local routing handles explicit instructions before any optional model suggestion.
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

    private static let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{200B}\u{FEFF}:：,，、;；"))

    public func mention(in text: String) -> (name: String, body: String)? {
        guard text.first == "@" || text.first == "＠" else { return nil }
        let line = text.dropFirst()
        let names = roster.map(\.title) + callNames
        let aliases = Dictionary(grouping: roster, by: { $0.shortName.lowercased() })
        let unique = aliases.values.compactMap { $0.count == 1 ? $0[0].shortName : nil }
        for name in (names + unique).sorted(by: { $0.count > $1.count }) {
            guard line.prefix(name.count).lowercased() == name.lowercased() else { continue }
            let rest = line.dropFirst(name.count)
            // NSTextView and IMEs can leave a zero-width separator after a
            // selected @ mention; full-width punctuation and line breaks are
            // also valid separators. Keep the same permissive rule as the UI
            // candidate picker instead of rejecting an otherwise exact name.
            guard rest.first.map({ $0.isWhitespace || "\u{200B}\u{FEFF}:：,，、;；".contains($0) }) ?? true else { continue }
            let canonical = names.first { $0.lowercased() == name.lowercased() } ?? aliases[name.lowercased()]?.first?.title
            return (canonical ?? name, rest.trimmingCharacters(in: Self.separators))
        }
        return nil
    }

    // Use identical boundaries for autocomplete, local commands and dispatch.
    // In particular, an address like dev@host is part of the instruction.
    package static func mentionStarts(in text: String) -> [String.Index] {
        text.indices.filter { i in
            guard text[i] == "@" || text[i] == "＠" else { return false }
            if i == text.startIndex { return true }
            let before = text[text.index(before: i)]
            return before.isWhitespace || "\u{200B}\u{FEFF}:：,，、;；。！？".contains(before)
        }
    }

    /// Consecutive recipients share the following instruction. Validate the
    /// entire message before returning anything, including the last recipient.
    private func directed(_ text: String, starts: [String.Index]) -> RouteDecision {
        var waiting: [Role] = [], order: [Role] = [], work: [Role: [String]] = [:]
        for (start, end) in zip(starts, starts.dropFirst() + [text.endIndex]) {
            guard let match = mention(in: String(text[start..<end])),
                  let role = roster.first(where: { $0.title == match.name }) else {
                return .clarify("请核对每个 @ 姓名，姓名后加空格。需要秘书协调时请把 @秘书 放在开头。")
            }
            waiting.append(role)
            guard !match.body.isEmpty else { continue }
            for owner in waiting {
                if work[owner] == nil { order.append(owner) }
                if work[owner]?.contains(match.body) != true { work[owner, default: []].append(match.body) }
            }
            waiting.removeAll()
        }
        if let role = waiting.first { return .clarify("你希望 \(role.title) 做什么？") }
        return .dispatch(order.map { Assignment(role: $0, instruction: work[$0, default: []].joined(separator: "\n")) })
    }

    /// Replacing a recipient should not prepend a second @ or lose the task.
    public func replacingRecipient(in draft: String, with role: Role?) -> String {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        var body = text
        if let match = mention(in: text) {
            body = match.body
        } else if text.first == "@" || text.first == "＠" {
            body = text.drop(while: { !$0.isWhitespace && !":：,，".contains($0) }).trimmingCharacters(in: Self.separators)
        }
        return (role.map { "@\($0.title) " } ?? "") + body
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

    /// Plain commas are usually details. They become task boundaries only when
    /// each clause clearly names a different top-level owner.
    private func taskParts(of text: String) -> [Range<String.Index>] {
        let ordinary = Self.parts(of: text)
        guard !text.contains(/[：:]/) else { return ordinary }
        return ordinary.flatMap { splitOwners(in: text[$0]) }
    }

    private func splitOwners(in text: Substring) -> [Range<String.Index>] {
        let ordinary = [text.startIndex..<text.endIndex]
        var comma: [Range<String.Index>] = [], start = text.startIndex
        for match in text.matches(of: /[，,、]/) {
            comma.append(start..<match.range.lowerBound)
            start = match.range.upperBound
        }
        comma.append(start..<text.endIndex)
        let useful = comma.filter { !text[$0].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard useful.count > 1 else { return ordinary }
        let owners = useful.map { topOwners(of: text[$0].trimmingCharacters(in: .whitespacesAndNewlines)) }
        let named = owners.flatMap { $0 }
        guard named.count >= 2, Set(named).count >= 2,
              owners.allSatisfy({ $0.count == 1 }) else { return ordinary }
        return useful
    }

    private func topOwners(of part: String) -> [Role] {
        let direct = addressed(in: part).map { [$0] } ?? {
            let explicit = explicitRoles(in: part)
            return explicit.isEmpty ? evidence(for: part) : explicit
        }()
        var seen = Set<Role>()
        return direct.compactMap { role in
            let owner = leads[role] ?? role
            return seen.insert(owner).inserted ? owner : nil
        }
    }

    /// Multiple explicit owners in one clause are one collaborative task.
    private func collaborators(in part: String) -> [Role]? {
        guard part.contains(/一起|分别|各自|协作|协同|联合|共同|分工|会同/) else { return nil }
        let found = explicitRoles(in: part)
        return found.count > 1 ? found : nil
    }

    private func explicitRoles(in part: String) -> [Role] {
        let aliases: [(Role, [String])] = roster.map { role in
            var words = [role.title, role.shortName, role.responsibility] + role.keywords
            words += ["财务", "会计", "采购", "供应商", "销售", "客户", "市场", "产品", "技术", "研发", "数据", "算法", "人事", "招聘"].filter { role.responsibility.contains($0) }
            switch role.department {
            case .hr: words += ["HR", "人事", "招聘"]
            case .engineering: words += ["研发", "技术", "开发", "工程", "架构", "算法", "数据"]
            case .marketing: words += ["市场", "营销", "宣发"]
            case .other: break
            }
            return (role, words)
        }
        var found: [Role] = []
        for (role, words) in aliases where words.contains(where: { contains(part, keyword: $0) }) {
            let owner = leads[role] ?? role
            if !found.contains(owner) { found.append(owner) }
        }
        return found
    }

    private static func parts(of text: String) -> [Range<String.Index>] {
        var result: [Range<String.Index>] = [], start = text.startIndex
        for match in text.matches(of: /[，,]?\s*(?:然后(?!呢)|并且|同时|另外|再(?=跑|查|把|检查|运行))|[；;\n]/) {
            result.append(start..<match.range.lowerBound)
            start = match.range.upperBound
        }
        result.append(start..<text.endIndex)
        return result.filter { !text[$0].allSatisfy(\.isWhitespace) }
    }

    private enum Finding { case one(Role), unclear(String), choose([Role]) }

    // Only an unresolved single task may use a model. Never override a mention,
    // vacancy, multi-task split, personnel change or the reporting hierarchy.
    func suggestions(for text: String) -> [Role] {
        guard !text.contains(/[@＠]/), !text.hasPrefix("/"), taskParts(of: text).count == 1,
              Transfer.orders(text, roster: roster) == nil,
              case .choose(let matches) = recipient(of: text) else { return [] }
        return chain(matches.isEmpty ? roster : matches).filter { !cached.contains($0) }
    }

    /// Clear signs first, then weak ones, then whoever the user is talking to. Asking is the last resort.
    private func recipient(of part: String) -> Finding {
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

    private static func choice(_ roles: [Role]) -> String {
        (roles.isEmpty ? "暂未确定收件人" : "可能涉及 \(roles.map(\.title).joined(separator: "、"))") + "，请选一位，或用 @ 指定员工。"
    }

    private var current: Role? { previous.flatMap { cached.contains($0) ? nil : $0 } }

    /// The member who asked last is waiting for this answer, unless it is clearly work for somebody else.
    /// `strict` is for closing the question: a new task for the same member goes there too, but answers nothing.
    private func answering(_ text: String, strict: Bool = false) -> RouteDecision? {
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

    /// "大黑，…", "让喵猫写…": the name opens the sentence and the rest is for that member.
    private func addressed(in part: String) -> Role? {
        let found = roster.filter { role in
            var names = [role.title, role.shortName]
            if role.shortName.count == 3, role.shortName.unicodeScalars.allSatisfy({ (0x4E00...0x9FFF).contains($0.value) }) { names.append(String(role.shortName.suffix(2))) }
            return names.contains { name in
                part.range(of: "^(让|请|叫|找|问|问问|麻烦|给|交给|派给)?\\s*\(NSRegularExpression.escapedPattern(for: name))(?=[，,：:\\s你帮把去来给看做写查派安]|$)", options: [.regularExpression, .caseInsensitive]) != nil
            }
        }
        if found.count == 1 { return found[0] }
        // A job followed by an action names an owner. Nouns such as “销售数据” do not.
        guard let match = part.firstMatch(of: /^(?:请|让|叫|安排|交给|麻烦|再让)?\s*(研发|市场|销售|采购|财务|产品|HR|技术)\s*(?=评估|调研|分析|整理|负责|核算|询价|联系|跟进|制定|准备|设计|开发|实现|检查|验证|收集|盘点|对接|梳理|做|写|查|算|出一)/) else { return nil }
        let duty = match.1 == "技术" ? "研发" : String(match.1)
        let owners = present(chain(roster.filter { $0.duty == duty }))
        return owners.count == 1 ? owners[0] : nil
    }

    /// A lead answers for its people, so their special fields count as the lead's.
    private func chain(_ roles: [Role]) -> [Role] {
        let tops = Set(roles.map { leads[$0] ?? $0 })
        return roster.filter(tops.contains)
    }
    private func family(of tops: [Role]) -> [Role] { roster.filter { tops.contains(leads[$0] ?? $0) } }
    private func present(_ roles: [Role]) -> [Role] {
        let here = roles.filter { !cached.contains($0) }
        return here.isEmpty ? roles : here
    }

    private static let hiring = ["招聘", "招人", "岗位", "职位", "求职", "简历", "面试", "猎头", "候选人", "JD"]

    /// Work that clearly belongs to a job nobody holds. Passing it to somebody else would be a guess.
    private func vacancy(for part: String) -> String? {
        guard evidence(for: part).isEmpty else { return nil }
        if let item = capabilities.first(where: { !$0.localProjects && $0.wanted(in: part) && !roster.map(\.duty).contains($0.duty) }) {
            return "「\(item.name)」由\(item.duty)岗位负责，目前没有这个成员。请先新增\(item.duty)成员，或用 @ 指定其他人。"
        }
        if Self.hiring.contains(where: { contains(part, keyword: $0) }) { return "招聘由 HR 负责，目前没有这个成员。请先新增，或用 @ 指定其他人。" }
        if Department.intent(part) == .marketing { return "宣传由市场岗位负责，目前没有这个成员。请先新增，或用 @ 指定其他人。" }
        return nil
    }

    /// Clear signs only: names, methods, the department's own words and keywords. One shared word of a past task is not one.
    private func evidence(for part: String) -> [Role] {
        // Teaching somebody goes to that member, whatever the new skill is about.
        let learners = Workspace.learners(in: part, among: roster)
        if !learners.isEmpty {
            let top = learners.filter { leads[$0] == nil }
            return top.isEmpty ? learners : top
        }
        // Adding a member or moving one to another job is HR work, even though the sentence names that member.
        if ["调岗", "转岗", "换岗", "改岗", "调职", "升职", "降职", "调整岗位", "岗位调整", "换岗位", "改岗位"].contains(where: part.contains)
            || part.contains(/^(请|帮我|再|给[^，。；]{1,10}?)?\s*(新增|增加|创建|加|配|招)[^，。；]{0,6}(员工|成员|下属)/)
            || roster.contains(where: { part.contains($0.shortName) }) && part.contains(/(角色|岗位|职位|职务)[^，。；]{0,6}(切换|对调|互换|调换|换成|改成|变成)|(切换|对调|互换|调换)[^，。；]{0,6}(角色|岗位|职位|职务)/) {
            let hr = roster.filter { $0.duty == "HR" }
            if !hr.isEmpty { return hr }
        }
        let named = roster.filter { contains(part, keyword: $0.title) }
        if !named.isEmpty { return named }
        // A job search for a designer is hiring work, not a design task.
        if Self.hiring.contains(where: { contains(part, keyword: $0) }) {
            return chain(roster.filter { role in
                if role.unit != nil { return role.department == .hr }
                let profile = ([role.title, role.responsibility] + role.keywords).joined(separator: " ")
                return ["HR", "人力资源", "人事", "招聘", "招人", "猎头", "人才招聘", "简历筛选"].contains {
                    contains(profile, keyword: $0)
                }
            })
        }
        // A module names its job, so the request goes to whoever holds that job.
        let duties = Set(capabilities.filter { $0.wanted(in: part) }.map(\.duty))
        let trained = roster.filter { duties.contains($0.duty) }
        if !trained.isEmpty { return chain(trained) }
        if let team = Department.intent(part) {
            let members = roster.filter { $0.department == team }
            if team == .marketing && members.isEmpty { return [] }
            if !members.isEmpty {
                let specific = members.filter { role in role.keywords.contains { contains(part, keyword:$0) } }
                return chain(specific.isEmpty ? members : specific)
            }
        }
        // Several matching keywords outweigh a single one that happens to occur.
        var counts: [Role: Int] = [:]
        for role in roster { counts[leads[role] ?? role, default: 0] += role.keywords.filter { contains(part, keyword: $0) }.count }
        let most = counts.values.max() ?? 0
        if most > 0 { return roster.filter { (counts[$0] ?? 0) * 2 > most } }
        // Everyday words of a job, for members whose keywords do not list them.
        let common = Self.everyday.filter { words in words.value.contains(where: part.contains) }.map(\.key)
        return common.count == 1 ? chain(roster.filter { $0.duty == common[0] }) : []
    }

    private static let everyday = ["销售": ["客户", "买家", "线索", "成交", "愿意付钱", "付费意愿"], "财务": ["利润", "账单", "记账", "报销", "开票", "发票"],
                                   "采购": ["供应商", "采购", "进货"], "产品": ["产品需求", "原型图", "产品规划", "竞品"]]

    private func weakly(_ request: Set<String>) -> [Role] {
        guard !request.isEmpty else { return [] }
        let specialists = byResponsibility(in:roster, request:request)
        return specialists.isEmpty ? experienced(in:roster, request:request) : specialists
    }

    private func byResponsibility(in pool: [Role], request: Set<String>) -> [Role] {
        let scores = pool.map { role in
            (role, request.intersection(Self.terms(role.responsibility)).count)
        }
        guard let best = scores.map(\.1).max(), best > 0 else { return [] }
        return scores.filter { $0.1 == best }.map(\.0)
    }

    // Score one completed task at a time: unrelated work cannot accumulate votes.
    private func experienced(in pool: [Role], request: Set<String>) -> [Role] {
        let scores = pool.map { role in
            (role, completed[role]?.map { request.intersection($0).count }.max() ?? 0)
        }
        guard let best = scores.map(\.1).max(), best > 0 else { return [] }
        return scores.filter { $0.1 == best }.map(\.0)
    }

    private final class Words { let set: Set<String>; init(_ set: Set<String>) { self.set = set } }
    /// Jobs, the last reply and its question are the same for every key the user types. NSCache is thread-safe.
    private nonisolated(unsafe) static let known: NSCache<NSString, Words> = { let cache = NSCache<NSString, Words>(); cache.countLimit = 300; return cache }()

    static func terms(_ text: String) -> Set<String> {
        if let found = known.object(forKey: text as NSString) { return found.set }
        let set = split(text)
        known.setObject(Words(set), forKey: text as NSString)
        return set
    }

    private static func split(_ text: String) -> Set<String> {
        let ignored: Set<String> = ["负责","工作","项目","任务","需要","分析","处理","帮助","查看","看看","一下","内容",
                                    "帮我","这个","那个","这里","那里","应该","为什么","怎么","还是","可以","能不能","一下子",
                                    "之前","刚才","继续","一个","现在","还有","完成","情况","做过","解决","什么","知道","你的","你们","是否","一下啊",
                                    "当前","问题","进行","相关","服务","系统","支持","检查","管理","那个","这个","the","and","for","with"]
        var result = Set<String>()
        let lower = text.lowercased()
        let tokenizer = NLTokenizer(unit:.word)
        tokenizer.setLanguage(.simplifiedChinese)
        tokenizer.string = lower
        for range in tokenizer.tokens(for:lower.startIndex..<lower.endIndex) {
            let word = String(lower[range])
            if (2...40).contains(word.count), !ignored.contains(word),
               word.contains(where:\.isLetter) { result.insert(word) }
        }
        // Keep short topic names stable even when adjacent words change segmentation.
        for label in ["截图","附件","表格","语音","群聊","头像","岗位","简历","报表","看板","宣传","宣发","海报","数据库"] where lower.contains(label) {
            result.insert(label)
        }
        return result
    }

    private func contains(_ text: String, keyword: String) -> Bool {
        let escaped = NSRegularExpression.escapedPattern(for: keyword)
        let pattern = keyword.unicodeScalars.allSatisfy(\.isASCII) ? "(?<![a-zA-Z0-9_])\(escaped)(?![a-zA-Z0-9_])" : escaped
        return text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}

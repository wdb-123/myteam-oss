import Foundation

/// Logical tokens. Cache reads and reasoning are subsets, never added a second time.
public struct TokenUsage: Sendable, Equatable, Codable {
    public let input: Int
    public let cached: Int?
    public let output: Int
    public var total: Int { input + output }

    public init?(input: Int, cached: Int?, output: Int) {
        guard (0...1_000_000_000).contains(input), (0...1_000_000_000).contains(output),
              input + output > 0, cached.map({ (0...input).contains($0) }) ?? true else { return nil }
        self.input = input
        self.cached = cached
        self.output = output
    }

    public static func read(_ usage: [String: Any]?, engine: Engine) -> TokenUsage? {
        guard let usage else { return nil }
        func count(_ key: String) -> Int? {
            guard let n = usage[key] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                  let value = Int(n.stringValue), (0...1_000_000_000).contains(value) else { return nil }
            return value
        }
        // Cursor stream-json gives cache reads and writes separately. Its reasoning
        // tokens already belong to the output count.
        if engine == .cursor, usage["inputTokens"] != nil {
            guard let input = count("inputTokens"), let output = count("outputTokens"),
                  usage["cacheReadTokens"] == nil || count("cacheReadTokens") != nil,
                  usage["cacheWriteTokens"] == nil || count("cacheWriteTokens") != nil else { return nil }
            let reads = count("cacheReadTokens")
            return TokenUsage(input: input + (reads ?? 0) + (count("cacheWriteTokens") ?? 0), cached: reads, output: output)
        }
        guard var input = count("input_tokens"), let output = count("output_tokens") else { return nil }
        let key = engine == .claude ? "cache_read_input_tokens" : "cached_input_tokens"
        let cached = count(key)
        guard usage[key] == nil || cached != nil else { return nil }
        if engine == .claude {
            guard usage["cache_creation_input_tokens"] == nil || count("cache_creation_input_tokens") != nil else { return nil }
            input += (cached ?? 0) + (count("cache_creation_input_tokens") ?? 0)
        }
        return TokenUsage(input: input, cached: cached, output: output)
    }

    public var detail: String {
        "\(total)（输入 \(input)，其中缓存 \(cached.map(String.init) ?? "未知")，输出 \(output)）"
    }
}

public struct SkillComparison: Sendable, Equatable, Codable {
    public let source, digest, duty, name: String
    public let guide: String
    public let cases, triggers: [String]
    public let baseline, trial: Int
    public let draft, original, candidate, judge: TokenUsage?
    public let safe: Bool
    public let date: Date

    public var total: Int? {
        guard let draft, let original, let candidate, let judge else { return nil }
        return draft.total + original.total + candidate.total + judge.total
    }

    /// A quality gain must also justify any extra tokens. Equal performance
    /// requires a material reduction to avoid promoting random length variation.
    public var passed: Bool {
        guard safe, trial >= baseline, let original, let candidate, total != nil else { return false }
        return trial == baseline ? candidate.total * 10 <= original.total * 9
            : trial * original.total >= baseline * candidate.total
    }

    public var recommendation: String {
        guard safe else { return "关键项未过或有退步，保留现行方法" }
        guard total != nil else { return "用量不完整，暂不送审" }
        if trial == baseline {
            return passed ? "同分节省至少 10%，建议审核" : "同分节省不足 10%，保留现行方法"
        }
        return passed ? "质量改善且单位产出未降，建议审核" : "单位产出下降，先精简再测"
    }


    public var report: String {
        func row(_ score: Int, _ usage: TokenUsage?) -> String {
            guard let usage else { return "用量未知" }
            return usage.detail + String(format: "，每千 token %.3f 分", Double(score) * 1000 / Double(usage.total))
        }
        let saving: String
        if let original, let candidate {
            let change = 100 * Double(candidate.total - original.total) / Double(original.total)
            saving = change == 0 ? "两组用量相同。" :
                String(format: change > 0 ? "候选比现行多用 %.1f%%。" : "候选比现行节省 %.1f%%。", abs(change))
        } else { saving = "无法比较用量。" }
        return """
        ## Token 用量
        现行 \(row(baseline, original))
        候选 \(row(trial, candidate))
        提炼 \(draft?.detail ?? "未知")，盲评 \(judge?.detail ?? "未知")。
        整轮 \(total.map(String.init) ?? "未知") token。\(saving)
        盲评分只衡量虚构案例的交付质量。业务收益单独按实际任务回执核算。
        """
    }
}

public struct SkillRun: Sendable, Equatable, Codable, Identifiable {
    public let id: UUID
    public let date: Date
    public let label: String
    public let model: String
    public let usage: TokenUsage?
    public let comparison: SkillComparison?
    public let review: Bool
    public let duty: String
    public let projectID: UUID?
    public let work: Initiative.Work?
    public let member: String?
    public var yuan: Decimal?
    public var evidence: String?

    public init(run: Run, methods: [Capability], engine: Engine, modelID: String? = nil, usage: TokenUsage?, comparison: SkillComparison? = nil, review: Bool = false, date: Date = Date(), projectID: UUID? = nil, work: Initiative.Work? = nil) {
        id = run.id
        self.date = date
        self.review = review || comparison != nil
        duty = comparison?.duty ?? run.assignment.role.duty
        self.projectID = projectID
        self.work = work
        member = run.assignment.role.id
        label = methods.isEmpty ? "缺少适用技能" : methods.map(\.versionLabel).joined(separator: " + ")
        model = ModelChoice(engine: engine, id: run.assignment.modelChoice?.id ?? modelID).label
        self.usage = usage
        self.comparison = comparison
    }
}

public extension Business {
    mutating func track(_ item: SkillRun) {
        guard !item.label.isEmpty, skillRuns?.contains(where: { $0.id == item.id }) != true else { return }
        if skillRuns == nil { skillRuns = [] }
        skillRuns?.append(item)
    }

    mutating func confirmYield(_ id: UUID, yuan: Decimal?, evidence: String) throws {
        guard let i = skillRuns?.firstIndex(where: { $0.id == id && !$0.review }) else {
            throw ClientError("未找到实际任务。")
        }
        let proof = evidence.trimmingCharacters(in: .whitespacesAndNewlines)
        if let yuan {
            guard !yuan.isNaN, !proof.isEmpty, proof.count <= 120,
                  proof.range(of: MemoryNotes.secret, options: .regularExpression) == nil else {
                throw ClientError("请提供 120 字内的非敏感凭据编号或核算依据。")
            }
            guard skillRuns?.contains(where: { $0.id != id && $0.evidence?.lowercased() == proof.lowercased() }) != true else {
                throw ClientError("该凭据已计入其他任务，不能重复归因。")
            }
        }
        skillRuns?[i].yuan = yuan
        skillRuns?[i].evidence = yuan == nil ? nil : proof
    }
}

public struct SkillReturn {
    /// Compare the same cohort across adjacent windows. This signal only
    /// schedules a controlled experiment. It cannot approve a method.
    public static func priorities(_ entries: [SkillRun], now: Date) -> [(duty: String, label: String, tokens: Int)] {
        let window: TimeInterval = 28 * 86400
        let recent = entries.filter { !$0.review && (0..<(2 * window)).contains(now.timeIntervalSince($0.date)) }
        let groups = Dictionary(grouping: recent) { [$0.duty, $0.label, $0.model] }
        var flagged: [(duty: String, label: String, tokens: Int)] = []
        for (key, group) in groups {
            let current = SkillReturn(group.filter { now.timeIntervalSince($0.date) < window })
            guard current.confirmed >= 3, current.confirmed * 2 >= current.count,
                  let rate = current.perThousand else { continue }
            let prior = SkillReturn(group.filter { now.timeIntervalSince($0.date) >= window })
            if rate <= 0 || (prior.confirmed >= 3 && prior.confirmed * 2 >= prior.count && rate < (prior.perThousand ?? 0)) {
                flagged.append((key[0], key[1], current.tokens))
            }
        }
        return flagged.sorted { $0.tokens > $1.tokens }
    }

    public let measured: Int
    public let measuredTokens: Int
    public let count: Int
    public let confirmed: Int
    public let tokens: Int
    public let yuan: Decimal
    public let perThousand: Decimal?
    public init(_ entries: [SkillRun]) {
        let actual = entries.filter { !$0.review }
        let paired = actual.filter { $0.yuan != nil && $0.usage != nil }
        count = actual.count
        measured = actual.compactMap(\.usage).count
        measuredTokens = actual.compactMap(\.usage).map(\.total).reduce(0,+)
        confirmed = paired.count
        tokens = paired.compactMap(\.usage).map(\.total).reduce(0,+)
        yuan = paired.compactMap(\.yuan).reduce(0,+)
        perThousand = tokens > 0 ? yuan * 1000 / Decimal(tokens) : nil
    }
}

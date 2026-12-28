import Foundation
import NaturalLanguage

public extension ToolSession {
    /// An extract, never an AI-generated assertion about what was delivered.
    var contentGuide: String {
        guard upToDate else { return "需人工核对，已排除自动检索" }
        let questions = glimpse.filter { !$0.isEmpty && $0 != title && !TeamResource.sensitive($0) }
        let subject = topics.map(\.rawValue).joined(separator: "、")
        let scope = questions.first.map { "讨论「\($0)」" }
        let latest = questions.last.flatMap { $0 == questions.first ? nil : "后续「\($0)」" }
        let parts = [subject.isEmpty ? nil : subject, scope, latest].compactMap { $0 }
        return parts.isEmpty ? "仅有标题线索，结论请查原文" : parts.joined(separator: " · ")
    }

    var needsTechnicalAccess: Bool { secret || TeamResource.sensitive(title) }
    var discoveryTitle: String { TeamResource.sensitive(title) ? "设备与项目记录（已隐藏敏感标题）" : title }
    var discoverable: Bool { eligibleForDiscovery && !needsTechnicalAccess }
    var eligibleForDiscovery: Bool {
        upToDate && !remote && !SecretarySession.isPrivate(folder) && folder.hasPrefix("/") && folder != "/" &&
            !id.utf8.contains(0)
    }
}

public extension CatalogEntry {
    var discoveryProject: String {
        let name = filed ?? session.place
        return TeamResource.sensitive(name) ? "其他项目" : String(name.prefix(90))
    }
}

public extension Business {
    func guide(for session: ToolSession) -> String {
        if let custom = conversationGuides?[session.id] { return "人工说明 · " + custom }
        return session.contentGuide
    }

    mutating func setGuide(_ raw: String, for id: String) throws {
        let text = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !text.isEmpty else { conversationGuides?.removeValue(forKey: id); return }
        guard text.count <= 180, !TeamResource.sensitive(text) else {
            throw ClientError("说明限 180 字，请去掉凭证、联系方式和敏感信息。")
        }
        if conversationGuides == nil { conversationGuides = [:] }
        conversationGuides?[id] = text
    }

    mutating func excludeSession(_ id: String, excluded: Bool) {
        if excluded { if excludedSessions == nil { excludedSessions = [] }; excludedSessions?.insert(id) }
        else { excludedSessions?.remove(id) }
    }

    func canDiscover(_ entry: CatalogEntry, role: Role) -> Bool {
        level(.talks, for: role.duty) != .none && entry.session.eligibleForDiscovery &&
        (!entry.session.needsTechnicalAccess || (role != .secretary && role.department == .engineering)) &&
        (entry.owner == nil || entry.owner == role.id) &&
        excludedSessions?.contains(entry.id) != true
    }
}

/// Transport only the employee scope. The CLI rechecks it for every search and every page.
/// A helper predating scoped discovery sees an unknown reference, never a raw session ID.
package struct ConversationScope: Codable, Sendable {
    package init(employee: String, duty: String, directory: String) {
        (self.employee, self.duty, self.directory) = (employee, duty, directory)
    }
    let employee, duty, directory: String
    package internal(set) var initial: [String] = []
    // The built-in secretary has no employee row or project directory.
    var selectedOnly: Bool?
    static let secretary = Self(employee: Role.secretary.id, duty: Role.secretary.duty, directory: "")
    var isSecretary: Bool { employee == Role.secretary.id && duty == Role.secretary.duty && directory.isEmpty }
    static let prefix = "discover:"
    package var token: String { get throws { Self.prefix + (try JSONEncoder().encode(self)).base64EncodedString() } }
    static func decode(_ references: Set<String>) -> Self? {
        guard references.count == 1, let value = references.first, value.hasPrefix(prefix),
              let data = Data(base64Encoded: String(value.dropFirst(prefix.count))) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    func authorized(in store: MemoryInterface.Store, session: String? = nil) throws -> [(item: ToolSession, project: String, guide: String)] {
        try store.read("BEGIN")
        let decoder = JSONDecoder()
        var member: Role?
        if isSecretary {
            member = .secretary
        } else {
            try store.read("""
                SELECT name,job,keywords,unit FROM employees LEFT JOIN employee_units ON employee_id=employees.id
                WHERE id=? AND directory=? AND cached=0
                """, [employee, directory]) { row in
                let words = try decoder.decode([String].self, from: Data((row[2] ?? "").utf8))
                member = Role(employee, row[0] ?? "", row[1] ?? "", words, 0, unit: row[3].flatMap(Department.init(rawValue:)))
            }
        }
        guard let member, member.duty == duty else { throw ClientError("员工或项目已变更。") }
        var policy = Business()
        try store.read("SELECT json_extract(data,'$.access'),json_extract(data,'$.excludedSessions'),json_extract(data,'$.conversationGuides') FROM business_records WHERE id=1") { row in
            if let raw = row[0] { policy.access = try decoder.decode([String: [String: DataSet.Level]].self, from: Data(raw.utf8)) }
            if let raw = row[1] { policy.excludedSessions = try decoder.decode(Set<String>.self, from: Data(raw.utf8)) }
            if let raw = row[2] { policy.conversationGuides = try decoder.decode([String: String].self, from: Data(raw.utf8)) }
        }
        guard policy.level(.talks, for: duty) != .none else { throw ClientError("岗位无直接对话读取权限。") }
        var result: [(ToolSession, String, String)] = []
        try store.read("""
            SELECT id,data,owner,project,guess FROM tool_sessions
            WHERE (owner IS NULL OR owner=?1) AND (?2='' OR id=?2)
            AND EXISTS (SELECT 1 FROM tool_turns WHERE session=tool_sessions.id)
            """, [employee, session ?? ""]) { row in
            guard let raw = row[1], let item = try? decoder.decode(ToolSession.self, from: Data(raw.utf8)), item.id == row[0] else { return }
            let entry = CatalogEntry(session: item, chosen: false, owner: row[2], project: row[3], guess: row[4], kept: 1)
            guard policy.canDiscover(entry, role: member) else { return }
            result.append((item, entry.discoveryProject, policy.guide(for: item)))
        }
        return result
    }

    struct Match: Encodable {
        let session, project, title, guide, updated: String
        let matched: [String]
        // Host-side lookup only. Do not add body terms to the catalog returned by MCP.
        let turnTerm: String?
        enum CodingKeys: String, CodingKey { case session, project, title, guide, updated, matched }
    }

    private func keywords(_ text: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .word)
        let sample = String(text.prefix(512)).lowercased()
        // Keep model identifiers intact and short project names even when
        // the language tokenizer splits each Han character into a word.
        if sample.wholeMatch(of: /[a-z0-9]+(?:[-_][a-z0-9]+)+/) != nil, sample.count <= 48 { return [sample] }
        tokenizer.string = sample
        let noise: Set<String> = ["请帮", "帮我", "我们", "这个", "之前", "上次", "一下", "怎么", "什么", "目前", "现在", "项目", "相关", "任务", "继续", "查询", "查看", "找到", "需要", "进度", "进展", "最新", "对话", "会话", "记录", "情况", "the", "and", "for", "with"]
        // Word tokenizers split semantic versions and discard numeric build IDs.
        var terms = sample.matches(of: /[0-9]+(?:\.[0-9]+){1,4}/).prefix(4).map { String($0.output) }
        if terms.isEmpty, (2...16).contains(sample.count), sample.allSatisfy(\.isNumber) { return [sample] }
        let topic = SearchQuery.topic(sample).replacing(/项目|最新|进展|进度|情况/, with: " ")
            .replacing(/^\s*(查询|查看|查|找|搜)(?=.{2})/, with: "")
        for part in topic.split(whereSeparator: { $0.isWhitespace || $0.isPunctuation }) where (2...16).contains(part.count) {
            let word = String(part)
            if word.unicodeScalars.contains(where: { $0.properties.isIdeographic }), !noise.contains(word), !terms.contains(word) {
                terms.append(word)
                if terms.count == 12 { return terms }
            }
        }
        tokenizer.enumerateTokens(in: sample.startIndex..<sample.endIndex) { range, _ in
            let word = String(sample[range])
            if (2...48).contains(word.count), !noise.contains(word), !terms.contains(word), word.contains(where: \.isLetter) {
                terms.append(word)
            }
            return terms.count < 12
        }
        return terms
    }

    /// Only explicit history requests and tool calls run this search. Return
    /// descriptions, never raw turns, and never pad misses with unrelated recents.
    func search(_ query: String, in store: MemoryInterface.Store, projectOnly: Bool = false) throws -> [Match] {
        guard selectedOnly != true else { throw ClientError("本次只读取指定会话。") }
        let terms = keywords(query)
        guard !terms.isEmpty else { return [] }
        let sessions = try authorized(in: store).filter {
            !projectOnly || ($0.item.discoverable && ToolHistory.belongs($0.item.folder, to: directory))
        }
        typealias Ranked = (score: Int, item: ToolSession, match: Match)
        func rank(_ words: [String], approximate: Bool) throws -> [Ranked] {
            var ranked: [Ranked] = []
            // Count distinct turns, capped so a single long thread cannot dominate.
            let clauses = words.indices.map { "WHEN instr(lower(user),?\($0+2)) OR instr(lower(reply),?\($0+2)) THEN ?\($0+2)" }
            let sql = """
                SELECT count(*), min(hit) FROM (
                    SELECT CASE \(clauses.joined(separator: " ")) END AS hit FROM tool_turns
                    WHERE session=?1 AND hit IS NOT NULL LIMIT 12
                )
                """
            for (item, project, guide) in sessions {
                let title = (project + " " + item.title).lowercased()
                let body = (guide + " " + item.glimpse.joined(separator: " ")).lowercased()
                var hits = words.filter { title.contains($0) || body.contains($0) }
                var score = hits.reduce(0) { $0 + (title.contains($1) ? 5 : 3) }
                var turnTerm: String?
                try store.read(sql, [item.id] + words) { row in
                    turnTerm = row[1]
                    score += Int(row[0] ?? "") ?? 0
                    if approximate, hits.isEmpty, let word = row[1] { hits = [word] }
                }
                guard score > 0 else { continue }
                if approximate {
                    score -= 2
                    guard score > 0 else { continue }
                    hits = hits.map { "近似命中 · " + $0 }
                }
                let match = Match(session: item.id, project: project, title: String(item.discoveryTitle.prefix(90)),
                                  guide: String(guide.prefix(190)), updated: item.changed.ISO8601Format(),
                                  matched: hits.isEmpty ? ["原文命中"] : hits, turnTerm: turnTerm)
                ranked.append((score, item, match))
            }
            return ranked
        }

        var ranked = try rank(terms, approximate: false)
        // Retry a weak single-name lookup with one adjacent letter swap.
        // Never guess versions, model codes, or IDs, or widen the authorized set.
        if terms.count == 1, let name = terms.first, name.wholeMatch(of: /[a-z]{5,16}/) != nil,
           !ranked.contains(where: { $0.score >= 3 }) {
            let variants = (1..<name.count).compactMap { index -> String? in
                var letters = Array(name)
                guard letters[index] != letters[index - 1] else { return nil }
                letters.swapAt(index, index - 1)
                return String(letters)
            }
            if !variants.isEmpty {
                let exact = Set(ranked.map { $0.item.id })
                ranked += try rank(variants, approximate: true).filter { !exact.contains($0.item.id) }
            }
        }
        ranked.sort { ($0.score, $0.item.changed, $0.item.id) > ($1.score, $1.item.changed, $1.item.id) }
        return ranked.prefix(10).map(\.match)
    }
}

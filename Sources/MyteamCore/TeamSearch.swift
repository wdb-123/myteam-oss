import Foundation

public struct SearchHit: Identifiable, Equatable, Codable, Sendable {
    public let id: UUID
    /// "群聊", "客户", "Codex" …
    public let source: String
    public let title: String
    public let text: String
    public let date: Date?
    /// Only findings from the web have one.
    public let link: String?
    public let conversation: ConversationReference?
    public init(source: String, title: String, text: String, date: Date?, link: String? = nil, conversation: ConversationReference? = nil) {
        id = UUID()
        self.link = link
        self.conversation = conversation
        self.source = source; self.title = title; self.text = text; self.date = date
    }
}

/// What the user wants found, without the words that only say "please look".
public struct SearchQuery: Equatable, Sendable {
    public let terms: [String]
    let phrase: String
    /// The smallest pieces; longer terms only raise the rank.
    let basic: [String]

    private static let filler = ["帮我", "请", "麻烦", "秘书", "查找", "搜索", "搜一下", "找一下", "翻一下", "查一下", "找找", "看一下", "看看", "一下",
        "之前", "以前", "上次", "曾经", "当时", "我们", "咱们", "聊天记录", "历史记录", "项目的最新对话", "项目的最新会话", "最新对话", "最新会话", "记录", "聊天", "对话", "会话", "群聊", "说过", "提过", "聊过", "讨论过", "讨论", "决定过", "定过",
        "说的", "提的", "聊的", "定的", "有没有", "关于", "相关的", "相关", "信息", "内容", "资料", "在哪里", "在哪", "哪里", "是什么", "什么", "怎么", "多少", "谁", "来着", "吗", "呢", "的"]

    static func topic(_ text: String, secretary: Role = .secretary) -> String {
        var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for word in (Self.filler + secretary.callNames.filter { $0.count > 1 }).sorted(by: { $0.count > $1.count }) { body = body.replacingOccurrences(of: word, with: " ") }
        return body
    }

    /// For an explicit search, every word the user typed counts.
    public init?(_ text: String, secretary: Role = .secretary) {
        var body = Self.topic(text, secretary: secretary)
        body = body.components(separatedBy: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters).union(.symbols))
            .filter { !$0.isEmpty }.joined(separator: " ")
        var words = SecretaryRouter.terms(body)
        for part in body.split(separator: " ") where (2...8).contains(part.count) { words.insert(part.lowercased()) }
        guard !words.isEmpty else { return nil }
        let chosen = Array(words.sorted { ($0.count, $0) > ($1.count, $1) }.prefix(8))
        terms = chosen
        phrase = body.lowercased()
        basic = chosen.filter { term in !chosen.contains { $0 != term && term.contains($0) } }
    }

    /// Only clear questions about the past are answered by looking things up. Everything else stays a task.
    public static func asks(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count <= 80, !text.contains("\n") else { return false }
        func has(_ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }
        if has(#"^(请|帮我|麻烦)?(查找|搜索|搜一下|翻一下)"#) { return true }
        let past = has("之前|以前|上次|曾经|当时|聊天记录|历史记录|历史对话|最新对话|最新会话|说过|提过|聊过|讨论过|决定过|定过")
        let wants = has("找|查|搜|翻|看看|在哪|哪里|什么|怎么(?!办)|多少|谁|有没有|吗|？|\\?|来着")
        let work = has("修复|修改|改成|改一下|优化|实现|开发|重做|继续|写一|生成|新增|删除|部署|发布|测试|按照|根据|参考|为什么")
        return past && wants && !work
    }

    /// Matching terms, longest first in weight. Zero when too little matches.
    public func score(_ text: String) -> Int {
        let lower = text.lowercased()
        let found = terms.filter(lower.contains)
        let hit = basic.filter(lower.contains).count
        guard hit > 0, basic.count <= 2 ? hit == basic.count : hit * 3 >= basic.count * 2 else { return 0 }
        return found.map { min($0.count, 6) }.reduce(0, +) * 10 + (phrase.count > 2 && lower.contains(phrase) ? 40 : 0)
    }

    /// The part of a long text around the first match.
    func excerpt(_ text: String, limit: Int = 700) -> String {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count > limit else { return clean }
        let start = terms.compactMap { clean.range(of: $0, options: .caseInsensitive)?.lowerBound }.min() ?? clean.startIndex
        let from = clean.index(start, offsetBy: -80, limitedBy: clean.startIndex) ?? clean.startIndex
        let to = clean.index(from, offsetBy: limit, limitedBy: clean.endIndex) ?? clean.endIndex
        return (from > clean.startIndex ? "…" : "") + clean[from..<to] + (to < clean.endIndex ? "…" : "")
    }
}

public struct SearchResult: Sendable {
    public var hits: [SearchHit]
    public let checked: Int
    public let total: Int
}

extension Workspace {
    /// Everything recorded inside Myteam.
    func matches(_ query: SearchQuery) -> [(Int, SearchHit)] {
        var found: [(Int, SearchHit)] = []
        func add(_ source: String, _ title: String, _ text: String, _ date: Date?, bonus: Int = 0) {
            let score = query.score(text)
            if score > 0 { found.append((score + bonus, SearchHit(source: source, title: title, text: query.excerpt(text), date: date))) }
        }
        let finished = Dictionary(runs.map { ($0.id, $0.finished) }, uniquingKeysWith: { $1 })
        for (i, event) in events.enumerated() {
            // Later messages win a tie.
            let recent = i * 9 / max(events.count, 1)
            switch event.kind {
            case .user(let text) where !SearchQuery.asks(text): add("群聊", "我", text, nil, bonus: recent)
            case .report(let role, let text, let file): add("群聊", role.title, file?.fullReply(for: text) ?? text, event.run.flatMap { finished[$0] }, bonus: recent)
            default: break
            }
        }
        for memory in memories where !memory.hidden { add("项目记忆", "\(memory.employee) · \(memory.kind.rawValue)", memory.text, memory.created, bonus: 20) }
        for item in decisions where item.status == .answered {
            add("你的决定", item.employee, "\(item.question)\n决定：\(item.answer ?? "")", item.created, bonus: 25)
        }
        return found
    }
}

public enum TeamSearch {
    struct Transcript { let url: URL; let tool: Engine; let modified: Date; let size: Int }

    /// Local only. Reads the CLIs' own transcripts; nothing is uploaded or indexed.
    public static func run(_ query: SearchQuery, in workspace: Workspace, customers: [Customer],
                           home: URL = FileManager.default.homeDirectoryForCurrentUser, limit: Int = 8, seconds: Double = 10) async -> SearchResult {
        var found = workspace.matches(query)
        for item in customers {
            let text = ([item.name, item.stage.rawValue, item.need, item.next, item.source] + item.notes.map(\.text)).filter { !$0.isEmpty }.joined(separator: "\n")
            let score = query.score(text)
            if score > 0 { found.append((score + 25, SearchHit(source: "客户", title: item.name, text: query.excerpt(text), date: item.notes.last?.date ?? item.created))) }
        }
        // Members' own sessions repeat what the group chat already holds.
        let own = Set(workspace.runs.compactMap { $0.thread?.uuidString.lowercased() } + workspace.roles.values.flatMap { state in
            ([state.thread] + state.sessions.map(\.thread)).compactMap { $0?.uuidString.lowercased() }
        })
        let files = transcripts(home).filter { file in !own.contains { file.url.path.lowercased().contains($0) } }
        let deadline = Date().addingTimeInterval(seconds)
        var checked = 0
        await withTaskGroup(of: [(Int, SearchHit)]?.self) { group in
            var next = 0
            func launch() {
                guard next < files.count else { return }
                let file = files[next]
                next += 1
                group.addTask(priority: .utility) { Date() > deadline || Task.isCancelled ? nil : scan(file, query, until: deadline) }
            }
            for _ in 0..<3 { launch() }
            for await part in group {
                if let part { found += part; checked += 1 }
                launch()
            }
        }
        var seen = Set<String>()
        let ordered = found.sorted { ($0.0, $0.1.date ?? .distantPast) > ($1.0, $1.1.date ?? .distantPast) }.map(\.1)
            .filter { seen.insert(String($0.text.prefix(120))).inserted }
        return SearchResult(hits: Array(ordered.prefix(limit)), checked: checked, total: files.count)
    }

    static func transcripts(_ home: URL) -> [Transcript] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        var files: [Transcript] = []
        for (path, tool) in [(".codex/sessions", Engine.codex), (".codex/archived_sessions", .codex), (".claude/projects", .claude), (".cursor/projects", .cursor)] {
            guard let list = FileManager.default.enumerator(at: home.appendingPathComponent(path), includingPropertiesForKeys: keys,
                                                            options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in list {
                if (tool == .cursor && SecretarySession.isPrivate(url.lastPathComponent)) ||
                    ["node_modules", "canvases", "subagents"].contains(url.lastPathComponent) { list.skipDescendants(); continue }
                guard url.pathExtension == "jsonl", let info = try? url.resourceValues(forKeys: Set(keys)), info.isRegularFile == true else { continue }
                files.append(Transcript(url: url, tool: tool, modified: info.contentModificationDate ?? .distantPast, size: info.fileSize ?? 0))
            }
        }
        return files.sorted { $0.modified > $1.modified }
    }

    /// Finds matching lines in the raw bytes first, so huge tool outputs are never parsed. Nil when out of time.
    static func scan(_ file: Transcript, _ query: SearchQuery, until deadline: Date) -> [(Int, SearchHit)]? {
        guard let data = try? Data(contentsOf: file.url, options: .alwaysMapped), !data.isEmpty else { return [] }
        var best: [(Int, SearchHit)] = []
        var project: String?
        var timedOut = false
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            var visited = Set<Int>()
            let spellings = query.terms.flatMap { term in
                term.allSatisfy(\.isASCII) ? Array(Set([term, term.uppercased(), term.capitalized])) : [term]
            }
            for needle in spellings.map({ Array($0.utf8) }) {
                var at = 0
                while at < raw.count, let hit = memmem(base + at, raw.count - at, needle, needle.count) {
                    if Date() > deadline || Task.isCancelled { timedOut = true; return }
                    let position = UnsafeRawPointer(hit) - base
                    var start = position
                    while start > 0, position - start < 400_000, raw[start - 1] != 10 { start -= 1 }
                    let end = memchr(base + position, 10, raw.count - position).map { UnsafeRawPointer($0) - base } ?? raw.count
                    at = end + 1
                    guard end - start < 400_000, start == 0 || raw[start - 1] == 10, visited.insert(start).inserted,
                          let line = message(Data(bytes: base + start, count: end - start), file.tool) else { continue }
                    let score = query.score(line.text)
                    guard score > 0 else { continue }
                    if project == nil { project = line.project ?? folder(file, raw) }
                    let name = line.project ?? project ?? ""
                    best.append((score, SearchHit(source: file.tool.rawValue, title: (line.user ? "我" : "AI") + (name.isEmpty ? "" : " · \(name)"),
                                                  text: query.excerpt(line.text), date: line.date ?? file.modified)))
                    // Two per conversation are enough to recognise it.
                    best.sort { ($0.0, $0.1.date!) > ($1.0, $1.1.date!) }
                    if best.count > 2 { best.removeLast() }
                }
            }
        }
        return timedOut && best.isEmpty ? nil : best
    }

    private static func folder(_ file: Transcript, _ raw: UnsafeRawBufferPointer) -> String? {
        switch file.tool {
        case .codex:
            guard let end = memchr(raw.baseAddress!, 10, raw.count).map({ UnsafeRawPointer($0) - raw.baseAddress! }), end < 2_000_000,
                  let record = try? JSONSerialization.jsonObject(with: Data(bytes: raw.baseAddress!, count: end)) as? [String: Any],
                  let cwd = (record["payload"] as? [String: Any])?["cwd"] as? String else { return nil }
            return URL(fileURLWithPath: cwd).lastPathComponent
        case .cursor:
            let parts = file.url.pathComponents
            return parts.firstIndex(of: "projects").flatMap { parts.indices.contains($0 + 1) ? parts[$0 + 1] : nil }?.split(separator: "-").last.map(String.init)
        case .claude: return nil
        }
    }

    struct Line { let user: Bool; let text: String; let date: Date?; let project: String? }

    /// Only what was said: no tool output, system instructions, hidden reasoning or interim progress.
    static func message(_ data: Data, _ tool: Engine) -> Line? {
        guard let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let body: [String: Any]
        switch tool {
        case .codex:
            guard let payload = record["payload"] as? [String: Any], payload["type"] as? String == "message" else { return nil }
            if let phase = payload["phase"] as? String, phase != "final_answer" { return nil }
            body = payload
        case .claude, .cursor:
            guard record["isSidechain"] as? Bool != true, record["isMeta"] as? Bool != true, let inner = record["message"] as? [String: Any] else { return nil }
            body = inner
        }
        guard let role = (body["role"] ?? record["role"]) as? String, role == "user" || role == "assistant" else { return nil }
        var text = body["content"] as? String ?? (body["content"] as? [[String: Any]] ?? []).compactMap { part in
            ["text", "input_text", "output_text"].contains(part["type"] as? String) ? part["text"] as? String : nil
        }.joined(separator: "\n")
        if tool == .cursor, let open = text.range(of: "<user_query>"), let close = text.range(of: "</user_query>"), open.upperBound <= close.lowerBound {
            text = String(text[open.upperBound..<close.lowerBound])
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if role == "user", text.hasPrefix("<") || text.hasPrefix("# AGENTS.md") { return nil }
        guard !text.isEmpty else { return nil }
        let stamp = (record["timestamp"] as? String).flatMap { try? Date($0, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) }
        return Line(user: role == "user", text: text, date: stamp, project: (record["cwd"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent })
    }
}

import Foundation

/// The account behind one tool has no usage left. Nothing else may trigger a change of engine.
public struct QuotaExhausted: LocalizedError, Sendable {
    public let engine: Engine
    public let resets: Date?
    public var errorDescription: String? { "\(engine.rawValue) 额度已用完。" }

    private static let pattern = #"(?i)usage_limit_reached|usage limit reached|(hit|reached|exceeded) your [\w' -]{0,40}(limit|quota)|insufficient_quota|quota exceeded|credit balance is too low|out of (usage|extra usage|credits|usage credits)\b"#

    /// Some Claude Code versions append the reset time as "…limit reached|1767225600".
    static func detect(_ text: String, engine: Engine, now: Date = Date()) -> QuotaExhausted? {
        guard text.range(of: pattern, options: .regularExpression) != nil else { return nil }
        var resets: Date?
        if let range = text.range(of: #"reached\|\d{10}\b"#, options: .regularExpression),
           let seconds = TimeInterval(text[range].suffix(10)) {
            let date = Date(timeIntervalSince1970: seconds)
            if date > now, date < now.addingTimeInterval(31 * 86_400) { resets = date }
        }
        return QuotaExhausted(engine: engine, resets: resets)
    }
}

/// A tool allowed to stand in when the preferred one runs out of quota.
public struct BackupEngine: Equatable, Sendable, Codable {
    public var engine: Engine
    /// Consent to edit this member's current project. Never exceeds the member's own access.
    public var write: Bool
    public init(engine: Engine, write: Bool = false) { self.engine = engine; self.write = write }
}

/// One exchange between the user and a member, whichever tool produced the answer.
struct MemberTurn {
    let instruction: String
    let reply: String
    /// Missing for conversations recorded before runs were linked to replies.
    let run: RunRecord?
}

/// The Codex conversation a member started from, for tools that cannot inherit it.
public struct OriginHistory: Sendable {
    public let through: String
    public let messages: [HistoryMessage]
    public let complete: Bool
    static let byteLimit = 60_000

    /// Turns come newest first. Only finished ones count, and nothing at or before the checkpoint is repeated.
    public init?(newestFirst turns: [[String: Any]], checkpoint: String?, reachedStart: Bool) throws {
        var kept: [HistoryMessage] = [], newest: String?, bytes = 0, complete = reachedStart
        for turn in turns {
            guard let id = turn["id"] as? String else { continue }
            if id == checkpoint { complete = true; break }
            guard turn["status"] as? String == "completed" else { continue }
            let rows = try HistoryPage(result: ["data": [turn]], finalOnly: true).messages
            bytes += rows.reduce(0) { $0 + $1.text.utf8.count }
            guard kept.isEmpty || bytes <= Self.byteLimit else { complete = false; break }
            newest = newest ?? id
            kept = rows.map { HistoryMessage(id: $0.id, user: $0.user, text: Handoff.short($0.text, 12_000)) } + kept
        }
        guard let newest, !kept.isEmpty else { return nil }
        (through, messages, self.complete) = (newest, kept, complete)
    }
}

/// The part of a member's conversation that the tool taking over has not seen.
/// Recent turns go over in full and older ones in brief, so a change of tool never silently loses a turn.
public struct Handoff: Sendable {
    private struct Row: Encodable { let tool, user, reply: String; let completed: Bool; let files: [String]? }
    private struct Line: Encodable { let user, reply: String }
    private let rows: [Row]
    private let earlier: [Line]
    private let interrupted: Engine?
    private let origin: OriginHistory?
    public var count: Int { rows.count + earlier.count }
    public let omitted: Int
    static let byteLimit = 120_000
    static let earlierLimit = 24_000

    static func short(_ text: String, _ limit: Int) -> String {
        text.count > limit ? text.prefix(limit) + "……（此处有节选）" : text
    }

    init?(_ turns: [MemberTurn], continuing instruction: String?, origin: OriginHistory? = nil) {
        guard !turns.isEmpty || origin != nil else { return nil }
        self.origin = origin
        var picked: [Row] = []
        var bytes = 0
        for turn in turns.reversed() {
            let row = Row(tool: turn.run?.engine.rawValue ?? "未记录", user: Self.short(turn.instruction, 6_000), reply: Self.short(turn.reply, 12_000),
                          completed: turn.run?.outcome != .stopped, files: turn.run?.files.map { Array($0.prefix(60)) })
            let size = row.user.utf8.count + row.reply.utf8.count + (row.files ?? []).reduce(0) { $0 + $1.utf8.count + 4 } + 120
            // The newest turn is always handed over, the rest must fit.
            guard picked.isEmpty || bytes + size <= Self.byteLimit else { break }
            bytes += size
            picked.append(row)
        }
        rows = picked.reversed()
        var brief: [Line] = []
        bytes = 0
        for turn in turns.dropLast(picked.count).reversed() {
            let line = Line(user: Self.short(turn.instruction, 120), reply: Self.short(turn.reply, 200))
            bytes += line.user.utf8.count + line.reply.utf8.count + 30
            guard bytes <= Self.earlierLimit else { break }
            brief.append(line)
        }
        earlier = brief.reversed()
        omitted = turns.count - picked.count - brief.count
        if let last = turns.last, let run = last.run, run.outcome == .stopped, last.instruction == instruction {
            interrupted = run.engine
        } else { interrupted = nil }
    }

    func background() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        func json(_ value: some Encodable) throws -> String { String(decoding: try encoder.encode(value), as: UTF8.self) }
        var parts = ["""
        【对话交接 · 你接手的是同一位成员，以下是用户与该成员之前的对话，按时间顺序】
        tool 是当时执行的工具，user 是用户的话，reply 是当时的回复，files 是执行期间改动的文件。仅供接续上下文，不重复执行已完成的任务。
        """]
        if let origin {
            parts.append("最初的原对话，user=true 是用户发言：\(origin.complete ? "" : "更早的部分太长，未列出。")\n" + (try json(origin.messages)))
        }
        if !earlier.isEmpty { parts.append("较早的对话，只列要点：\(omitted > 0 ? "另有 \(omitted) 轮更早的未列出。" : "")\n" + (try json(earlier))) }
        if !rows.isEmpty { parts.append("最近的对话：\n" + (try json(rows))) }
        parts.append("【对话交接结束】")
        if let interrupted { parts.append("本次任务刚由 \(interrupted.rawValue) 执行，因额度用完或中断而未完成，可能已改动部分文件。先检查当前文件状态，从中断处继续，不要从头重做或覆盖已有进展。") }
        return parts.joined(separator: "\n")
    }
}

/// A question only the user can settle. The member stops there and resumes with the answer.
public struct Decision: Identifiable, Equatable, Sendable {
    public enum Status: String, Sendable { case open, answered, dismissed }
    public let id: UUID
    public let employeeID: String
    public let employee: String
    public let project: String
    public let question: String
    public let options: [String]
    public let created: Date
    public internal(set) var status: Status = .open
    public internal(set) var answer: String?
}

enum DecisionBlock {
    static let fence = "myteam-ask"
    static let instruction = """
    遇到以下情况不要自行决定：改变产品或代码方向、花钱、对外发布或联系他人、删除重要数据。先做完不受影响的部分，然后停下，在回复末尾附上代码块，用户会看到并回答。一次只问一个最关键的问题，最多 4 个选项。没有需要决定的事就不要附这个代码块。格式：
    ```\(fence)
    问题：……
    选项：……
    选项：……
    ```
    """

    static func parse(_ inner: String) -> (question: String, options: [String])? {
        var question: String?
        var options: [String] = []
        for line in inner.split(whereSeparator: \.isNewline) {
            let entry = line.trimmingCharacters(in: CharacterSet(charactersIn: "-*• \t"))
            guard let colon = entry.firstIndex(where: { $0 == "：" || $0 == ":" }) else { continue }
            let label = entry[..<colon].trimmingCharacters(in: .whitespaces)
            let value = entry[entry.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !value.isEmpty else { continue }
            if label == "问题", question == nil { question = String(value.prefix(500)) }
            else if label.hasPrefix("选项"), options.count < 4, !options.contains(value) { options.append(String(value.prefix(200))) }
        }
        return question.map { ($0, options) }
    }
}

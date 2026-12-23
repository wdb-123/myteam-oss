import Foundation

/// What one member learned from the user's corrections. It belongs to the member, not to the team:
/// it follows them to every tool, and it only counts after the user confirms it.
public struct EmployeeLesson: Identifiable, Equatable, Sendable, Codable {
    public let id: UUID
    public internal(set) var text: String
    /// The user's own words it came from. A suggestion without them is not kept.
    public let quote: String
    /// The project folder it applies to. nil means every task.
    public internal(set) var project: String?
    public let created: Date
    public internal(set) var pending: Bool
    /// Last confirmed or edited. The oldest ones are put away first.
    public internal(set) var touched: Date
    /// Over the limit. Kept, shown, but no longer sent.
    public internal(set) var shelved: Bool?

    public var inUse: Bool { !pending && shelved != true }

    /// Lessons in use per member.
    public static let limit = 30
    /// Suggestions one task may leave.
    public static let perTask = 2
    public static let textLimit = 120
    static let quoteLimit = 200
    /// What one task carries at most.
    static let byteLimit = 4_000

    init(text: String, quote: String, project: String?, created: Date = Date()) {
        id = UUID()
        (self.text, self.quote, self.project, self.created) = (text, quote, project, created)
        pending = true
        touched = created
    }

    /// A suggestion as the member writes it in the memory block.
    struct Draft: Equatable {
        let quote: String
        /// Only for the project the task ran in.
        let local: Bool
    }

    static let instruction = """
    用户这次纠正了你的做法、退回了你的交付，或明确说了「以后要/不要……」时，可以把它记成你自己的工作经验，用户确认后你以后每次任务都会带着。\
    格式为「经验：以后怎么做（依据：用户原话）」，只适用于当前项目的写「经验@本项目：……」。依据必须逐字摘自用户本次的话，每条不超过 \(textLimit) 字，每次最多 \(perTask) 条。\
    只记用户明确要求的做法，不记你自己的猜测，也不记项目事实。
    """

    /// Members often write 用户原话「……」. Only the words inside the outer quotes are the user's.
    public static func unwrap(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for (open, close) in [("「", "」"), ("“", "”"), ("\"", "\""), ("『", "』")] {
            // Only an outer wrapping with a short label before it, never quotes inside the user's own sentence.
            if text.hasSuffix(close), let start = text.firstIndex(of: Character(open)), text.distance(from: text.startIndex, to: start) <= 8,
               let end = text.lastIndex(of: Character(close)), start < end {
                text = String(text[text.index(after: start)..<end])
                break
            }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Words compared without spaces or line breaks, so a quote that wraps still counts.
    static func plain(_ text: String) -> String {
        text.filter { !$0.isWhitespace && !"“”\"「」『』".contains($0) }
    }
}

extension MemoryNotes {
    /// 「经验：先给结论（依据：以后先给结论）」. Returns nil when the line is not a lesson.
    static func lesson(_ body: String, target: String) -> Note? {
        guard let mark = body.range(of: #"[（(]\s*依据\s*[:：]([\s\S]+)[）)]\s*$"#, options: .regularExpression) else { return nil }
        let quote = EmployeeLesson.unwrap(String(body[mark].drop { $0 != "：" && $0 != ":" }.dropFirst().dropLast()))
        guard let text = clean(String(body[..<mark.lowerBound])), text.count <= EmployeeLesson.textLimit,
              quote.count >= 2, quote.count <= EmployeeLesson.quoteLimit, clean(quote) != nil else { return nil }
        return Note(kind: .convention, text: text, lesson: EmployeeLesson.Draft(quote: quote, local: target == "本项目"))
    }
}

extension Workspace {
    public func lessons(of role: Role) -> [EmployeeLesson] { roles[role]?.lessons ?? [] }

    /// Suggestions waiting for the user, newest last.
    public var pendingLessons: [(role: Role, lesson: EmployeeLesson)] {
        employees.flatMap { role in lessons(of: role).filter(\.pending).map { (role, $0) } }
            .sorted { $0.lesson.created < $1.lesson.created }
    }

    /// Keeps a member's suggestions only when they quote what the user actually said in this task.
    mutating func hold(_ notes: [MemoryNotes.Note], for role: Role, said: String, project: String?) {
        guard roles[role] != nil else { return }
        let words = EmployeeLesson.plain(said)
        var kept = 0
        for note in notes where kept < EmployeeLesson.perTask {
            guard let draft = note.lesson, words.contains(EmployeeLesson.plain(draft.quote)) else { continue }
            let scope = draft.local ? project : nil
            guard !lessons(of: role).contains(where: { $0.text == note.text && $0.project == scope }) else { continue }
            let list = lessons(of: role) + [EmployeeLesson(text: note.text, quote: draft.quote, project: scope)]
            roles[role]?.lessons = list
            kept += 1
        }
    }

    public mutating func confirm(_ lesson: EmployeeLesson, of role: Role) {
        change(lesson, of: role) { $0.pending = false; $0.shelved = nil; $0.touched = Date() }
        shelveOldLessons(of: role)
    }

    /// The user rewrites a lesson. Saving also confirms it.
    public mutating func revise(_ lesson: EmployeeLesson, of role: Role, text: String, onlyProject: Bool) throws {
        guard let words = MemoryNotes.clean(text) else { throw ClientError("经验不能为空，也不能包含密码或密钥。") }
        guard words.count <= EmployeeLesson.textLimit else { throw ClientError("每条经验最多 \(EmployeeLesson.textLimit) 字。") }
        let project = onlyProject ? (lesson.project ?? roles[role]?.directory) : nil
        if onlyProject, project == nil { throw ClientError("这名成员还没有项目，只能设为所有任务都用。") }
        change(lesson, of: role) { $0.text = words; $0.project = project; $0.pending = false; $0.shelved = nil; $0.touched = Date() }
        shelveOldLessons(of: role)
    }

    /// Declining a suggestion and deleting a lesson are the same: it is gone.
    public mutating func drop(_ lesson: EmployeeLesson, of role: Role) {
        let rest = lessons(of: role).filter { $0.id != lesson.id }
        roles[role]?.lessons = rest.isEmpty ? nil : rest
    }

    private mutating func change(_ lesson: EmployeeLesson, of role: Role, _ edit: (inout EmployeeLesson) -> Void) {
        guard var list = roles[role]?.lessons, let i = list.firstIndex(where: { $0.id == lesson.id }) else { return }
        edit(&list[i])
        roles[role]?.lessons = list
    }

    /// Past the limit the ones confirmed longest ago are put away, not deleted.
    private mutating func shelveOldLessons(of role: Role) {
        guard var list = roles[role]?.lessons else { return }
        let active = list.indices.filter { !list[$0].pending }.sorted { list[$0].touched > list[$1].touched }
        for (rank, i) in active.enumerated() { list[i].shelved = rank < EmployeeLesson.limit ? nil : true }
        roles[role]?.lessons = list
    }

    /// The part of a task that says who this member has become. Project lessons first, then the ones that
    /// bear on the task, then the rest, newest first, until the space runs out.
    public func lessonBrief(for role: Role, directory: String?, task: String) -> String? {
        let usable = lessons(of: role).filter { $0.inUse && ($0.project == nil || $0.project == directory) }
        guard !usable.isEmpty else { return nil }
        let terms = MemoryRelevance.terms(task)
        let ranked = usable.sorted {
            let a = ($0.project != nil ? 1 : 0, MemoryRelevance.score($0.text, terms, minimum: 1) > 0 ? 1 : 0, $0.touched)
            let b = ($1.project != nil ? 1 : 0, MemoryRelevance.score($1.text, terms, minimum: 1) > 0 ? 1 : 0, $1.touched)
            return a.0 != b.0 ? a.0 > b.0 : a.1 != b.1 ? a.1 > b.1 : a.2 > b.2
        }
        var lines: [String] = [], bytes = 0
        for item in ranked {
            let line = "- " + item.text
            guard bytes + line.utf8.count <= EmployeeLesson.byteLimit else { break }
            bytes += line.utf8.count + 1
            lines.append(line)
        }
        let done = runs.filter { $0.employeeID == role.id && $0.outcome == .completed }.count
        return """
        【你的工作经验 · 用户确认过的做法，每次任务都照做】
        \(lines.joined(separator: "\n"))\(lines.count < ranked.count ? "\n（另有 \(ranked.count - lines.count) 条这次放不下）" : "")
        \(done > 0 ? "你已经为这个团队完成过 \(done) 次任务。" : "")用户本次的要求和权限优先于这些经验。
        【工作经验结束】
        """
    }
}

import Foundation

/// A complete profile for a new member, written by HR. Nobody joins until the user approves exactly this text.
public struct HireRequest: Equatable, Sendable {
    public var name = ""
    public var unit: Department?
    public var job = ""
    public var words: [String] = []
    public var avatar = 0
    public var engine: Engine = .codex
    public var backup: Engine?
    public var access: EmployeeAccess = .workspaceWrite
    /// The lead's name. Nil reports to the user.
    public var lead: String?
    /// Goes to the member with every task, whichever tool carries it out.
    public var handbook = ""

    static let fence = "myteam-hire"
    static let perReply = 3
    public static let handbookLimit = 6_000
    private static let heading = "新成员档案，确认后上岗："

    /// How the chat mentions it. The profile itself is on the card.
    public var notice: String { "「\(name)」的档案已备好，确认后上岗" }

    /// The whole profile in one readable text. This is what gets stored and what approval reads back.
    public var question: String {
        """
        \(Self.heading)
        姓名：\(name)
        职能：\(unit?.rawValue ?? "自动识别")
        岗位职责：\(job)
        关键词：\(words.joined(separator: "、"))
        头像：\(Self.label(avatar))
        AI：\(engine.rawValue)
        备用：\(backup?.rawValue ?? "无")
        权限：\(access.label)\(lead.map { "\n上级：\($0)" } ?? "")
        配置文件：
        \(handbook)
        """
    }

    public static func label(_ avatar: Int) -> String {
        EmployeeAvatar.pokemon.first { $0.id == avatar }?.label ?? "机器人\(avatar + 1)"
    }
    public static var avatarNames: [String] { EmployeeAvatar.pokemon.map(\.label) + EmployeeAvatar.robots.map(label) }

    /// Unknown values fall back to the cautious choice: read only, Codex, the first robot.
    init?(block: String) {
        let lines = block.components(separatedBy: .newlines)
        for (index, line) in lines.enumerated() {
            let entry = line.trimmingCharacters(in: CharacterSet(charactersIn: "-*• \t"))
            guard let colon = entry.firstIndex(where: { $0 == "：" || $0 == ":" }) else { continue }
            let value = entry[entry.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            switch entry[..<colon].trimmingCharacters(in: .whitespaces) {
            case "姓名":
                let rejected = CharacterSet.controlCharacters.union(.init(charactersIn: "@＠,，:：;；"))
                name = String(value.components(separatedBy: rejected).joined().prefix(24)).trimmingCharacters(in: .whitespaces)
            case "职能": unit = Department.allCases.first { value.caseInsensitiveCompare($0.rawValue) == .orderedSame }
            case "岗位职责": job = String(value.prefix(1_500))
            case "关键词":
                var seen = Set<String>()
                words = Array(value.components(separatedBy: .init(charactersIn: "、，,；;")).map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { (1...40).contains($0.count) && seen.insert($0.lowercased()).inserted }.prefix(30))
            case "头像": avatar = (EmployeeAvatar.pokemon.map(\.id) + EmployeeAvatar.robots).first { Self.label($0) == value } ?? 0
            case "AI": engine = Engine.allCases.first { $0.rawValue.caseInsensitiveCompare(value) == .orderedSame } ?? .codex
            case "备用": backup = Engine.allCases.first { $0.rawValue.caseInsensitiveCompare(value) == .orderedSame }
            case "权限": access = value == EmployeeAccess.workspaceWrite.label ? .workspaceWrite : .readOnly
            case "上级": lead = ["", "无", "CEO", "用户"].contains(value) ? nil : String(value.prefix(24))
            case "配置文件":
                // Everything below belongs to the handbook, whatever it looks like.
                handbook = String(([value] + lines[(index + 1)...]).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.handbookLimit))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            default: break
            }
            if !handbook.isEmpty { break }
        }
        if backup == engine { backup = nil }
        guard !name.isEmpty, !job.isEmpty, !handbook.isEmpty else { return nil }
    }

    /// Reads a stored profile back. Anything else is an ordinary question.
    public init?(question: String) {
        guard question.hasPrefix(Self.heading + "\n"), let found = HireRequest(block: String(question.dropFirst(Self.heading.count + 1))),
              found.question == question else { return nil }
        self = found
    }

    /// Ready to save, or to open in the editor for changes first.
    public func form(directory: String) -> EmployeeForm {
        var form = EmployeeForm()
        form.name = name
        form.unit = unit
        form.job = job
        form.words = words.joined(separator: "，")
        form.avatar = avatar
        form.directory = directory
        form.engine = engine
        form.access = EmployeeAccess.byDefault(form.engine, in: form.directory)
        form.backups = backup.map { [BackupEngine(engine: $0, write: form.access == .workspaceWrite)] } ?? []
        form.handbook = handbook
        form.lead = lead
        return form
    }
}

public extension Workspace {
    /// The member exists from here on. HR is not started again for it.
    @discardableResult
    mutating func hire(_ form: EmployeeForm, for decision: Decision) throws -> Role {
        guard let i = decisions.firstIndex(where: { $0.id == decision.id && $0.status == .open }) else { throw ClientError("这份档案已处理。") }
        let role = try upsert(form)
        decisions[i].status = .answered
        decisions[i].answer = "已上岗：\(role.title)"
        events.append(GroupEvent(kind: .report(role, "我已上岗，负责：\(role.responsibility)\n\n在群聊 @\(role.title) 就能给我派活。", nil)))
        return role
    }

    /// Who is already there, so HR does not create a second one for the same job.
    var rosterText: String {
        employees.map { role in
            let state = roles[role]
            return "- \(role.title)（\(role.duty)，头像\(HireRequest.label(role.index))\(lead(of: role).map { "，上级 \($0.title)" } ?? "")\(state?.isCached == true ? "，缓存中" : "")）：\(role.responsibility.prefix(120))"
        }.joined(separator: "\n")
    }
}

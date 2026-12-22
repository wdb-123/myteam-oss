import Foundation

/// A working method for one job, written by a member. It does nothing until the user approves exactly this text.
/// The same text is what gets stored, exported to a file and imported again.
public struct CapabilityRequest: Equatable, Sendable {
    public var name = ""
    public var duty = ""
    public var purpose = ""
    public var effects: [Capability.Effect] = []
    public var triggers: [String] = []
    public var needs: [String] = []
    public var example: String?
    public var guide = ""

    init() {}

    static let fence = "myteam-skill"
    static let perReply = 2
    private static let heading = "新岗位能力，同意后启用："

    /// How the chat mentions it. The method itself is on the card.
    public var notice: String { "「\(name)」能力已写好，同意后\(duty)岗位就能用" }

    public var question: String {
        """
        \(Self.heading)
        名称：\(name)
        岗位：\(duty)
        用途：\(purpose)
        作用：\(effects.map(\.label).joined(separator: "、"))
        触发词：\(triggers.joined(separator: "、"))
        需要资料：\(needs.isEmpty ? "无" : needs.joined(separator: "；"))
        示例任务：\(example ?? "无")
        工作方法：
        \(guide)
        """
    }

    /// Says what is wrong, so the member's draft is never dropped without a reason.
    init(block: String) throws {
        func list(_ text: String, _ marks: String) -> [String] {
            var seen = Set<String>()
            return text.components(separatedBy: .init(charactersIn: marks)).map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && $0 != "无" && seen.insert($0.lowercased()).inserted }
        }
        let lines = block.components(separatedBy: .newlines)
        var labels: [String] = []
        for (index, line) in lines.enumerated() {
            let entry = line.trimmingCharacters(in: CharacterSet(charactersIn: "-*• \t"))
            guard let colon = entry.firstIndex(where: { $0 == "：" || $0 == ":" }) else { continue }
            let value = entry[entry.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            switch entry[..<colon].trimmingCharacters(in: .whitespaces) {
            case "名称": name = value
            case "岗位": duty = DataSet.duties.first { $0.caseInsensitiveCompare(value) == .orderedSame } ?? value
            case "用途": purpose = value
            case "作用": labels = list(value, "、，,；;")
            case "触发词": triggers = list(value, "、，,；;")
            case "需要资料": needs = list(value, "；;")
            case "示例任务": example = value.isEmpty || value == "无" ? nil : value
            case "工作方法":
                // Everything below belongs to the method, whatever it looks like.
                guide = ([value] + lines[(index + 1)...]).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            default: break
            }
            if !guide.isEmpty { break }
        }
        effects = Capability.Effect.allCases.filter { labels.contains($0.label) }
        let allowed = Capability.Effect.allCases.filter { !$0.external }.map(\.label)
        guard (2...20).contains(name.count) else { throw ClientError("名称需要 2 到 20 个字。") }
        guard (1...12).contains(duty.count) else { throw ClientError("没有写明给哪个岗位。") }
        guard !purpose.isEmpty, purpose.count <= 200 else { throw ClientError("用途需要写一句话，不超过 200 字。") }
        guard !labels.isEmpty, labels.allSatisfy(allowed.contains) else {
            throw ClientError("自己加的能力只能 \(allowed.joined(separator: "、"))。联系外人、花钱、操作硬件和读取外部平台需要专门的审批程序。")
        }
        guard (1...12).contains(triggers.count), triggers.allSatisfy({ (2...20).contains($0.count) }) else { throw ClientError("触发词需要 1 到 12 个，每个 2 到 20 个字。") }
        guard needs.count <= 8, needs.allSatisfy({ $0.count <= 100 }), (example?.count ?? 0) <= 200 else { throw ClientError("需要资料或示例任务太长。") }
        guard example.map({ text in triggers.contains { text.range(of: $0, options: .caseInsensitive) != nil } }) ?? true else { throw ClientError("示例任务里没有出现触发词，派活时会用不上。") }
        guard !guide.isEmpty, guide.utf8.count <= Capability.guideLimit else { throw ClientError("工作方法不能为空，也不能超过约 1300 个汉字。") }
        guard !guide.contains("```"), !guide.contains("【工作方法结束】") else { throw ClientError("工作方法里不能有代码块。") }
        guard block.range(of: MemoryNotes.secret, options: .regularExpression) == nil else { throw ClientError("内容里像是有密码或密钥，请去掉。") }
    }

    /// Reads a stored or imported text back. Anything else is an ordinary question.
    public init?(question: String) {
        let text = question.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix(Self.heading + "\n"), let found = try? CapabilityRequest(block: String(text.dropFirst(Self.heading.count + 1))),
              found.question == text else { return nil }
        self = found
    }

    /// For a file the user picked: the reason when it cannot be used.
    public static func reading(_ text: String) throws -> CapabilityRequest {
        let text = text.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix(heading) else { throw ClientError("这不是 Myteam 导出的能力文件。") }
        return try CapabilityRequest(block: String(text.dropFirst(heading.count)))
    }

    /// "给皮卡丘加一个整理报价的能力", "教会阿数检查日志", "改进报价对比这个能力".
    static func asked(in text: String) -> Bool {
        // Creating a member is a different job, also when the sentence mentions what they should be able to do.
        if text.contains(/招聘|招人|招[一个位]|新成员|新员工|(加|增|添|建)[^，。；\n]{0,8}(员工|成员)/) { return false }
        return text.contains(/(加|增|添|新|写|做|建|创|教|学|改|更新|优化|完善)[^，。；！？\n]{0,24}(能力|技能|工作方法|skill|Skill|SKILL)/) || text.contains(/(教会|学会)[^，。；！？\n]{2,}/)
    }
}

/// One approved text. Versions are only added, so every earlier one can be used again.
public struct CapabilityVersion: Codable, Equatable, Sendable, Identifiable {
    public let module: String
    public let number: Int
    public let text: String
    /// The member who wrote it. Nil when the user imported it.
    public let authorID: String?
    public let created: Date
    public var id: String { "\(module)/\(number)" }
}

/// Methods added by the team. Part of the team's database, so backups and a move to another computer include them.
public struct CapabilityShelf: Codable, Equatable, Sendable {
    public internal(set) var versions: [CapabilityVersion] = []
    /// Which version of each method is in use. None means it is switched off.
    public internal(set) var active: [String: Int] = [:]
    public init() {}

    /// The methods that create members and methods. Nothing written by a member may replace them.
    static let fixed: Set<String> = ["employee-hire", "capability-write", "skill-review", "local-projects"]

    public func history(of module: String) -> [CapabilityVersion] { versions.filter { $0.module == module }.sorted { $0.number > $1.number } }
    public var modules: [String] {
        var seen = Set<String>()
        return versions.map(\.module).filter { seen.insert($0).inserted }
    }

    static func same(_ name: String, _ duty: String, _ request: CapabilityRequest) -> Bool {
        name.caseInsensitiveCompare(request.name) == .orderedSame && duty == request.duty
    }
    /// Methods that end in a program step keep their exact form.
    static func replaceable(_ item: Capability) throws {
        guard !fixed.contains(item.id), item.stage == .ready, item.connector == nil, !item.guide.contains("```") else {
            throw ClientError("「\(item.name)」是内置流程，不能替换，请换一个名称。")
        }
    }

    /// The same name in the same job is a new version. A built-in method can be improved that way too.
    func module(for request: CapabilityRequest, among builtin: [Capability]) throws -> String {
        if let known = builtin.first(where: { Self.same($0.name, $0.duty, request) }) {
            try Self.replaceable(known)
            return known.id
        }
        let mine = versions.last { version in CapabilityRequest(question: version.text).map { Self.same($0.name, $0.duty, request) } ?? false }
        return mine?.module ?? "own-" + UUID().uuidString.lowercased()
    }

    public mutating func add(_ request: CapabilityRequest, by author: String?, among builtin: [Capability]) throws {
        // What is stored must read back as the same thing.
        guard CapabilityRequest(question: request.question) == request else { throw ClientError("能力内容无法保存，请让成员重新整理。") }
        let module = try module(for: request, among: builtin)
        let number = (versions.filter { $0.module == module }.map(\.number).max() ?? 0) + 1
        versions.append(CapabilityVersion(module: module, number: number, text: request.question, authorID: author, created: Date()))
        active[module] = number
    }

    public mutating func use(_ number: Int?, of module: String) throws {
        guard number == nil || versions.contains(where: { $0.module == module && $0.number == number }) else { throw ClientError("找不到这个版本。") }
        active[module] = number
    }

    /// Built-in methods with the team's own on top.
    public func over(_ builtin: [Capability]) -> [Capability] {
        var result = builtin
        for module in modules {
            guard let number = active[module], let version = versions.first(where: { $0.module == module && $0.number == number }),
                  let request = CapabilityRequest(question: version.text) else { continue }
            let item = Capability(request, id: module, version: number)
            if let i = result.firstIndex(where: { $0.id == module }) { result[i] = item } else { result.append(item) }
        }
        return result
    }
}

public extension Archive {
    /// One approval, one method in use. Asking for approval twice changes nothing.
    mutating func approve(_ decision: Decision, among builtin: [Capability]) throws {
        guard let i = projects.decisions.firstIndex(where: { $0.id == decision.id && $0.status == .open }),
              let request = CapabilityRequest(question: projects.decisions[i].question) else { throw ClientError("这个能力已处理。") }
        var next = shelf ?? CapabilityShelf()
        try projects.check(request)
        try next.add(request, by: decision.employeeID, among: builtin)
        shelf = next
        projects.settle(i, "已启用")
        projects.capabilities = next.over(builtin)
    }
}

public extension Archive {
    /// A file the user picked and confirmed. Same checks, no member as author.
    mutating func adopt(_ request: CapabilityRequest, among builtin: [Capability]) throws {
        var next = shelf ?? CapabilityShelf()
        try projects.check(request)
        try next.add(request, by: nil, among: builtin)
        shelf = next
        projects.capabilities = next.over(builtin)
    }

    /// Switches a method off, on, or back to an earlier version.
    mutating func use(_ number: Int?, of module: String, among builtin: [Capability]) throws {
        guard var next = shelf else { return }
        try next.use(number, of: module)
        shelf = next
        projects.capabilities = next.over(builtin)
    }
}

extension Workspace {
    mutating func settle(_ index: Int, _ answer: String) {
        decisions[index].status = .answered
        decisions[index].answer = answer
        events.append(GroupEvent(kind: .clarify("\(CapabilityRequest(question: decisions[index].question).map { "「\($0.name)」已启用，\($0.duty)岗位从下一个任务开始使用。" } ?? answer)")))
    }

    /// Who learns: the member or the job that the sentence names.
    static func learners(in text: String, among roster: [Role]) -> [Role] {
        guard CapabilityRequest.asked(in: text) else { return [] }
        let named = roster.filter { text.contains($0.title) || text.contains($0.shortName) }
        if !named.isEmpty { return named }
        return roster.filter { text.range(of: "给\($0.duty)") != nil || text.range(of: "\($0.duty)(岗|岗位|成员|同事)", options: .regularExpression) != nil }
    }
}

public extension Workspace {
    /// What the writer has to know: the methods that exist, and the present text of one that should be improved.
    func methodFacts(for text: String) -> [String: String] {
        let list = capabilities.filter { $0.stage == .ready && !$0.guide.isEmpty }
        let named = list.filter { text.contains($0.name) && !CapabilityShelf.fixed.contains($0.id) }.prefix(1)
        return ["岗位": duties.joined(separator: "、"),
                "能力": list.map { "- \($0.name)（\($0.duty)）：\($0.triggers.joined(separator: "、"))" }.joined(separator: "\n"),
                "原文": named.map { "「\($0.name)」现在的写法：\n作用：\($0.effects.map(\.label).joined(separator: "、"))\n\($0.guide)" }.first ?? "没有指定要改进的能力"]
    }

    /// The jobs that exist: the usual ones and those of the present members.
    var duties: [String] { DataSet.duties + Set(employees.map(\.duty)).subtracting(DataSet.duties).sorted() }

    func check(_ request: CapabilityRequest) throws {
        guard duties.contains(request.duty) else { throw ClientError("没有「\(request.duty)」这个岗位。可选：\(duties.joined(separator: "、"))。") }
        // Said at once, so the user never gets a card that cannot be approved.
        if let known = capabilities.first(where: { CapabilityShelf.same($0.name, $0.duty, request) }) { try CapabilityShelf.replaceable(known) }
    }

    /// Words that already call another job. The secretary would have to ask who is meant.
    func clashes(of request: CapabilityRequest) -> [String] {
        let words = Set(request.triggers.map { $0.lowercased() })
        return capabilities.filter { $0.stage == .ready && $0.duty != request.duty }.flatMap { item in
            item.triggers.filter { words.contains($0.lowercased()) }.map { "「\($0)」已用于\(item.duty)的「\(item.name)」" }
        }
    }
}

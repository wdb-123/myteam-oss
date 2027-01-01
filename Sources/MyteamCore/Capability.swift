import Foundation

/// One thing a job can do, independent of which AI tool carries it out.
/// A module is a folder: `capability.json` says what it is, `GUIDE.md` says how to do it.
public struct Capability: Identifiable, Codable, Equatable, Sendable {
    public enum Stage: String, Codable, Sendable { case planned, ready }
    /// What running the module touches. Everything from `collect` on reaches outside the project.
    public enum Effect: String, Codable, Sendable, CaseIterable {
        case analyse, draft, code, collect, contact, spend, device
        public var label: String {
            switch self {
            case .analyse: "分析资料"
            case .draft: "起草"
            case .code: "改代码"
            case .collect: "读取外部平台"
            case .contact: "联系外部的人"
            case .spend: "花钱"
            case .device: "操作硬件"
            }
        }
        public var external: Bool { ![.analyse, .draft, .code].contains(self) }
    }

    public let id: String
    public let name: String
    /// Matches `Role.duty`, so a module follows the job and not one member.
    public let duty: String
    public let purpose: String
    public let stage: Stage
    public let effects: [Effect]
    /// Words that tell the secretary this module is wanted.
    public let triggers: [String]
    /// The program inside Myteam that performs the outside part after approval.
    public enum Connector: String, Codable, Sendable { case publicSearch = "public-search" }
    public let connector: Connector?
    /// What the user has to provide or decide before it works.
    public let needs: [String]
    /// Opening line put in the composer.
    public let example: String?
    public private(set) var guide = ""
    /// Set for a method the team wrote itself.
    public private(set) var version: Int?
    private enum CodingKeys: String, CodingKey { case id, name, duty, purpose, stage, effects, triggers, connector, needs, example }

    public static let guideLimit = 4_000

    init(_ request: CapabilityRequest, id: String, version: Int) {
        (self.id, name, duty, purpose) = (id, request.name, request.duty, request.purpose)
        (stage, effects, triggers, connector) = (.ready, request.effects, request.triggers, nil)
        (needs, example, guide) = (request.needs, request.example, request.guide)
        self.version = version
    }

    /// The text of an installed plugin's skill, for the one task that calls it.
    public init(skill: String, text: String) {
        (id, name, duty, purpose) = (skill, "插件技能 /" + skill, "", "用户在本次任务里指定")
        (stage, effects, triggers, connector, needs, example, guide) = (.ready, [], [], nil, [], nil, text)
    }

    /// A broken module stops loading with its name in the message. Nothing is skipped silently.
    public static func load(from folder: URL) throws -> [Capability] {
        let entries = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
        var found: [Capability] = []
        for entry in entries where (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            do {
                var item = try JSONDecoder().decode(Capability.self, from: Data(contentsOf: entry.appendingPathComponent("capability.json")))
                let guide = entry.appendingPathComponent(["team-resources","local-projects","paper-translate","paper-triage","paper-guide","paper-reproduce","paper-reading"].contains(item.id) ? "SKILL.md" : "GUIDE.md")
                if FileManager.default.fileExists(atPath: guide.path) {
                    item.guide = try String(contentsOf: guide, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                try item.validate(folder: entry.lastPathComponent)
                found.append(item)
            } catch { throw ClientError("能力模块 \(entry.lastPathComponent) 无法加载：\(error.localizedDescription)") }
        }
        return found.sorted { ($0.duty, $0.stage == .ready ? 0 : 1, $0.id) < ($1.duty, $1.stage == .ready ? 0 : 1, $1.id) }
    }

    func validate(folder: String) throws {
        guard id == folder, ![name, duty, purpose].contains(where: \.isEmpty), !effects.isEmpty else { throw ClientError("名称、岗位、用途或作用范围不完整。") }
        guard stage == .ready else { return }
        // Reading public data has an approved executor. Nothing else outside does, so no file may claim otherwise.
        if let effect = effects.first(where: { $0.external && !($0 == .collect && connector == .publicSearch) }) { throw ClientError("「\(effect.label)」还没有审批和执行程序，不能标为可用。") }
        guard !guide.isEmpty, guide.utf8.count <= Self.guideLimit, !triggers.isEmpty, !triggers.contains(where: { $0.count < 2 }) else {
            throw ClientError("可用的模块需要触发词和不超过 \(Self.guideLimit) 字节的 GUIDE.md。")
        }
    }

    /// Puts current facts into the guide: which sources exist (never a key), who is in the team.
    public func filling(_ facts: [String: String]) -> Capability {
        // Only built-in methods may ask for facts: a method written by a member never pulls in more than it shows.
        guard version == nil else { return self }
        var copy = self
        for (name, value) in facts { copy.guide = copy.guide.replacingOccurrences(of: "{\(name)}", with: value) }
        return copy
    }

    func wanted(in text: String) -> Bool {
        if localProjects { return localProjectQuery(text) != nil }
        return stage == .ready && triggers.contains { text.range(of: $0, options: .caseInsensitive) != nil }
    }

    /// Added to the prompt of any tool, so switching tools does not change the method.
    static func background(_ items: [Capability]) -> String {
        guard !items.isEmpty else { return "" }
        return "【本岗位的工作方法 · 本次任务适用】\n" + items.map { "## \($0.name)\n\($0.guide)" }.joined(separator: "\n\n") + "\n【工作方法结束】"
    }
}

public extension Workspace {
    /// Ready modules of this member's job that the task asks for.
    func capabilities(for task: Assignment, projectWork: Initiative.Work? = nil, canWrite: Bool = false) -> [Capability] {
        // The project form owns search consent. Never ask a project to use the separate chat collector.
        if let projectWork {
            return projectMethods(task, work: projectWork, canWrite: canWrite)
        }
        if task.context == nil, task.readOnly != true, task.attachments == nil, task.references == nil,
           let local = capabilities.first(where: { $0.localProjectQuery(task.instruction) != nil }) { return [local] }
        if let review = reviewMethod(for: task) { return [review] }
        // A remark on a profile that still waits for approval needs the same method again.
        let revising = openDecisions.contains { $0.employeeID == task.role.id && HireRequest(question: $0.question) != nil }
        // Anyone may be asked to write a method down, also the member who will use it.
        let drafting = openDecisions.contains { $0.employeeID == task.role.id && $0.question == task.context && CapabilityRequest(question: $0.question) != nil }
        if drafting || CapabilityRequest.asked(in: task.instruction), let method = capabilities.first(where: { $0.id == "capability-write" && $0.stage == .ready }) {
            return [method] + wanted(by: task, revising: false).filter { $0.id != "employee-hire" && $0.id != method.id }.prefix(1)
        }
        let matches = wanted(by: task, revising: revising)
        if let collector = matches.first(where: { $0.id == "demand-research" }),
           let method = capabilities.first(where: { $0.id == "product-discovery" && $0.stage == .ready }) {
            return [collector, method]
        }
        return Array(matches.prefix(2))
    }

    private func wanted(by task: Assignment, revising: Bool) -> [Capability] {
        capabilities.filter { $0.duty == task.role.duty && ($0.wanted(in: task.instruction) || revising && $0.id == "employee-hire" && $0.stage == .ready) }
    }
}

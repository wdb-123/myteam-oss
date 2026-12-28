import Foundation

public struct GroupEvent: Identifiable, Sendable, Codable {
    public enum Kind: Sendable, Codable {
        case user(String)
        case dispatch([Assignment])
        case clarify(String)
        case report(Role, String, Artifact?)
    }
    public let id: UUID
    public let kind: Kind
    public let branchID: UUID?
    /// Only user messages carry a send time. Earlier archives have no clock for them.
    public let sentAt: Date?
    public let direct: Bool?
    // Optional for older events. Store routing terms, never a second copy of the reply.
    struct Routing: Codable, Sendable {
        let directory: String
        let topics: Set<String>
    }
    let routing: Routing?
    /// Links a reply to its execution record.
    public let run: UUID?
    /// What the secretary found. Optional, so older versions still read the event as plain text.
    public let hits: [SearchHit]?
    package var secretaryActivity: [String]?
    // A secretary reply may arrive after unrelated dispatches.
    package var secretaryReplyID: UUID?
    package var secretaryFiles: [ChatAttachment]?
    /// Handed out by a project, not typed by the user.
    public let automatic: Bool?
    /// One per assignment of a dispatch, in order. Missing in older chats.
    public let runs: [UUID]?
    /// Calendar date at dispatch, including retries that start after midnight.
    var routineOccurrence: RoutineOccurrence?
    /// Only questions raised by this reply. Absent on older events.
    public internal(set) var decisionIDs: [UUID]?
    /// The lead who handed it to one of its people.
    public let by: String?
    /// The lead's own task that this one is a part of.
    public let parent: UUID?
    init(id: UUID = UUID(), kind: Kind, sentAt: Date? = nil, direct: Bool? = nil, routing: Routing? = nil, run: UUID? = nil, hits: [SearchHit]? = nil, automatic: Bool? = nil, runs: [UUID]? = nil, by: String? = nil, parent: UUID? = nil, branchID: UUID? = nil) {
        self.branchID = branchID
        self.sentAt = sentAt
        self.runs = runs
        self.parent = parent
        self.by = by
        self.automatic = automatic
        self.hits = hits
        self.routing = routing
        self.run = run
        self.id = id; self.kind = kind; self.direct = direct
    }
}

public struct Artifact: Identifiable, Hashable, Sendable, Codable {
    public let id: String
    public let role: Role
    public let filename: String
    public let title: String
    public let body: String

    /// Early builds duplicated each reply in the file board and the chat event.
    public var isLegacyRunReport: Bool {
        UUID(uuidString: id) != nil && filename == "run-\(id.prefix(6).lowercased()).md"
            && title.hasSuffix(" · 任务回报") && body.contains("\n\n任务：")
    }

    /// Old versions kept only 160 characters in the bubble, but the complete
    /// response follows the task in its report. Never replace an unrelated reply.
    public func fullReply(for message: String) -> String {
        guard message.last == "…", message.count == 161,
              let start = body.range(of: "\n\n" + message.dropLast(), options: .backwards) else { return message }
        let reply = body[body.index(start.lowerBound, offsetBy:2)...]
        return reply.count > 160 ? String(reply) : message
    }

    /// Task and reply of a report written by the first versions, if it belongs to this project.
    public func exchange(in directory: String, reply message: String) -> (task: String, reply: String)? {
        guard let marker = body.range(of: "\n\n任务："), body[..<marker.lowerBound].hasSuffix(" · " + directory) else { return nil }
        let reply = fullReply(for: message)
        let rest = body[marker.upperBound...]
        let end = rest.range(of: "\n\n" + reply, options: .backwards)?.lowerBound ?? rest.range(of: "\n\n")?.lowerBound ?? rest.endIndex
        return (String(rest[..<end]), reply)
    }

    public init(id: String, role: Role, filename: String, title: String, body: String) {
        self.id = id; self.role = role; self.filename = filename; self.title = title; self.body = body
    }

    public static let examples: [Artifact] = [
        .init(id: "regression", role: .xdec, filename: "test-report.md", title: "回归测试报告", body: "本地演示 · 样例数据\n\n已通过 24 项 · 剩余 3 项\n\n✓  数据加载与预处理\n✓  模型前向推理\n✓  评估指标计算\n○  多卡一致性校验待测"),
        .init(id: "results", role: .xdec, filename: "results.json", title: "测试结果", body: "{\n  \"demo\": true,\n  \"passed\": 24,\n  \"pending\": 3\n}"),
        .init(id: "readme", role: .xdec, filename: "README.md", title: "项目说明", body: "X-Dec 负责感知与回归验证。\n\n这里的文件和任务均为内置示例。"),
        .init(id: "train", role: .pi, filename: "train-summary.md", title: "训练摘要", body: "本地演示 · 样例数据\n\n示例训练指标未发现异常波动。"),
    ]
}

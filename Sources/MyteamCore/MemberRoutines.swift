import Foundation

/// The scheduled tasks one member owns, handed to a task that may write. The member asks for changes
/// with myteam_routines; Myteam applies them after the reply, checked again against the member's tasks.
public struct MemberRoutines: Codable, Sendable, Equatable {
    public struct Item: Codable, Sendable, Equatable {
        public let id: UUID
        let title, task, time, rhythm: String
        let paused, running: Bool
        let folder: String
    }

    public struct Change: Codable, Sendable, Equatable {
        public enum Action: String, Codable, Sendable, CaseIterable { case add, update, pause, resume, stop, delete }
        public let action: Action
        public let id: UUID?
        public var title, task, time: String?
        /// 1 is Sunday. Empty means every day.
        public var days: [Int]?
        public var web: Bool?
        public init(action: Action, id: UUID?, title: String? = nil, task: String? = nil, time: String? = nil, days: [Int]? = nil, web: Bool? = nil) {
            (self.action, self.id, self.title, self.task, self.time, self.days, self.web) = (action, id, title, task, time, days, web)
        }
    }

    public let member: String
    public let items: [Item]
    public static let variable = "MYTEAM_MEMBER_ROUTINES"
    public static let changeVariable = "MYTEAM_MEMBER_ROUTINE_CHANGES"
    public static let changeLimit = 10

    public init(member: String, routines: [Routine]) {
        self.member = member
        items = routines.filter { $0.member == member }.map {
            Item(id: $0.id, title: $0.title, task: $0.task, time: $0.time, rhythm: $0.rhythm, paused: $0.paused, running: $0.run != nil, folder: $0.folder)
        }
    }

    static let instruction = """
    【定时任务】你可以用 myteam_routines 查看、新建、修改、暂停、恢复、停掉这一次或删除你自己负责的定时任务。改动在这一轮结束后生效，Myteam 会在对话里告诉用户。只在用户本轮明确要求时修改，不要自行删除。
    """

    static var tool: [String: Any] {
        ["name": "myteam_routines", "title": "管理我的定时任务",
         "description": "列出或修改你负责的定时任务。action=list 列出；add 新建（title、task、time 必填）；update 修改（传 id 和要改的字段）；pause、resume、stop（停掉正在做的这一次）、delete 传 id。改动在本轮结束后生效。",
         "inputSchema": ["type": "object", "additionalProperties": false, "required": ["action"], "properties": [
            "action": ["type": "string", "enum": ["list"] + Change.Action.allCases.map(\.rawValue)],
            "id": ["type": "string", "description": "list 返回的任务 id"],
            "title": ["type": "string", "description": "不超过 40 字"],
            "task": ["type": "string", "description": "每次要做什么"],
            "time": ["type": "string", "description": "每天几点开始，24 小时制，例如 08:30"],
            "days": ["type": "array", "items": ["type": "integer", "minimum": 1, "maximum": 7], "description": "星期几执行，1 是周日，2 是周一；不传或空表示每天"],
            "web": ["type": "boolean", "description": "是否允许联网检索"]]] as [String: Any],
         "annotations": ["readOnlyHint": false, "destructiveHint": true, "idempotentHint": false, "openWorldHint": false]]
    }

    /// Answers one call. Changes are appended to the file Myteam prepared for this task.
    func call(_ input: [String: Any], changes: URL) throws -> String {
        let action = input["action"] as? String ?? ""
        if action == "list" {
            guard !items.isEmpty else { return "你现在没有负责的定时任务。" }
            let data = try JSONEncoder().encode(items)
            return String(decoding: data, as: UTF8.self)
        }
        guard let kind = Change.Action(rawValue: action) else { throw ClientError("action 只能是 list、add、update、pause、resume、stop、delete。") }
        guard FileManager.default.fileExists(atPath: changes.path) else { throw ClientError("本次任务不能修改定时任务。") }
        let id = (input["id"] as? String).flatMap(UUID.init(uuidString:))
        func text(_ key: String, limit: Int) throws -> String? {
            guard let value = input[key] else { return nil }
            guard let raw = value as? String else { throw ClientError("\(key) 应该是文字。") }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= limit else { throw ClientError("\(key) 不能为空，也不能超过 \(limit) 字。") }
            return trimmed
        }
        var change = Change(action: kind, id: kind == .add ? nil : id,
                            title: try text("title", limit: 40), task: try text("task", limit: 6_000), time: try text("time", limit: 5),
                            days: (input["days"] as? [Any])?.compactMap { ($0 as? NSNumber)?.intValue }, web: input["web"] as? Bool)
        if let time = change.time, Self.minutes(time) == nil { throw ClientError("time 要写成 08:30 这样的 24 小时制时间。") }
        if let days = change.days, !days.allSatisfy({ (1...7).contains($0) }) { throw ClientError("days 只能是 1 到 7，1 是周日。") }
        let item: Item?
        if kind == .add {
            guard change.title != nil, change.task != nil, change.time != nil else { throw ClientError("新建定时任务要写 title、task 和 time。") }
            item = nil
        } else {
            guard let id, let found = items.first(where: { $0.id == id }) else { throw ClientError("没有这个 id 的定时任务。先用 action=list 查你负责的任务。") }
            item = found
            if kind != .update { (change.title, change.task, change.time, change.days, change.web) = (nil, nil, nil, nil, nil) }
            else if change.title == nil, change.task == nil, change.time == nil, change.days == nil, change.web == nil {
                throw ClientError("请写明要改的字段：title、task、time、days 或 web。")
            }
        }
        let earlier = Self.read(changes)
        guard earlier.count < Self.changeLimit else { throw ClientError("本次任务最多改 \(Self.changeLimit) 次定时任务。") }
        let handle = try FileHandle(forWritingTo: changes)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: JSONEncoder().encode(change) + Data([10]))
        let name = item.map { "「\($0.title)」" } ?? "「\(change.title ?? "")」"
        let verb = ["add": "新建", "update": "修改", "pause": "暂停", "resume": "恢复", "stop": "停掉这一次", "delete": "删除"][kind.rawValue] ?? kind.rawValue
        return "已记下：\(verb)\(name)。这一轮结束后生效，Myteam 会在对话里告诉用户。"
    }

    public static func read(_ file: URL) -> [Change] {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { try? JSONDecoder().decode(Change.self, from: Data($0.utf8)) }
    }

    public static func minutes(_ time: String) -> Int? {
        let parts = time.split(separator: ":")
        guard parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]), (0..<24).contains(h), (0..<60).contains(m) else { return nil }
        return h * 60 + m
    }
}

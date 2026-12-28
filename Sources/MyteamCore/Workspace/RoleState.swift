import Foundation

import Foundation

public struct Run: Identifiable, Equatable, Sendable, Codable {
    public let id: UUID
    public let assignment: Assignment
    init(_ assignment: Assignment) { self.id = UUID(); self.assignment = assignment }
    init(id: UUID, assignment: Assignment) { self.id = id; self.assignment = assignment }
}

/// A conversation left behind when its employee moved to another tool or project.
struct ParkedSession: Equatable, Sendable, Codable {
    let engine: Engine
    let directory: String
    let thread: UUID?
    let source: UUID?
    let syncedTurn: String?
    let readMemory: Int?
    var owedMemory: [Int]?
}

public struct RoleState: Sendable, Codable {
    /// At most one entry per tool and project. The active conversation is never listed here.
    private var parked: [ParkedSession]?
    var sessions: [ParkedSession] {
        get { parked ?? [] }
        set { parked = newValue.isEmpty ? nil : newValue }
    }
    /// Last project memory this thread has already received.
    var readMemory: Int?
    /// Older memories that did not fit yet.
    var owedMemory: [Int]?
    private var backupList: [BackupEngine]?
    /// Stand-ins in the order they take over.
    public internal(set) var backups: [BackupEngine] {
        get { backupList ?? [] }
        set { backupList = newValue.isEmpty ? nil : newValue }
    }
    public internal(set) var handbook: String?
    /// Learned from the user's corrections. Belongs to the member whatever tool they use.
    public internal(set) var lessons: [EmployeeLesson]?
    /// The member who hands out and checks this one's work. One level only.
    public internal(set) var lead: String?
    /// Per project: the conversation starts over at this event after "new session".
    var freshStart: [String: Int]?

    mutating func startOver(at event: Int) {
        thread = nil
        linkedSource = nil
        guard let directory else { return }
        sessions = sessions.filter { $0.directory != directory }
        freshStart = (freshStart ?? [:]).merging([directory: event]) { $1 }
    }

    public func hasSession(with engine: Engine, directory: String?) -> Bool {
        sessions.contains { $0.engine == engine && $0.directory == directory }
    }

    var position: Int?
    var cached: Bool?
    public var isCached: Bool { cached == true }
    public internal(set) var engine: Engine = .codex
    public internal(set) var preferredModelID: String?
    var pendingSwitch: PendingSwitch?
    public var nextModel: ModelChoice { pendingSwitch?.choice ?? ModelChoice(engine: engine, id: preferredModelID) }
    public var switchingModel: Bool { pendingSwitch != nil }
    public internal(set) var directory: String?
    // Missing in legacy archives. Only an explicit grant enables writes.
    private var writeEnabled: Bool?
    public internal(set) var access: EmployeeAccess {
        get { writeEnabled == true ? .workspaceWrite : .readOnly }
        set { writeEnabled = newValue == .workspaceWrite }
    }
    public internal(set) var thread: UUID? { didSet { if thread != oldValue { syncedTurn = nil; readMemory = nil; owedMemory = nil } } }
    public internal(set) var linkedSource: UUID? { didSet { if linkedSource != oldValue { syncedTurn = nil } } }
    public internal(set) var syncedTurn: String?
    public var needsFork: Bool { linkedSource != nil && thread == nil }
    public internal(set) var retry: Assignment?
    public internal(set) var current: Run?
    public internal(set) var pending: [Run] = []
    /// Owner messages (their dispatch events) that reached the running task while it worked.
    public internal(set) var delivered: [UUID]?
    public internal(set) var history: [String] = []
    public init() {}
    public var preview: String { current.map { "处理中：\($0.assignment.instruction)" } ?? history.last ?? "等待任务" }
}

import Foundation
import SQLite3

/// A reference is metadata only, not a copy of history and not an instruction.
public struct ConversationReference: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let project: String
    public let engine: Engine

    init(snapshot event: UUID, branch: ConversationBranch) {
        id = "branch:" + event.uuidString
        title = "分支起点之前的完整问答（只读快照）"
        project = branch.directory
        engine = branch.choice.engine
    }

    public init(_ entry: CatalogEntry) {
        id = entry.id
        title = entry.session.title
        project = entry.session.folder
        engine = entry.session.engine
    }
}

/// A bounded page from the existing indexed transcript. The session+sequence
/// unique index supplies the range; no project discovery or transcript scan.
public struct ReferencedConversationPage: Codable, Sendable {
    public struct Turn: Codable, Sendable {
        public let turn: Int
        public let date: Date?
        public let user, reply: String
        public let userLength, replyLength, offset: Int
        public let nextOffset: Int?
    }
    public let session: String
    public let turns: [Turn]
    public let nextBefore: Int?

    public static func read(database: URL, session: String, query: String = "", before: Int? = nil,
                            turn: Int? = nil, offset: Int = 0, limit: Int = 5) throws -> Self {
        let store = try MemoryInterface.Store(database, readOnly: true)
        return try read(store: store, session: session, query: query, before: before, turn: turn, offset: offset, limit: limit)
    }

    // A discovery grant and the page it admits must use the same SQLite snapshot.
    static func read(store: MemoryInterface.Store, session: String, query: String, before: Int?,
                     turn: Int?, offset: Int, limit: Int) throws -> Self {
        guard !session.isEmpty, !session.utf8.contains(0), query.utf8.count <= 1024, (1...10).contains(limit), offset >= 0,
              offset < Int.max - 4_000, turn != nil || offset == 0,
              turn == nil || (before == nil && query.isEmpty), before.map({ $0 >= 0 }) != false,
              turn.map({ $0 >= 0 }) != false else { throw ClientError("无效的参考会话分页参数。") }
        let db = store.connection
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        func prepare(_ sql: String) throws {
            sqlite3_finalize(stmt); stmt = nil
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw ClientError("会话库查询失败。") }
        }
        func bind(_ index: Int32, _ value: String) {
            sqlite3_bind_text(stmt, index, value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }
        // The MCP allowlist includes a single frozen dispatch, never the live parents.
        var prefix = ""
        var snapshot: String?
        if session.hasPrefix("branch:") {
            guard let id = UUID(uuidString: String(session.dropFirst(7))) else { throw ClientError("分支标识无效。") }
            try prepare("SELECT body FROM group_events WHERE id=?1")
            bind(1, id.uuidString)
            guard sqlite3_step(stmt) == SQLITE_ROW, let bytes = sqlite3_column_text(stmt, 0),
                  let event = try? JSONDecoder().decode(GroupEvent.self, from: Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0)))),
                  event.id == id, case .dispatch(let tasks) = event.kind, let task = tasks.first,
                  let branch = task.branch, event.branchID == branch.id, let archive = task.branchHistory?.archive else {
                throw ClientError("分支历史快照不可用。")
            }
            snapshot = String(decoding: try JSONEncoder().encode(archive), as: UTF8.self)
            prefix = """
            WITH tool_turns AS (
                SELECT ?1 AS session, key AS seq, json_extract(value,'$.user') AS user,
                       json_extract(value,'$.reply') AS reply, NULL AS date
                FROM json_each(?7)
            )
            """
        } else {
            try prepare("SELECT 1 FROM tool_sessions WHERE id=?1")
            bind(1, session)
            guard sqlite3_step(stmt) == SQLITE_ROW else { throw ClientError("这个原始会话已不存在，请重新选择。") }
        }
        let chunk = 4_000
        let conditions = turn != nil ? " AND seq=?5" : " AND seq < ?5 AND (?6='' OR instr(lower(user),lower(?6))>0 OR instr(lower(reply),lower(?6))>0)"
        try prepare(prefix + " SELECT seq,substr(user,?2,?3),substr(reply,?2,?3),length(user),length(reply),date FROM tool_turns WHERE session=?1\(conditions) ORDER BY seq DESC LIMIT ?4")
        bind(1, session)
        sqlite3_bind_int64(stmt, 2, Int64(offset + 1))
        sqlite3_bind_int(stmt, 3, Int32(chunk))
        sqlite3_bind_int(stmt, 4, Int32(turn == nil ? limit + 1 : 1))
        sqlite3_bind_int64(stmt, 5, Int64(turn ?? before ?? Int.max))
        if turn == nil { bind(6, query) }
        if let snapshot { bind(7, snapshot) }
        var rows: [Turn] = [], more = false, bytes = 0
        while true {
            let status = sqlite3_step(stmt)
            if status == SQLITE_DONE { break }
            guard status == SQLITE_ROW else { throw ClientError("会话库读取失败，请稍后重试。") }
            if rows.count == limit { more = true; break }
            func text(_ index: Int32) -> String {
                guard let bytes = sqlite3_column_text(stmt, index) else { return "" }
                return String(decoding: UnsafeBufferPointer(start: bytes, count: Int(sqlite3_column_bytes(stmt, index))), as: UTF8.self)
            }
            let userLength = Int(sqlite3_column_int64(stmt, 3)), replyLength = Int(sqlite3_column_int64(stmt, 4))
            let user = text(1), reply = text(2)
            bytes += user.utf8.count + reply.utf8.count + 256
            if !rows.isEmpty, bytes > 40_000 { more = true; break }
            let date = sqlite3_column_type(stmt, 5) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 5))
            rows.append(Turn(turn: Int(sqlite3_column_int64(stmt, 0)), date: date, user: user, reply: reply, userLength: userLength,
                             replyLength: replyLength, offset: offset, nextOffset: max(userLength, replyLength) > offset + chunk ? offset + chunk : nil))
        }
        return Self(session: session, turns: rows, nextBefore: more ? rows.last?.turn : nil)
    }
}

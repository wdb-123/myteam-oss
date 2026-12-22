import Foundation
import SQLite3

/// A single serialized connection. Callers may lock a whole operation that
/// includes a transaction and updates to in-memory state after COMMIT.
package final class SQLiteConnection: @unchecked Sendable {
    private let connection: OpaquePointer
    private let mutex = NSRecursiveLock()
    private let failure: @Sendable (String) -> any Error

    package init(url: URL, failure: @escaping @Sendable (String) -> any Error) throws {
        self.failure = failure
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        var pointer: OpaquePointer?
        guard sqlite3_open_v2(url.path, &pointer, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK,
              let pointer else {
            sqlite3_close(pointer)
            throw failure("数据库打开失败。")
        }
        connection = pointer
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        sqlite3_busy_timeout(pointer, 2000)
        try sql("PRAGMA foreign_keys=ON")
        // Text that was taken out, such as a password, must not stay behind in unused pages.
        try sql("PRAGMA secure_delete=ON")
        try sql("PRAGMA journal_mode=WAL")
        try sql("PRAGMA synchronous=FULL")
    }

    deinit { sqlite3_close(connection) }

    package func locked<T>(_ work: () throws -> T) rethrows -> T {
        mutex.lock()
        defer { mutex.unlock() }
        return try work()
    }

    package func transaction(_ work: () throws -> Void) throws {
        try locked {
            try sql("BEGIN IMMEDIATE")
            do { try work(); try sql("COMMIT") }
            catch { try? sql("ROLLBACK"); throw error }
        }
    }

    private var error: any Error { failure("SQLite：\(String(cString: sqlite3_errmsg(connection)))") }

    package func sql(_ query: String, _ args: [String?] = [], row: (([String?]) throws -> Void)? = nil) throws {
        mutex.lock()
        defer { mutex.unlock() }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(connection, query, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw error }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_bind_parameter_count(stmt) == Int32(args.count) else { throw failure("数据库参数数量异常") }
        for (index, value) in args.enumerated() {
            let i = Int32(index + 1)
            let rc = value.map { sqlite3_bind_text(stmt, i, $0, Int32($0.utf8.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
                ?? sqlite3_bind_null(stmt, i)
            guard rc == SQLITE_OK else { throw error }
        }
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_DONE: return
            case SQLITE_ROW:
                try row?((0..<sqlite3_column_count(stmt)).map { column -> String? in
                    guard let ptr = sqlite3_column_text(stmt, column) else { return nil }
                    return String(decoding: UnsafeBufferPointer(start: ptr, count: Int(sqlite3_column_bytes(stmt, column))), as: UTF8.self)
                })
            default: throw error
            }
        }
    }

    package func first(_ query: String, _ args: [String?] = []) throws -> String? {
        var answer: String?
        try sql(query, args) { answer = $0[0] }
        return answer
    }
}

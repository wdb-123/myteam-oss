import Foundation
import SQLite3

/// Codex exec resume reports the session total. Only use the boundary immediately
/// before this turn in the same rollout, including intervening non-Myteam turns.
package struct CodexTurnUsage {
    package var usage: TokenUsage?
    var model: String?

    package static func read(thread: UUID, started: Date, total: TokenUsage) -> Self? {
        let env = ProcessInfo.processInfo.environment
        let root = env["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        let id = thread.uuidString.lowercased()
        var db: OpaquePointer?, statement: OpaquePointer?
        defer { sqlite3_finalize(statement); sqlite3_close(db) }
        guard sqlite3_open_v2(root.appendingPathComponent("state_5.sqlite").path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              sqlite3_prepare_v2(db, "SELECT rollout_path FROM threads WHERE id=?", -1, &statement, nil) == SQLITE_OK,
              sqlite3_bind_text(statement, 1, id, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK,
              sqlite3_step(statement) == SQLITE_ROW, let path = sqlite3_column_text(statement, 0) else { return nil }
        let file = URL(fileURLWithPath: String(cString: path)).resolvingSymlinksInPath()
        guard file.path.hasPrefix(root.resolvingSymlinksInPath().path + "/sessions/"),
              file.lastPathComponent.contains(id), file.pathExtension == "jsonl",
              let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        let end = Int(size)
        // Avoid scanning the session library or materialising the transcript.
        for limit in [256 * 1024, 8 * 1024 * 1024] {
            let start = max(0, end - limit)
            guard (try? handle.seek(toOffset: UInt64(start))) != nil,
                  let data = try? handle.read(upToCount: end - start) else { return nil }
            if let row = parse(data, started: started, total: total), row.usage != nil || start == 0 || limit == 8 * 1024 * 1024 { return row }
            if start == 0 { break }
        }
        return nil
    }

    package static func parse(_ data: Data, started: Date, total: TokenUsage) -> Self? {
        var model: String?, previous: TokenUsage?, boundary: TokenUsage?, last: TokenUsage?
        var active: String?
        for raw in data.split(separator: 10) {
            guard raw.count < 512_000,
                  raw.range(of: Data(#""token_count""#.utf8)) != nil ||
                  raw.range(of: Data(#""task_started""#.utf8)) != nil ||
                  raw.range(of: Data(#""turn_context""#.utf8)) != nil,
                  let event = try? JSONSerialization.jsonObject(with: Data(raw)) as? [String:Any],
                  let payload = event["payload"] as? [String:Any] else { continue }
            if event["type"] as? String == "turn_context" {
                if let active, payload["turn_id"] as? String == active { model = payload["model"] as? String }
                continue
            }
            guard event["type"] as? String == "event_msg" else { continue }
            switch payload["type"] as? String {
            case "task_started":
                guard let stamp = payload["started_at"] as? Double, stamp >= floor(started.timeIntervalSince1970),
                      let id = payload["turn_id"] as? String else { continue }
                active = id
                boundary = previous
                last = nil
                model = nil
            case "token_count":
                guard let info = payload["info"] as? [String:Any],
                      let current = TokenUsage.read(info["total_token_usage"] as? [String:Any], engine: .codex) else { continue }
                previous = current
                if active != nil { last = current }
            default: continue
            }
        }
        guard last == total else { return nil }
        guard let boundary, let before = boundary.cached, let after = total.cached else {
            return model.map { Self(usage: nil, model: $0) }
        }
        guard let delta = TokenUsage(input: total.input - boundary.input, cached: after - before,
                                     output: total.output - boundary.output) else { return nil }
        return Self(usage: delta, model: model)
    }
}

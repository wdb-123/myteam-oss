import Foundation
import MyteamSQLite

/// Schema 4 keeps every shared memory in `project_memories`: company knowledge and extracts from
/// conversations used to live in the business JSON, with their own visibility and delivery rules.
extension SQLiteConnection {
    /// Company knowledge and conversation extracts have no writer or run, so both are optional.
    static let memoryColumns = """
        (seq INTEGER PRIMARY KEY, project TEXT NOT NULL, kind TEXT NOT NULL, body TEXT NOT NULL,
          employee_id TEXT REFERENCES employees(id), employee TEXT NOT NULL, tool TEXT NOT NULL, thread TEXT,
          run_id TEXT REFERENCES agent_runs(id), created REAL NOT NULL, hidden INTEGER NOT NULL CHECK(hidden IN (0,1)),
          pending INTEGER NOT NULL DEFAULT 0 CHECK(pending IN (0,1)), detail TEXT)
        """

    func unifyMemories() throws {
        if try first("SELECT count(*) FROM pragma_table_info('project_memories') WHERE name='pending'") == "0" {
            // Rebuild only the memory table. Its rows keep their positions, which read markers depend on.
            try sql("PRAGMA foreign_keys=OFF")
            defer { try? sql("PRAGMA foreign_keys=ON") }
            try transaction {
                try sql("CREATE TABLE project_memories_v4" + Self.memoryColumns)
                try sql("""
                    INSERT INTO project_memories_v4(seq,project,kind,body,employee_id,employee,tool,thread,run_id,created,hidden)
                    SELECT seq,project,kind,body,employee_id,employee,tool,thread,run_id,created,hidden FROM project_memories
                    """)
                try sql("DROP TABLE project_memories")
                try sql("ALTER TABLE project_memories_v4 RENAME TO project_memories")
                try sql("CREATE INDEX IF NOT EXISTS memories_by_project ON project_memories(project,seq)")
                guard try first("PRAGMA foreign_key_check") == nil else { throw CocoaError(.fileReadCorruptFile) }
            }
        }
        try moveBusinessMemories()
    }

    private struct Legacy: Decodable {
        var knowledge: [Knowledge]?
        var resources: [TeamResource]?
    }

    /// One pass, in one transaction: rows are added and the old lists removed together.
    /// The same extract shared with several jobs becomes one memory that those jobs read.
    private func moveBusinessMemories() throws {
        guard let raw = try first("SELECT data FROM business_records WHERE id=1"),
              try first("SELECT json_type(?1,'$.knowledge') IS NOT NULL OR json_type(?1,'$.resources') IS NOT NULL", [raw]) == "1" else { return }
        let legacy = try JSONDecoder().decode(Legacy.self, from: Data(raw.utf8))
        var names: [String: String] = [:]
        try sql("SELECT id,name FROM employees") { r in if let id = r[0] { names[id] = r[1] ?? "" } }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        try transaction {
            var seq = Int(try first("SELECT max(coalesce((SELECT max(seq) FROM project_memories),0),coalesce((SELECT max(seq) FROM outside_memories),0))") ?? "") ?? 0
            func add(project: String, kind: ProjectMemory.Kind, text: String, owner: String?, name: String, engine: Engine,
                     created: Date, pending: Bool, detail: MemoryDetail, readers: [String], retired: Bool) throws {
                seq += 1
                try sql("INSERT INTO project_memories VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)", [
                    String(seq), project, kind.rawValue, text, owner, name, engine.rawValue, nil, nil,
                    String(created.timeIntervalSince1970), "0", pending ? "1" : "0",
                    detail.isEmpty ? nil : String(decoding: try encoder.encode(detail), as: UTF8.self)])
                if !readers.isEmpty || retired {
                    try sql("INSERT OR REPLACE INTO memory_marks VALUES(?,?,?)",
                            [String(seq), String(decoding: try encoder.encode(readers), as: UTF8.self), retired ? "1" : "0"])
                }
            }
            for item in legacy.knowledge ?? [] {
                let text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                try add(project: ProjectMemory.company, kind: item.topic == .decisions ? .decision : .convention, text: text,
                        owner: nil, name: item.author ?? "你", engine: .codex, created: item.updated, pending: !item.approved,
                        detail: MemoryDetail(topic: item.topic.rawValue), readers: [ProjectMemory.everyone], retired: false)
            }
            // The same extract was stored once per job and once per lead it was shared with. It becomes one row per lead
            // (or one row when no lead has it), and the first row also carries the jobs.
            struct Key: Hashable { let project, text: String }
            var order: [Key] = [], groups: [Key: [TeamResource]] = [:]
            for item in legacy.resources ?? [] {
                let key = Key(project: item.project, text: item.text)
                if groups[key] == nil { order.append(key) }
                groups[key, default: []].append(item)
            }
            for key in order {
                let items = groups[key]!, first = items[0]
                // A lead's grant follows the lead. When the lead has left, it becomes a grant to the lead's old job.
                var duties = Set(items.filter { $0.leadID == nil || names[$0.leadID!] == nil }.map(\.duty))
                let leads = items.compactMap(\.leadID).filter { names[$0] != nil }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
                let parts = first.source.components(separatedBy: " · ")
                for lead in leads.isEmpty ? [nil] : leads.map(Optional.some) {
                    let mine = items.filter { lead == nil || $0.leadID == lead || $0.leadID == nil || names[$0.leadID!] == nil }
                    try add(project: key.project, kind: .reference, text: key.text, owner: lead, name: lead.flatMap { names[$0] } ?? "会话整理",
                            engine: parts.count > 1 ? Engine(rawValue: parts[1]) ?? .codex : .codex,
                            created: mine.compactMap(\.date).max() ?? Date(), pending: false,
                            detail: MemoryDetail(source: first.source, session: items.lazy.compactMap(\.sessionID).first,
                                                 direct: items.contains(where: \.direct) ? true : nil),
                            readers: duties.sorted(), retired: mine.allSatisfy { $0.archived == true })
                    duties = []
                }
            }
            try sql("UPDATE business_records SET data=json_remove(data,'$.knowledge','$.resources') WHERE id=1")
        }
    }
}

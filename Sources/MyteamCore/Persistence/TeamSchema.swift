import Foundation
import MyteamSQLite

extension SQLiteConnection {
    /// Raise this whenever a table, a column or a stored JSON shape changes. Older builds only accept the
    /// versions they know, so they refuse a newer file instead of decoding it, dropping the fields they
    /// do not know and writing the rest back.
    static let teamSchemaVersion = 6

    func prepareTeamSchema() throws {
        let version = try first("PRAGMA user_version")
        guard let number = Int(version ?? "0"), (0...Self.teamSchemaVersion).contains(number) else {
            throw ClientError("数据库版本不兼容，请使用更新的 Myteam。")
        }
        let employeeColumns = """
          (id TEXT PRIMARY KEY NOT NULL, name TEXT NOT NULL, name_key TEXT NOT NULL UNIQUE,
          job TEXT NOT NULL, keywords TEXT NOT NULL, avatar INTEGER NOT NULL CHECK(avatar BETWEEN 0 AND 11),
          position INTEGER NOT NULL UNIQUE, cached INTEGER NOT NULL CHECK(cached IN (0,1)),
          engine TEXT NOT NULL CHECK(engine IN ('Codex','Cursor','Claude Code')), directory TEXT,
          thread TEXT, source TEXT, queue TEXT NOT NULL)
        """
        if version == "0" {
            try transaction {
                try sql("""
                CREATE TABLE settings(
                  id INTEGER PRIMARY KEY CHECK(id=1), revision INTEGER NOT NULL,
                  live INTEGER NOT NULL, draft TEXT NOT NULL, demo_draft TEXT NOT NULL,
                  selected_history TEXT, demo TEXT NOT NULL)
                """)
                try sql("CREATE TABLE employees " + employeeColumns)
                try sql("""
                CREATE TABLE employee_history(
                  employee_id TEXT NOT NULL REFERENCES employees(id), seq INTEGER NOT NULL,
                  message TEXT NOT NULL, PRIMARY KEY(employee_id,seq))
                """)
                try sql("CREATE TABLE group_events(seq INTEGER PRIMARY KEY, id TEXT NOT NULL UNIQUE, body TEXT NOT NULL)")
                try sql("""
                CREATE TABLE artifacts(seq INTEGER PRIMARY KEY, id TEXT NOT NULL UNIQUE,
                  employee_id TEXT NOT NULL REFERENCES employees(id), filename TEXT NOT NULL, title TEXT NOT NULL, body TEXT NOT NULL)
                """)
                try sql("CREATE INDEX artifacts_by_employee ON artifacts(employee_id,seq)")
                try sql("PRAGMA user_version=2")
            }
        }
        if version == "1" {
            // Replace only the constrained parent table; child keys still reference employees.
            try sql("PRAGMA foreign_keys=OFF")
            defer { try? sql("PRAGMA foreign_keys=ON") }
            try transaction {
                try sql("CREATE TABLE employees_v2 " + employeeColumns)
                try sql("INSERT INTO employees_v2 SELECT id,name,name_key,job,keywords,avatar,position,cached,engine,directory,thread,source,queue FROM employees")
                try sql("DROP TABLE employees")
                try sql("ALTER TABLE employees_v2 RENAME TO employees")
                guard try first("PRAGMA foreign_key_check") == nil else { throw CocoaError(.fileReadCorruptFile) }
                try sql("PRAGMA user_version=2")
            }
        }
        if try first("SELECT name FROM sqlite_master WHERE type='table' AND name='secretary_profile'") == nil {
            try transaction {
                try sql("CREATE TABLE secretary_profile(id INTEGER PRIMARY KEY CHECK(id=1), name TEXT NOT NULL, avatar INTEGER NOT NULL)")
                // A new team starts with the neutral one.
                if version != "0" { try sql("INSERT INTO secretary_profile VALUES(1,?,?)", [Role.firstSecretary.title, String(Role.firstSecretary.index)]) }
            }
        }
        // Keep v1's 0...11 constraint and a robot fallback for older clients.
        try sql("""
            CREATE TABLE IF NOT EXISTS employee_avatars(
              employee_id TEXT PRIMARY KEY NOT NULL REFERENCES employees(id),
              avatar_id INTEGER NOT NULL CHECK(avatar_id >= 12))
            """)
        try sql("""
            CREATE TABLE IF NOT EXISTS employee_write_access(
              employee_id TEXT PRIMARY KEY NOT NULL REFERENCES employees(id),
              project TEXT NOT NULL, tool TEXT NOT NULL)
            """)
        try sql("CREATE TABLE IF NOT EXISTS chat_files(id TEXT PRIMARY KEY NOT NULL, payload TEXT NOT NULL, sent INTEGER NOT NULL)")
        try sql("CREATE TABLE IF NOT EXISTS chat_draft(id INTEGER PRIMARY KEY CHECK(id=1), refs TEXT NOT NULL)")
        try sql("CREATE TABLE IF NOT EXISTS conversation_draft(id INTEGER PRIMARY KEY CHECK(id=1), refs TEXT NOT NULL)")
        try sql("CREATE TABLE IF NOT EXISTS chat_recipient(id INTEGER PRIMARY KEY CHECK(id=1), member TEXT NOT NULL)")
        try sql("CREATE TABLE IF NOT EXISTS employee_units(employee_id TEXT PRIMARY KEY NOT NULL REFERENCES employees(id), unit TEXT NOT NULL)")
        try sql("CREATE TABLE IF NOT EXISTS employee_handbooks(employee_id TEXT PRIMARY KEY NOT NULL REFERENCES employees(id), body TEXT NOT NULL)")
        // What each member learned from the user's corrections, as JSON. It goes with the member, not with a project.
        try sql("CREATE TABLE IF NOT EXISTS employee_lessons(employee_id TEXT PRIMARY KEY NOT NULL REFERENCES employees(id), body TEXT NOT NULL)")
        try sql("CREATE TABLE IF NOT EXISTS employee_leads(employee_id TEXT PRIMARY KEY NOT NULL REFERENCES employees(id), lead_id TEXT NOT NULL REFERENCES employees(id) DEFERRABLE INITIALLY DEFERRED)")
        try sql("CREATE INDEX IF NOT EXISTS leads_by_lead ON employee_leads(lead_id)")
        // One level, for every program that writes here.
        for (name, event) in [("insert", "INSERT"), ("update", "UPDATE")] {
            try sql("""
                CREATE TRIGGER IF NOT EXISTS one_level_\(name) BEFORE \(event) ON employee_leads
                WHEN NEW.lead_id = NEW.employee_id OR EXISTS(SELECT 1 FROM employee_leads WHERE employee_id = NEW.lead_id)
                  OR EXISTS(SELECT 1 FROM employee_leads WHERE lead_id = NEW.employee_id)
                BEGIN SELECT RAISE(ABORT, '部门只有一层'); END
                """)
        }
        // group_events keeps the exact record of the chat. These tables say how its messages belong together:
        // who sent one, what it answers, who got which task, and which task that one is a part of.
        try sql("""
            CREATE TABLE IF NOT EXISTS messages(
              id TEXT PRIMARY KEY NOT NULL REFERENCES group_events(id), seq INTEGER NOT NULL UNIQUE REFERENCES group_events(seq),
              kind TEXT NOT NULL CHECK(kind IN ('request','assignment','question','reply')),
              sender TEXT NOT NULL CHECK(sender IN ('user','secretary','member')), sender_id TEXT REFERENCES employees(id),
              reply_to TEXT REFERENCES messages(id), task_id TEXT REFERENCES message_tasks(id), body TEXT NOT NULL,
              CHECK((sender = 'member') = (sender_id IS NOT NULL)))
            """)
        try sql("""
            CREATE TABLE IF NOT EXISTS message_tasks(
              id TEXT PRIMARY KEY NOT NULL, message_id TEXT NOT NULL REFERENCES messages(id), position INTEGER NOT NULL,
              employee_id TEXT NOT NULL REFERENCES employees(id), parent_id TEXT REFERENCES message_tasks(id) CHECK(parent_id <> id),
              instruction TEXT NOT NULL, UNIQUE(message_id,position))
            """)
        for (name, place) in [("messages_by_sender", "messages(sender_id,seq)"), ("messages_by_reply", "messages(reply_to)"), ("messages_by_task", "messages(task_id)"),
                              ("tasks_by_employee", "message_tasks(employee_id)"), ("tasks_by_parent", "message_tasks(parent_id)")] {
            try sql("CREATE INDEX IF NOT EXISTS \(name) ON \(place)")
        }
        // To read by eye. agent_runs.id is the task's ID; a tool that handed over halfway has a row of its own there.
        try sql("""
            CREATE VIEW IF NOT EXISTS team_overview AS
            SELECT l.name AS lead, e.name AS member, e.job, e.id AS member_id, l.id AS lead_id
            FROM employees e LEFT JOIN employee_leads x ON x.employee_id = e.id LEFT JOIN employees l ON l.id = x.lead_id
            """)
        try sql("""
            CREATE VIEW IF NOT EXISTS task_overview AS
            SELECT m.seq, t.id AS task_id, e.name AS member, p.name AS given_by, t.parent_id, t.instruction, r.outcome, r.tool
            FROM message_tasks t JOIN messages m ON m.id = t.message_id JOIN employees e ON e.id = t.employee_id
            LEFT JOIN employees p ON p.id = m.sender_id LEFT JOIN agent_runs r ON r.id = t.id
            """)
        try sql("CREATE TABLE IF NOT EXISTS operating_months(period TEXT PRIMARY KEY NOT NULL, data TEXT NOT NULL)")
        try sql("""
            CREATE TABLE IF NOT EXISTS employee_sessions(
              employee_id TEXT NOT NULL REFERENCES employees(id), tool TEXT NOT NULL, project TEXT NOT NULL,
              thread TEXT, source TEXT, synced_turn TEXT, read_memory INTEGER, PRIMARY KEY(employee_id,tool,project))
            """)
        try sql("""
            CREATE TABLE IF NOT EXISTS agent_runs(
              seq INTEGER PRIMARY KEY, id TEXT NOT NULL UNIQUE, employee_id TEXT NOT NULL REFERENCES employees(id),
              employee TEXT NOT NULL, tool TEXT NOT NULL, project TEXT NOT NULL, thread TEXT, started REAL, finished REAL NOT NULL,
              outcome TEXT NOT NULL, instruction TEXT NOT NULL, files TEXT, reason TEXT)
            """)
        // Version 5: why a stopped run ended. Older rows keep NULL.
        if try first("SELECT 1 FROM pragma_table_info('agent_runs') WHERE name='reason'") == nil {
            try sql("ALTER TABLE agent_runs ADD COLUMN reason TEXT")
        }
        try sql("CREATE TABLE IF NOT EXISTS project_memories" + Self.memoryColumns)
        try sql("""
            CREATE TABLE IF NOT EXISTS employee_backups(
              employee_id TEXT NOT NULL REFERENCES employees(id), position INTEGER NOT NULL, tool TEXT NOT NULL,
              project TEXT, writes INTEGER NOT NULL CHECK(writes IN (0,1)), PRIMARY KEY(employee_id,position))
            """)
        try sql("""
            CREATE TABLE IF NOT EXISTS member_decisions(
              seq INTEGER PRIMARY KEY, id TEXT NOT NULL UNIQUE, employee_id TEXT NOT NULL REFERENCES employees(id),
              employee TEXT NOT NULL, project TEXT NOT NULL, question TEXT NOT NULL, options TEXT NOT NULL,
              created REAL NOT NULL, status TEXT NOT NULL, answer TEXT)
            """)
        // Written by the memory interface while Myteam may be open. It only adds rows without a position;
        // Myteam gives them one, so the two never compete for the same record.
        try sql("""
            CREATE TABLE IF NOT EXISTS outside_memories(
              id INTEGER PRIMARY KEY AUTOINCREMENT, project TEXT NOT NULL, kind TEXT NOT NULL, body TEXT NOT NULL, tool TEXT NOT NULL,
              created REAL NOT NULL, seq INTEGER UNIQUE, hidden INTEGER NOT NULL DEFAULT 0 CHECK(hidden IN (0,1)))
            """)
        try sql("""
            CREATE TABLE IF NOT EXISTS owed_memories(
              employee_id TEXT NOT NULL REFERENCES employees(id), tool TEXT NOT NULL, project TEXT NOT NULL, seqs TEXT NOT NULL,
              PRIMARY KEY(employee_id,tool,project))
            """)
        try sql("CREATE TABLE IF NOT EXISTS memory_marks(seq INTEGER PRIMARY KEY, readers TEXT NOT NULL, retired INTEGER NOT NULL CHECK(retired IN (0,1)))")
        // Conversations with directly opened tools that came along from another computer.
        try sql("CREATE TABLE IF NOT EXISTS moved_conversations(seq INTEGER PRIMARY KEY, project TEXT NOT NULL, data TEXT NOT NULL)")
        try sql("CREATE TABLE IF NOT EXISTS customers(id TEXT PRIMARY KEY NOT NULL, position INTEGER NOT NULL, data TEXT NOT NULL)")
        // The research library, one paper per row. An empty table with this marker row means it was filled once already.
        try sql("CREATE TABLE IF NOT EXISTS papers(id TEXT PRIMARY KEY NOT NULL, position INTEGER NOT NULL, data TEXT NOT NULL)")
        try sql("CREATE TABLE IF NOT EXISTS business_records(id INTEGER PRIMARY KEY CHECK(id=1), data TEXT NOT NULL)")
        // Methods the team added. The text never changes; a change is a new version.
        try sql("""
            CREATE TABLE IF NOT EXISTS capability_versions(
              id TEXT NOT NULL, version INTEGER NOT NULL CHECK(version > 0), body TEXT NOT NULL,
              author_id TEXT REFERENCES employees(id), created REAL NOT NULL, PRIMARY KEY(id,version))
            """)
        try sql("""
            CREATE TABLE IF NOT EXISTS active_capabilities(
              id TEXT PRIMARY KEY NOT NULL, version INTEGER NOT NULL, FOREIGN KEY(id,version) REFERENCES capability_versions(id,version))
            """)
        // The user's conversations in the tools themselves. Nothing here is ever removed, even when the tool forgets it.
        try sql("""
            CREATE TABLE IF NOT EXISTS tool_sessions(
              id TEXT PRIMARY KEY NOT NULL, data TEXT NOT NULL, chosen INTEGER NOT NULL DEFAULT 0 CHECK(chosen IN (0,1)),
              owner TEXT REFERENCES employees(id), project TEXT, guess TEXT)
            """)
        try sql("""
            CREATE TABLE IF NOT EXISTS tool_turns(
              session TEXT NOT NULL REFERENCES tool_sessions(id), seq INTEGER NOT NULL, key TEXT NOT NULL,
              user TEXT NOT NULL, reply TEXT NOT NULL, date REAL, PRIMARY KEY(session,key), UNIQUE(session,seq))
            """)
        // Passwords are sealed with a key from the Mac's keychain. Without it, a copy of this file shows only where they belong.
        try sql("CREATE TABLE IF NOT EXISTS vault_items(id TEXT PRIMARY KEY NOT NULL, data TEXT NOT NULL, sealed TEXT NOT NULL)")
        try sql("CREATE TABLE IF NOT EXISTS vault_meta(key TEXT PRIMARY KEY NOT NULL, value TEXT NOT NULL)")
        try sql("CREATE TABLE IF NOT EXISTS brief_choices(item TEXT PRIMARY KEY NOT NULL, choice TEXT NOT NULL)")
        try sql("CREATE INDEX IF NOT EXISTS memories_by_project ON project_memories(project,seq)")
        // Independent of the bounded skill and memory samples. A failed or private
        // call need not have an agent_runs row. Keep the counters even after a rename.
        try sql("""
            CREATE TABLE IF NOT EXISTS token_receipts(
              id TEXT PRIMARY KEY NOT NULL, message_id TEXT NOT NULL, employee_id TEXT NOT NULL,
              employee TEXT NOT NULL, duty TEXT NOT NULL, tool TEXT NOT NULL, model TEXT, activity TEXT NOT NULL,
              created REAL NOT NULL, input_tokens INTEGER, cached_tokens INTEGER, output_tokens INTEGER,
              failed INTEGER NOT NULL CHECK(failed IN (0,1)),
              CHECK((input_tokens IS NULL AND output_tokens IS NULL AND cached_tokens IS NULL)
                 OR (input_tokens IS NOT NULL AND output_tokens IS NOT NULL AND input_tokens>=0 AND output_tokens>=0
                     AND (cached_tokens IS NULL OR cached_tokens BETWEEN 0 AND input_tokens))))
            """)
        try sql("CREATE INDEX IF NOT EXISTS tokens_by_member ON token_receipts(employee_id,created)")
        try sql("CREATE INDEX IF NOT EXISTS tokens_by_message ON token_receipts(message_id)")
        try sql("""
            CREATE VIEW IF NOT EXISTS employee_token_totals AS
            SELECT employee_id, tool, model, COUNT(*) AS calls, COUNT(*)-COUNT(input_tokens) AS unknown_calls,
                   SUM(failed) AS failed_calls, SUM(input_tokens) AS input_tokens,
                   CASE WHEN COUNT(cached_tokens)=COUNT(input_tokens) THEN SUM(cached_tokens) END AS cached_tokens,
                   SUM(output_tokens) AS output_tokens, SUM(input_tokens+output_tokens) AS total_tokens
              FROM token_receipts GROUP BY employee_id,tool,model
            """)
        // v5 retained receipts only for a subset of calls. Codex values were
        // cumulative and Cursor often omitted counters. Never infer them from text.
        if number < 6 {
            try sql("""
                INSERT OR IGNORE INTO token_receipts
                  (id,message_id,employee_id,employee,duty,tool,activity,created,input_tokens,cached_tokens,output_tokens,failed)
                SELECT r.id,r.id,r.employee_id,r.employee,COALESCE(json_extract(m.value,'$.duty'),''),r.tool,
                       '历史任务',r.finished,json_extract(m.value,'$.tokens.input'),json_extract(m.value,'$.tokens.cached'),
                       json_extract(m.value,'$.tokens.output'),r.outcome='stopped'
                  FROM agent_runs r
                  LEFT JOIN business_records b ON b.id=1
                  LEFT JOIN json_each(b.data,'$.memoryRuns') m ON r.tool='Claude Code' AND json_extract(m.value,'$.id')=r.id
                 WHERE r.started IS NOT NULL OR r.outcome='completed'
                 ORDER BY r.seq
                """)
        }
        try unifyMemories()
        guard try first("PRAGMA quick_check") == "ok", try first("PRAGMA foreign_key_check") == nil else {
            throw ClientError("数据库一致性检查未通过，已停止写入。")
        }
        if number < Self.teamSchemaVersion { try sql("PRAGMA user_version=\(Self.teamSchemaVersion)") }
    }
}

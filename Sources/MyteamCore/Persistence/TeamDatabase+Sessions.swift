import Foundation
import MyteamSQLite

extension TeamDatabase {
    public func catalog() throws -> [CatalogEntry] {
        var kept: [String: Int] = [:], entries: [CatalogEntry] = []
        try sql("SELECT session,count(*) FROM tool_turns GROUP BY session") { r in kept[r[0] ?? ""] = Int(r[1] ?? "") }
        try sql("SELECT data,chosen,owner,project,guess FROM tool_sessions") { r in
            let session: ToolSession = try self.decode(r[0])
            entries.append(CatalogEntry(session: session, chosen: r[1] == "1", owner: r[2], project: r[3], guess: r[4], kept: kept[session.id] ?? 0))
        }
        return entries.sorted { $0.session.changed > $1.session.changed }
    }

    /// Hides passwords in text that was kept before they were recognised.
    public func tidy(_ session: String) throws {
        let turns = try savedTurns(of: session).map { ($0, SessionCatalog.redacted($0)) }.filter { $0 != $1 }
        guard !turns.isEmpty else { return }
        try transaction {
            for (_, clean) in turns { try sql("UPDATE tool_turns SET user=?,reply=? WHERE session=? AND key=?", [clean.user, clean.reply, session, clean.key]) }
        }
    }

    /// Preserve missing history and stable keys across rescans. Progress may
    /// append to an unfinished turn, but cannot displace a completed answer. A final may be shorter.
    public func keep(_ session: ToolSession, _ turns: [SavedTurn]) throws {
        try transaction {
            let old: ToolSession? = try first("SELECT data FROM tool_sessions WHERE id=?", [session.id]).map { try decode($0) }
            let again = old?.upToDate == false ? "1" : "0"
            try sql("INSERT INTO tool_sessions(id,data) VALUES(?,?) ON CONFLICT(id) DO UPDATE SET data=excluded.data", [session.id, try json(session)])
            var next = try first("SELECT COALESCE(MAX(seq),-1)+1 FROM tool_turns WHERE session=?", [session.id]).flatMap { Int($0) } ?? 0
            for turn in turns {
                try sql("""
                    INSERT INTO tool_turns VALUES(?2,?3,?4,?5,?6,?7) ON CONFLICT(session,key) DO UPDATE SET
                      user=CASE WHEN ?1='1' OR length(excluded.user)>=length(user) THEN excluded.user ELSE user END,
                      reply=CASE WHEN excluded.reply='' THEN reply
                                 WHEN ?8='progress' AND reply<>'' THEN
                                   CASE WHEN substr(excluded.reply,1,length(reply)+2)=reply||char(10,10)
                                        AND ?9<>excluded.key THEN excluded.reply ELSE reply END
                                 WHEN ?8='final' OR ?1='1' OR length(excluded.reply)>=length(reply) THEN excluded.reply
                                 ELSE reply END
                    """, [again, session.id, String(next), turn.key, turn.user, turn.reply, turn.date.map { String($0.timeIntervalSince1970) },
                          turn.finalAnswer ? "final" : turn.interimOnly ? "progress" : "normal", old?.latestAnswerKey ?? ""])
                next += 1
            }
        }
    }

    /// Earlier versions kept the later files of a conversation as conversations of their own. Moves their text and the user's choices to where they belong.
    /// `parts` leads from such a file to its conversation.
    @discardableResult public func unite(_ parts: [String: String]) throws -> Int {
        var known = Set<String>(), united = 0
        try sql("SELECT id FROM tool_sessions") { r in known.insert(r[0] ?? "") }
        let wrong = parts.filter { known.contains($0.key) && known.contains($0.value) && $0.key != $0.value }
        guard !wrong.isEmpty else { return 0 }
        try transaction {
            for (part, whole) in wrong.sorted(by: { $0.key < $1.key }) {
                try sql("""
                    INSERT INTO tool_turns SELECT ?1,(SELECT COALESCE(MAX(seq),-1)+1 FROM tool_turns WHERE session=?1)+row_number() OVER (ORDER BY seq)-1,key,user,reply,date
                    FROM tool_turns p WHERE session=?2 AND NOT EXISTS(SELECT 1 FROM tool_turns w WHERE w.session=?1 AND w.key=p.key)
                    """, [whole, part])
                try sql("""
                    UPDATE tool_sessions SET chosen=MAX(chosen,(SELECT chosen FROM tool_sessions WHERE id=?2)),
                      owner=COALESCE(owner,(SELECT owner FROM tool_sessions WHERE id=?2)), project=COALESCE(project,(SELECT project FROM tool_sessions WHERE id=?2)) WHERE id=?1
                    """, [whole, part])
                try sql("UPDATE vault_items SET data=replace(data,?,?)", [try json(part), try json(whole)])
                try sql("DELETE FROM tool_turns WHERE session=?", [part])
                try sql("DELETE FROM tool_sessions WHERE id=?", [part])
                united += 1
            }
        }
        return united
    }

    public func guess(_ projects: [String: String]) throws {
        try transaction { for (id, name) in projects { try sql("UPDATE tool_sessions SET guess=? WHERE id=? AND guess IS NOT ?", [name, id, name]) } }
    }

    public func choose(_ ids: [String], _ chosen: Bool) throws {
        try transaction { for id in ids { try sql("UPDATE tool_sessions SET chosen=? WHERE id=?", [chosen ? "1" : "0", id]) } }
    }

    public func assign(_ id: String, owner: String?) throws { try transaction { try sql("UPDATE tool_sessions SET owner=? WHERE id=?", [owner, id]) } }
    public func assign(_ id: String, project: String?) throws { try transaction { try sql("UPDATE tool_sessions SET project=? WHERE id=?", [project, id]) } }

    /// Local cross-checks can use a bounded hint. The ordinary inbox reads user questions only.
    func projectQuestions(_ session: String, hints: Bool = false) throws -> [SavedTurn] {
        var rows: [SavedTurn] = []
        let reply = hints ? "substr(reply,1,240)" : "''"
        try sql("SELECT key,substr(user,1,600),date,\(reply) FROM tool_turns WHERE session=? ORDER BY seq", [session]) { r in
            rows.append(SavedTurn(key: r[0] ?? "", user: r[1] ?? "", reply: r[3] ?? "", date: r[2].flatMap(Double.init).map(Date.init(timeIntervalSince1970:))))
        }
        return rows
    }

    public func savedTurns(of session: String) throws -> [SavedTurn] {
        var turns: [SavedTurn] = []
        try sql("SELECT key,user,reply,date FROM tool_turns WHERE session=? ORDER BY date IS NULL,date,seq", [session]) { r in
            turns.append(SavedTurn(key: r[0] ?? "", user: r[1] ?? "", reply: r[2] ?? "", date: r[3].flatMap(Double.init).map(Date.init(timeIntervalSince1970:))))
        }
        return turns
    }

    public func movedTurns(in project: String) throws -> [ToolTurn] {
        var turns: [ToolTurn] = []
        try sql("SELECT data FROM moved_conversations WHERE project=? ORDER BY seq", [project]) { r in turns.append(try self.decode(r[0])) }
        return turns
    }

    func adopt(_ turns: [(project: String, turn: ToolTurn)]) throws {
        try transaction {
            // The package already includes what an earlier move brought along.
            try sql("DELETE FROM moved_conversations")
            for item in turns { try sql("INSERT INTO moved_conversations(project,data) VALUES(?,?)", [item.project, try json(item.turn)]) }
        }
    }
}

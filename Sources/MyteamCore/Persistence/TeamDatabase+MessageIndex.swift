import Foundation
import MyteamSQLite

extension TeamDatabase {
    /// Adds the chat's newest events to the message tables. Also fills them for chats written by earlier versions.
    func index(_ events: [GroupEvent], of team: Workspace) throws {
        let start = try first("SELECT COALESCE(MAX(seq),-1)+1 FROM messages").flatMap { Int($0) } ?? 0
        guard start < events.count else { return }
        let known = Set(team.employees.map(\.id))
        for i in start..<events.count {
            let event = events[i], id = event.id.uuidString
            let asked: String? = i > 0 ? { if case .user = events[i - 1].kind { events[i - 1].id.uuidString } else { nil } }() : nil
            func add(_ kind: String, _ sender: String, _ member: String?, to reply: String?, task: String? = nil, _ body: String) throws {
                try sql("INSERT INTO messages VALUES(?,?,?,?,?,?,?,?)", [id, String(i), kind, sender, member, reply, task, body])
            }
            switch event.kind {
            case .user(let text): try add("request", "user", nil, to: nil, text)
            case .clarify(let text): try add("question", "secretary", nil, to: asked, text)
            case .dispatch(let tasks):
                let lead = event.by.flatMap { known.contains($0) ? $0 : nil }
                let parent = try event.parent.flatMap { try first("SELECT id FROM message_tasks WHERE id=?", [$0.uuidString]) }
                let origin = try parent.flatMap { try first("SELECT message_id FROM message_tasks WHERE id=?", [$0]) }
                try add("assignment", lead != nil ? "member" : event.direct == true ? "user" : "secretary", lead, to: event.automatic == true ? origin : asked,
                        tasks.map { "\($0.role.title)：\($0.instruction)" }.joined(separator: "\n"))
                for (place, task) in tasks.enumerated() where known.contains(task.role.id) {
                    // Chats from before tasks had an ID get one made of the message and the place in it.
                    let key = event.runs.flatMap { $0.indices.contains(place) ? $0[place].uuidString : nil } ?? "\(id)/\(place)"
                    // Several messages to a busy member share one 补充 task; the first message keeps it.
                    try sql("INSERT OR IGNORE INTO message_tasks VALUES(?,?,?,?,?,?)", [key, id, String(place), task.role.id, parent, task.instruction])
                }
            case .report(let role, let text, _) where role == .secretary:
                let question = events[..<i].last { $0.secretaryReplyID == event.id }
                try add("reply", "secretary", nil, to: question?.id.uuidString, text)
            case .report(let role, let text, _):
                var task = try event.run.flatMap { try first("SELECT id FROM message_tasks WHERE id=?", [$0.uuidString]) }
                if task == nil, let run = event.run {
                    // Same member and exactly the same words. Anything less certain stays without a link.
                    task = try first("""
                        SELECT t.id FROM agent_runs r JOIN message_tasks t ON t.employee_id = r.employee_id AND t.instruction = r.instruction
                        JOIN messages m ON m.id = t.message_id WHERE r.id=? ORDER BY m.seq DESC LIMIT 1
                        """, [run.uuidString])
                }
                let origin = try task.flatMap { try first("SELECT message_id FROM message_tasks WHERE id=?", [$0]) }
                let member = known.contains(role.id) ? role.id : nil
                try add("reply", member == nil ? "secretary" : "member", member, to: origin, task: task, text)
            }
        }
    }
}

import Foundation
import MyteamCore

extension BranchChecks {
    /// Use a real three-level Codex layout with an exclusive boundary inside
    /// an exchange, a split parent, a repeated turn and an unrelated sibling.
    static func checkAncestry(_ dir: URL) throws {
        let logs = dir.appendingPathComponent(".codex/sessions")
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        let root = UUID().uuidString, parent = UUID().uuidString, leaf = UUID().uuidString
        let sibling = UUID().uuidString
        func log(_ id: String, _ ancestor: String?, _ cutoff: Int, _ messages: [(Int, String, String)], part: String = "") throws {
            var meta: [String: Any] = ["id": id, "source": "vscode"]
            if let ancestor {
                meta["forked_from_id"] = ancestor
                meta["forked_from_ordinal_exclusive"] = cutoff
            }
            var rows: [[String: Any]] = [["type": "session_meta", "ordinal": cutoff, "payload": meta]]
            for (ordinal, role, text) in messages {
                rows.append(["type": "response_item", "ordinal": ordinal, "payload": [
                    "type": "message", "role": role, "content": text
                ]])
            }
            let data = try rows.map { String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }
            try data.joined(separator: "\n").write(to: logs.appendingPathComponent("rollout-\(id)\(part).jsonl"), atomically: true, encoding: .utf8)
        }
        try log(root, nil, 0, [(1, "user", "root-goal"), (2, "assistant", "password: hidden123"),
                               (3, "user", "shared"), (4, "assistant", "answer"), (5, "user", "root-future")])
        try log(parent, root, 5, [(6, "user", "shared"), (7, "assistant", "answer")])
        try log(parent, root, 5, [(8, "user", "parent-question"), (9, "assistant", "parent-future")], part: "_001")
        try log(leaf, parent, 9, [])
        try log(sibling, parent, 10, [])
        let reader = ToolHistory(home: dir)
        let local = (0...150).map { SavedTurn(key: "\($0)", user: "leaf-\($0)", reply: "response-\($0)", date: nil) }
        let transcript = try reader.codexBranch(id: leaf, local: local)
        precondition(!transcript.incomplete && transcript.depth == 3 && transcript.inheritedCount == 3)
        let seed = transcript.history(through: 150)!
        precondition(seed.clipped && seed.all.count == 153 && seed.exchanges.first?.user == "root-goal")
        precondition(seed.exchanges.last?.user == "leaf-149" && seed.all[2].reply.isEmpty)
        precondition(seed.all.filter { $0.user == "shared" }.count == 1)
        let packed = String(decoding: try JSONEncoder().encode(seed.all), as: UTF8.self)
        precondition(!packed.contains("future") && !packed.contains("hidden123") && !packed.contains("leaf-150"))
        let other = try reader.codexBranch(id: sibling, local: [local[0]])
        precondition(other.rows[2].reply == "parent-future")
        let broken = UUID().uuidString
        try log(broken, UUID().uuidString, 1, [])
        let missing = try reader.codexBranch(id: broken, local: [local[0]])
        precondition(missing.incomplete && missing.inheritedCount == 0)
        try log(broken, broken, 1, [])
        let cycle = try reader.codexBranch(id: broken, local: [local[0]])
        precondition(cycle.incomplete && cycle.inheritedCount == 0)

        let file = dir.appendingPathComponent("branch-snapshot.sqlite3")
        let db = try TeamDatabase(url: file)
        var archive = try db.load()
        var form = EmployeeForm()
        form.name = "接续验证"
        form.job = "研发"
        form.directory = dir.path
        let role = try archive.projects.upsert(form)
        let choice = ModelChoice(engine: .claude)
        let branch = ConversationBranch(title: "snapshot", role: role, directory: dir.path, choice: choice)
        let run = archive.projects.submit("next", to: role, choice: choice, branch: branch, history: seed)[0]
        try db.save(archive)
        let restored = try db.load()
        let (task, _) = try restored.projects.branchExecution(for: run.assignment, allowArchive: true)
        let reference = task.references![0].id
        let page = try ReferencedConversationPage.read(database: file, session: reference, query: "leaf-20")
        precondition(page.turns.count == 1 && page.turns.first?.reply == "response-20")
        let first = try ReferencedConversationPage.read(database: file, session: reference, turn: 0)
        precondition(first.turns.first?.user == "root-goal" && first.turns.first?.reply.contains("hidden123") == false)
        let last = try ReferencedConversationPage.read(database: file, session: reference)
        precondition(last.turns.first?.user == "leaf-149" && last.nextBefore != nil)
        let interface = MemoryInterface(engine: .claude, database: file, references: [reference])
        let denied = interface.answer(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"myteam_conversation","arguments":{"session":"Codex:parent"}}}"#)
        precondition(denied?.contains("只允许读取") == true)
        _ = archive.projects.finish(run, summary: "new-answer", on: .claude, thread: UUID(), isolated: true)
        let nested = archive.projects.branchTurns(through: run.id)
        precondition(nested.count == 154 && nested.first?.user == "root-goal" && nested.last?.reply == "new-answer")
        print("PASS: Codex ancestry, exclusive cutoffs, sibling isolation, clipping and frozen history access")
    }
}

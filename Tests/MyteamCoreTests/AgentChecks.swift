import Foundation
import MyteamCore

func checkDailyReportResume() async throws {
    let folder = try makeDatabaseTestFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let tool = folder.appendingPathComponent("resume-only-codex")
    let id = UUID(uuidString: "A017C7C8-1BD8-4EAD-8E13-B72C8B4BEF23")!
    let script = #"""
    #!/bin/sh
    set -eu
    case " $* " in *" resume a017c7c8-1bd8-4ead-8e13-b72c8b4bef23 "*) ;; *) exit 11;; esac
    case " $* " in *" --ephemeral "*|*" fork "*|*"myteam_ssh.approval_mode"*) exit 12;; esac
    prompt=$(cat)
    case "$prompt" in *"请总结 "*" 做了什么事情"*"还有哪些待办事项"*) ;; *) exit 13;; esac
    case "$prompt" in *"【留给团队的记录】"*|*"今日问答（最近"*) exit 14;; esac
    while [ "$1" != "--output-last-message" ]; do shift; done
    printf '今日完成：已完成测试。\n待办：复核结果。\n```myteam-memory\n无\n```' > "$2"
    printf '%s\n' '{"type":"thread.started","thread_id":"a017c7c8-1bd8-4ead-8e13-b72c8b4bef23"}'
    printf '%s\n' '{"type":"item.completed","item":{"type":"agent_message","text":"已完成测试。待办复核。","phase":"final_answer"}}'
    """#
    try Data(script.utf8).write(to: tool)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
    let source = DailyAgentSource(label: "Codex · 测试", engine: .codex, role: .workstation,
                                  directory: folder.resolvingSymlinksInPath().path, thread: id, count: 1)
    let reply = try await AgentClient(engine: .codex, executable: tool).dailyReport(source, day: Date())
    precondition(reply.contains("已完成测试") && reply.contains("复核结果") && !reply.contains("myteam-memory"))
    print("PASS: daily report resumes original session without transcript or new thread")
}

/// A tool that goes quiet is stopped with a diagnosis instead of hanging the member.
@MainActor func checkSilentTools() async throws {
    do {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: home) }
        func fake(_ name: String, _ body: String) throws -> AgentClient {
            let tool = home.appendingPathComponent(name)
            // stdin is a regular file. Avoid spawning cat before the first event
            // so the one-second silence test measures the simulated tool itself.
            try "#!/bin/sh\n\(body)\n".write(to: tool, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
            return AgentClient(engine: .codex, executable: tool)
        }
        let plain = Assignment(role: .workstation, instruction: "x")
        var fields = try JSONSerialization.jsonObject(with: JSONEncoder().encode(plain)) as! [String: Any]
        fields["readOnly"] = true
        let reading = try JSONDecoder().decode(Assignment.self, from: JSONSerialization.data(withJSONObject: fields))
        for (name, body, alone, expected) in [("mute", "exec sleep 30", false, true), ("stuck", "echo '{\"type\":\"turn.started\"}'; exec sleep 30", true, true), ("building", "echo '{\"type\":\"turn.started\"}'; sleep 3; exit 3", false, false)] {
            let start = Date()
            do { _ = try await fake(name, body).run(alone ? reading : plain, directory: home.path, thread: nil, silence: .seconds(1)); fatalError(name) }
            catch {
                expect((error is Stalled) == expected && Date().timeIntervalSince(start) < 10, "silent tool \(name): \(error)")
                if name == "mute" { expect(error.localizedDescription.contains("文件访问弹窗"), "silent launch diagnosis") }
                if name == "stuck" { expect(error.localizedDescription.contains("已开始执行"), "stalled after first event") }
            }
        }
    }
}

/// Cursor keeps a chat in Ask mode once a read-only turn ran there. Read-only turns read a copy.
@MainActor func checkCursorChatModes() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("cursor-chats-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let chat = UUID()
    let folder = root.appendingPathComponent("project-hash").appendingPathComponent(chat.uuidString.lowercased())
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("memory".utf8).write(to: folder.appendingPathComponent("store.db"))
    let copy = CursorChats.copy(chat, root: root)
    expect(copy != nil && copy?.id != chat, "a read-only turn gets its own copy of the chat")
    if let copy {
        let copied = root.appendingPathComponent("project-hash").appendingPathComponent(copy.id.uuidString.lowercased()).appendingPathComponent("store.db")
        expect((try? String(contentsOf: copied, encoding: .utf8)) == "memory", "the copy keeps the conversation")
        copy.remove()
        expect(!FileManager.default.fileExists(atPath: copied.path) && FileManager.default.fileExists(atPath: folder.path), "only the copy is removed")
    }
    expect(CursorChats.copy(UUID(), root: root) == nil, "a missing chat is not resumed read-only")
    let suite = "myteam-smoke-cursor-chats"
    UserDefaults.standard.removePersistentDomain(forName: suite)
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    CursorChats.$suite.withValue(suite) {
        expect(!CursorChats.isAgent(chat), "an unknown chat may be stuck in Ask mode, so writing starts a new one")
        CursorChats.markAgent(chat)
        expect(CursorChats.isAgent(chat), "a chat last run in Agent mode is resumed")
    }
}

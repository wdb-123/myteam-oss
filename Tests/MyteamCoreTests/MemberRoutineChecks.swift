import Foundation
import MyteamCore
import MyteamRoutines

/// A member with write access manages its own scheduled tasks; changes land after the reply.
@MainActor func memberRoutineChecks() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("myteam-member-routines-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    var mine = Routine(), theirs = Routine()
    (mine.title, mine.task, mine.member, mine.folder) = ("财报简报", "查财报", Role.xdec.id, "/tmp/a")
    (theirs.title, theirs.task, theirs.member, theirs.folder) = ("夹爪巡检", "看日志", Role.gripper.id, "/tmp/b")
    mine.run = UUID()
    let owned = MemberRoutines(member: Role.xdec.id, routines: [mine, theirs])
    expect(owned.items.map(\.id) == [mine.id], "only the member's own tasks are handed over")

    let snapshot = root.appendingPathComponent("routines.json"), changes = root.appendingPathComponent("routine-changes")
    try JSONEncoder().encode(owned).write(to: snapshot)
    try Data().write(to: changes)
    let server = MemoryInterface(engine: .codex, database: root.appendingPathComponent("missing.sqlite3"), quiet: true,
                                 routines: snapshot, routineChanges: changes)
    func call(_ arguments: [String: Any]) throws -> (error: Bool, text: String) {
        let request = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": "tools/call",
                                                                  "params": ["name": "myteam_routines", "arguments": arguments] as [String: Any]])
        let raw = server.answer(String(decoding: request, as: UTF8.self))!
        let result = (try JSONSerialization.jsonObject(with: Data(raw.utf8)) as! [String: Any])["result"] as! [String: Any]
        return (result["isError"] as! Bool, (result["content"] as! [[String: Any]])[0]["text"] as! String)
    }
    let listed = server.answer(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#)!
    expect(listed.contains("myteam_routines"), "the tool is offered")
    let none = MemoryInterface(engine: .codex, database: root.appendingPathComponent("missing.sqlite3"), quiet: true)
    expect(none.answer(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#)?.contains("myteam_routines") == false, "not without the files")

    let list = try call(["action": "list"])
    expect(!list.error && list.text.contains("财报简报") && !list.text.contains("夹爪巡检"), "list: \(list.text)")
    let r1 = try call(["action": "delete", "id": theirs.id.uuidString])
    expect(r1.error, "someone else's task is refused")
    let r2 = try call(["action": "add", "title": "周报"])
    expect(r2.error, "add needs task and time")
    let r3 = try call(["action": "add", "title": "周报", "task": "汇总", "time": "25:00"])
    expect(r3.error, "bad time")
    let r4 = try call(["action": "update", "id": mine.id.uuidString])
    expect(r4.error, "update needs a field")
    let r5 = try call(["action": "stop", "id": mine.id.uuidString])
    expect(!r5.error, "stop")
    let r6 = try call(["action": "update", "id": mine.id.uuidString, "time": "09:15", "days": [2, 3, 4, 5, 6]])
    expect(!r6.error, "update")
    let r7 = try call(["action": "add", "title": "周报", "task": "每周汇总进度", "time": "17:00", "days": [6]])
    expect(!r7.error, "add")
    let held = MemberRoutines.read(changes)
    expect(held.map(\.action) == [.stop, .update, .add], "changes wait in the file: \(held)")

    // Applied after the reply, checked again against the member's own tasks.
    var book = Business()
    book.routines = [mine, theirs]
    let forged = MemberRoutines.Change(action: .delete, id: theirs.id)
    let outcome = book.applyMemberRoutines(held + [forged], member: Role.xdec.id)
    let updated = book.routines?.first { $0.id == mine.id }
    expect(outcome.halted == [mine.run!], "the run in progress is stopped by the caller")
    expect(updated?.run == nil && updated?.at == 9 * 60 + 15 && updated?.rhythm == "工作日", "updated: \(String(describing: updated))")
    let added = book.routines?.first { $0.title == "周报" }
    expect(added?.member == Role.xdec.id && added?.days == [6] && added?.time == "17:00", "added")
    expect(book.routines?.contains { $0.id == theirs.id } == true, "another member's task survives a forged change")
    expect(outcome.notes.count == 4 && outcome.notes[3].hasPrefix("没能处理"), "\(outcome.notes)")
    _ = book.applyMemberRoutines([MemberRoutines.Change(action: .pause, id: mine.id)], member: Role.xdec.id)
    expect(book.routines?.first { $0.id == mine.id }?.paused == true, "paused")
    _ = book.applyMemberRoutines([MemberRoutines.Change(action: .delete, id: mine.id)], member: Role.xdec.id)
    expect(book.routines?.contains { $0.id == mine.id } == false, "deleted")
}

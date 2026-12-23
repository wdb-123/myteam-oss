import Foundation
import MyteamCore

/// A member's own lessons: suggested from the user's words, kept only after the user confirms them,
/// sent with every task whatever the tool, and kept across restarts.
@MainActor func lessonChecks(root: URL) throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("lessons-\(UUID()).sqlite3")
    let db = try TeamDatabase(url: url)
    var office = try db.load()
    var form = EmployeeForm()
    (form.name, form.job, form.directory) = ("销售-阿杰", "负责成交", root.path)
    let sales = try office.projects.upsert(form)
    form = EmployeeForm()
    (form.name, form.job, form.directory) = ("研发-小明", "写代码", root.path)
    let engineer = try office.projects.upsert(form)

    func settle(_ role: Role, _ said: String, _ reply: String) {
        let run = office.projects.submit(said, to: role)[0]
        office.projects.finish(run, summary: reply, thread: office.projects.roles[role]?.thread ?? UUID())
    }

    // The format parses, and a line without the user's words is not a lesson.
    let block = """
    报价单已改好。
    ```myteam-memory
    经验：报价单写含税价，不写未税价（依据：以后报价都写含税价）
    经验@本项目：周报先写结论再写过程（依据：先给结论）
    经验：多用表格（依据：用户说过喜欢表格）
    经验：没有依据的猜测
    进度：报价单已更新
    ```
    """
    settle(sales, "这份报价写成未税价了，以后报价都写含税价。另外先给结论。", block)
    expect(EmployeeLesson.unwrap("用户原话「以后第一行写「结论：」再写理由」") == "以后第一行写「结论：」再写理由", "the user's words are taken out of the member's wrapping")
    expect(EmployeeLesson.unwrap("以后第一行写「结论：」再写理由。") == "以后第一行写「结论：」再写理由。", "quotes inside the user's sentence stay")
    let held = office.projects.lessons(of: sales)
    expect(held.count == 2 && held.allSatisfy(\.pending), "two suggestions wait for the user: \(held.map(\.text))")
    expect(held.map(\.text) == ["报价单写含税价，不写未税价", "周报先写结论再写过程"], "only lessons that quote the user are kept")
    expect(held[0].project == nil && held[1].project == root.path, "a project lesson keeps its folder")
    expect(office.projects.memories.contains { $0.text == "报价单已更新" } && !office.projects.memories.contains { $0.text.contains("含税价") },
           "lessons never enter the shared memory")
    expect(office.projects.pendingLessons.count == 2, "both are waiting")
    let events = AttentionEvent.pending(decisions: [], business: Business(), proposals: [], lessons: office.projects.pendingLessons)
    expect(events.count == 2 && events.allSatisfy { if case .lesson = $0 { true } else { false } }, "they show in the notification panel")

    // Not sent before the user confirms.
    expect(office.projects.lessonBrief(for: sales, directory: root.path, task: "写报价") == nil, "a suggestion is not sent")
    settle(sales, "再写一份", "好\n```myteam-memory\n经验：报价单写含税价，不写未税价（依据：再写一份）\n```")
    expect(office.projects.lessons(of: sales).count == 2, "the same lesson twice is kept once")

    office.projects.confirm(held[0], of: sales)
    office.projects.drop(held[1], of: sales)
    let brief = office.projects.lessonBrief(for: sales, directory: root.path, task: "写报价")
    expect(brief?.contains("报价单写含税价") == true && brief?.contains("周报") == false, "a confirmed lesson is sent, a declined one is gone")
    expect(office.projects.lessonBrief(for: engineer, directory: root.path, task: "写报价") == nil, "a lesson stays with its member")

    // Same lesson whatever tool the member uses.
    office.projects.configure(sales, engine: .claude)
    expect(office.projects.lessonBrief(for: sales, directory: root.path, task: "写报价") == brief, "a lesson survives a tool switch")

    // Edits, project scope and the limit.
    let kept = office.projects.lessons(of: sales)[0]
    try office.projects.revise(kept, of: sales, text: "报价一律写含税价", onlyProject: true)
    expect(office.projects.lessons(of: sales)[0].text == "报价一律写含税价" && office.projects.lessons(of: sales)[0].project == root.path, "the user rewrites and narrows it")
    expect(office.projects.lessonBrief(for: sales, directory: "/elsewhere", task: "写报价") == nil, "a project lesson stays in its project")
    do { try office.projects.revise(kept, of: sales, text: "密码：abc12345", onlyProject: false); expect(false, "a secret is refused") } catch {}
    for i in 0..<EmployeeLesson.limit {
        settle(sales, "以后第\(i)条要这样做", "好\n```myteam-memory\n经验：第\(i)条做法（依据：以后第\(i)条要这样做）\n```")
        office.projects.confirm(office.projects.lessons(of: sales).last!, of: sales)
    }
    let all = office.projects.lessons(of: sales)
    expect(all.filter(\.inUse).count == EmployeeLesson.limit && all.count == EmployeeLesson.limit + 1 && all[0].shelved == true,
           "past the limit the oldest is put away, not deleted")
    let full = office.projects.lessonBrief(for: sales, directory: root.path, task: "第29条")!
    expect(full.utf8.count < 4_400 && full.contains("第29条做法"), "the brief stays short")

    // Persisted with the member.
    try db.save(office)
    let restarted = try TeamDatabase(url: url)
    let again = try restarted.load()
    expect(again.projects.lessons(of: sales) == office.projects.lessons(of: sales) && again.projects.lessons(of: engineer).isEmpty, "lessons survive a restart")
    var reopened = again
    reopened.projects.drop(all[0], of: sales)
    try restarted.save(reopened)
    let after = try TeamDatabase(url: url).load()
    expect(after.projects.lessons(of: sales).count == EmployeeLesson.limit, "a deletion is saved")
}

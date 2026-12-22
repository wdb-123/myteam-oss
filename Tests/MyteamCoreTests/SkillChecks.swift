import MyteamSkills
import Foundation
import MyteamCore

private let shipped = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/MyteamApp/Resources/Capabilities").standardizedFileURL

private func draft(_ name: String = "整理报价", duty: String = "销售", effects: String = "起草", words: String = "整理报价、报价单", guide: String = "1. 核对数量和币种。\n2. 名称：这一行属于方法。") -> String {
    "```myteam-skill\n名称：\(name)\n岗位：\(duty)\n用途：把零散报价整理成表\n作用：\(effects)\n触发词：\(words)\n需要资料：客户要的数量\n示例任务：\(words.components(separatedBy: "、")[0])：\n工作方法：\n\(guide)\n```"
}

/// A method goes from a sentence in the chat to every later task, and back, without a new version of the app.
@MainActor func checkSkills() throws {
    let builtin = try Capability.load(from: shipped)
    let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("skills-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    var archive = Archive()
    archive.live = true
    archive.projects.capabilities = builtin
    func join(_ name: String, _ job: String, lead: String? = nil) throws -> Role {
        var form = EmployeeForm()
        (form.name, form.job, form.directory, form.lead) = (name, job, folder.path, lead)
        return try archive.projects.upsert(form)
    }
    let hr = try join("HR-大黄", "帮我招人"), seller = try join("销售-皮卡丘", "找客户"), buyer = try join("采购-金算盘", "找供应商")
    let chief = try join("韦大黑", "架构师，写代码"), data = try join("数据工程-阿数", "数据清洗", lead: chief.id)
    func receiver(_ text: String) -> Role? { if case .ready(let tasks) = archive.projects.preview(text) { tasks.first?.role } else { nil } }
    func methods(_ text: String, _ role: Role) -> [String] { archive.projects.capabilities(for: Assignment(role: role, instruction: text)).map(\.id) }

    // The learner gets the request, even when the new skill sounds like somebody else's job.
    precondition(receiver("给皮卡丘加一个整理报价的能力") == seller && receiver("给采购岗位新增一个验货能力") == buyer)
    precondition(receiver("给阿数加一个检查日志的能力") == data && receiver("帮我加能力") == hr)
    precondition(receiver("帮我招聘一位有数据能力的员工") == hr && methods("帮我招聘一位有数据能力的员工", hr) == ["employee-hire"])
    precondition(methods("给皮卡丘加一个整理报价的能力", seller).first == "capability-write" && !methods("对比报价和交期", buyer).contains("capability-write"))

    func deliver(_ text: String, to role: Role, _ reply: String) -> String {
        let run = archive.projects.submit(text, to: role)[0]
        archive.projects.finish(run, summary: "说明。\n\n" + reply, thread: UUID())
        guard case let .report(_, said, _) = archive.projects.events.last!.kind else { fatalError("no reply") }
        return said
    }
    let said = deliver("给皮卡丘加一个整理报价的能力", to: seller, draft())
    precondition(said.contains("等你决定") && !said.contains("myteam-skill") && !said.contains("核对数量"))
    precondition(methods("整理报价：甲 10 元", seller).allSatisfy { !$0.hasPrefix("own-") } && archive.shelf == nil, "nothing works before approval")
    // A remark goes back to the writer with the method and the present draft; the new one replaces the old.
    let first = archive.projects.openDecisions[0]
    let revision = try archive.projects.answer(first, with: "再加上含税说明")[0]
    precondition(revision.assignment.context == first.question && archive.projects.capabilities(for: revision.assignment).first?.id == "capability-write")
    archive.projects.finish(revision, summary: draft(guide: "1. 核对数量、币种和是否含税。"), thread: UUID())
    precondition(archive.projects.openDecisions.count == 1)
    let second = archive.projects.openDecisions[0]
    do { try archive.approve(first, among: builtin); fatalError("an old draft was approved") } catch {}
    try archive.approve(second, among: builtin)
    do { try archive.approve(second, among: builtin); fatalError("approved twice") } catch {}
    let module = archive.shelf!.modules[0]
    precondition(archive.projects.openDecisions.isEmpty && methods("整理报价：甲 10 元", seller) == [module] && methods("整理报价：甲 10 元", buyer).isEmpty)
    precondition(receiver("整理报价：甲 10 元") == seller, "the secretary knows the new words")

    // Everything that would reach further than a method is refused with a reason, and the reply survives.
    for (bad, reason) in [(draft(effects: "联系外部的人"), "审批程序"), (draft(effects: "起草、花钱"), "审批程序"), (draft(duty: "法务"), "没有「法务」"), (draft(words: "价"), "触发词"),
                          (draft(guide: "用密钥：abcd123456 登录"), "密码或密钥"), (draft(guide: String(repeating: "长", count: 1_400)), "1300"), (draft(guide: ""), "不能为空"), (draft().replacingOccurrences(of: "示例任务：整理报价", with: "示例任务：随便看看"), "示例任务"),
                          (draft("创建 AI 员工", duty: "HR"), "内置流程"), (draft("给岗位加能力", duty: "HR"), "内置流程")] {
        let before = archive.projects.openDecisions.count, answer = deliver("给皮卡丘加一个整理报价的能力", to: seller, bad)
        if let open = archive.projects.openDecisions.last, archive.projects.openDecisions.count > before {
            do { try archive.approve(open, among: builtin); fatalError("approved: \(reason)") }
            catch { precondition(error.localizedDescription.contains(reason), error.localizedDescription) }
            archive.projects.dismiss(open)
        } else { precondition(answer.contains("没有通过检查") && answer.contains(reason), answer) }
    }
    // A method never pulls in facts that the user did not see on the card.
    _ = deliver("给皮卡丘加一个名单能力", to: seller, draft("名单", words: "列名单", guide: "按 {成员} 列出。"))
    try archive.approve(archive.projects.openDecisions[0], among: builtin)
    precondition(archive.projects.capabilities.first { $0.name == "名单" }!.filling(["成员": "秘密"]).guide == "按 {成员} 列出。")
    precondition(archive.projects.clashes(of: CapabilityRequest(question: second.question.replacingOccurrences(of: "整理报价、报价单", with: "整理报价、比价"))!) == ["「比价」已用于采购的「报价和交期对比」"])

    // A built-in method can be improved, and comes back when the improvement is switched off.
    let compare = builtin.first { $0.id == "quote-compare" }!
    _ = deliver("改进报价和交期对比这个能力", to: buyer, draft(compare.name, duty: "采购", words: "比价", guide: "先算到手价。"))
    try archive.approve(archive.projects.openDecisions[0], among: builtin)
    precondition(archive.projects.capabilities.first { $0.id == compare.id }?.guide == "先算到手价。" && archive.projects.capabilities.filter { $0.name == compare.name }.count == 1)
    try archive.use(nil, of: compare.id, among: builtin)
    precondition(archive.projects.capabilities.first { $0.id == compare.id } == compare)

    // Second version, back to the first, restart.
    _ = deliver("改进整理报价这个能力", to: seller, draft(guide: "第二版"))
    try archive.approve(archive.projects.openDecisions[0], among: builtin)
    precondition(archive.shelf!.active[module] == 2 && archive.projects.capabilities.first { $0.id == module }?.guide == "第二版")
    try archive.use(1, of: module, among: builtin)
    let url = folder.appendingPathComponent("team.sqlite3"), db = try TeamDatabase(url: url)
    _ = try db.load()
    try db.save(archive)
    let again = try TeamDatabase(url: url).load()
    precondition(again.shelf?.versions.map(\.text) == archive.shelf?.versions.map(\.text) && again.shelf?.active == archive.shelf?.active && again.shelf?.history(of: module).count == 2)
    precondition(again.shelf!.over(builtin).first { $0.id == module }?.guide == "1. 核对数量、币种和是否含税。")
    try archive.use(nil, of: module, among: builtin)
    try db.save(archive)
    let off = try TeamDatabase(url: url).load()
    precondition(off.shelf?.active[module] == nil && methods("整理报价：甲 10 元", seller) != [module], "switched off")

    // Export and import carry the same text to another team.
    let text = archive.shelf!.history(of: module)[0].text
    var other = Archive()
    other.live = true
    try other.adopt(CapabilityRequest.reading(text.replacingOccurrences(of: "\n", with: "\r\n") + "\n"), among: builtin)
    precondition(other.shelf?.versions.first?.text == text && other.shelf?.versions.first?.authorID == nil)
    precondition((try? CapabilityRequest.reading("随便一个文件")) == nil)
    let library = SkillLibrary(folder: shipped)
    var destination = Archive()
    destination.live = true
    library.install(in: &destination)
    let file = folder.appendingPathComponent("skill.md")
    try text.write(to: file, atomically: true, encoding: .utf8)
    try library.preview(file, team: destination.projects)
    guard let request = library.importing else { fatalError("no skill preview") }
    expect(destination.shelf == nil && library.isBuiltin("capability-write"), "preview does not install")
    try library.apply(.adopt(request), to: &destination)
    expect(destination.shelf?.versions.first?.text == text, "approved preview installs")
    guard let imported = destination.shelf?.modules.first else { fatalError("missing imported skill") }
    expect(destination.shelf?.active[imported] == 1, "new skill is active")
    try library.apply(.use(nil, module: imported), to: &destination)
    expect(destination.shelf?.active[imported] == nil, "deactivate through skill library")
    try Data(repeating: 65, count: 20_000).write(to: file)
    do { try library.preview(file, team: destination.projects); fatalError("oversized preview") } catch {}
    print("PASS: methods from the chat: approval, refusals, versions, restart, export")
}

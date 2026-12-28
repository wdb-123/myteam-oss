import Foundation
import MyteamCore
import SQLite3

/// A lead with its own people: who may belong to whom, who gets the work, and what each one knows.
@MainActor func checkTeams() throws {
    var archive = Archive(); archive.live = true
    let path = FileManager.default.currentDirectoryPath
    func form(_ name: String, _ job: String, _ words: String = "", lead: String? = nil) -> EmployeeForm {
        var form = EmployeeForm()
        (form.name, form.job, form.words, form.directory, form.unit, form.lead) = (name, job, words, path, .engineering, lead)
        return form
    }
    func refused(_ form: EmployeeForm, _ reason: String) {
        do { _ = try archive.projects.upsert(form); fatalError("accepted: \(reason)") }
        catch { precondition(error.localizedDescription.contains(reason), error.localizedDescription) }
    }
    let chief = try archive.projects.upsert(form("韦大黑", "软件架构", "架构"))
    let data = try archive.projects.upsert(form("数据工程-阿数", "数据采集和清洗", "数据清洗", lead: "韦大黑"))
    let ops = try archive.projects.upsert(form("平台运维-阿维", "服务器和环境", "服务器", lead: chief.id))
    refused(form("小四", "杂务", lead: data.id), "只有一层")
    refused(form("小五", "杂务", lead: "没有这个人"), "没有找到上级")
    var up = EmployeeForm(role: chief, state: archive.projects.roles[chief]!); up.lead = data.id
    refused(up, "只有一层")
    precondition(archive.projects.team(of: chief) == [data, ops] && archive.projects.lead(of: ops) == chief && archive.projects.hands(of: chief).count == 2)

    func receivers(_ text: String) -> [Role] { if case .dispatch(let tasks) = archive.projects.plan(text) { tasks.map(\.role) } else { [] } }
    precondition(receivers("数据清洗做一下") == [chief], "department work goes to the lead")
    precondition(receivers("@数据工程-阿数 数据清洗做一下") == [data], "the user may still name one")

    precondition(archive.projects.projectMember(for: .build) == chief)
    precondition(archive.projects.projectMember(for: .operations) == ops)
    precondition(Initiative.requestedGoal("请产品牵头，研发写代码，市场做宣传方案") != nil)
    for text in ["技术和市场怎么分工？", "先不要立项，安排技术和市场", "整理昨天的报告", "请研发修复这个问题"] {
        precondition(Initiative.requestedGoal(text) == nil)
    }
    let old = try Initiative(goal: "旧项目保留已有步骤")
    var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as! [String:Any]
    json["steps"] = (json["steps"] as! [[String:Any]]).dropLast(2).map { $0 }
    let recovered = try JSONDecoder().decode(Initiative.self, from: JSONSerialization.data(withJSONObject: json))
    precondition(recovered.execution == [.build, .content, .leads] && recovered.ownerID == nil)
    let team = archive.projects.hands(of: chief)
    let reply = "拆成两块。\n```myteam-delegate\n- 数据工程-阿数：清洗日志，交付统计\n阿维：检查服务器容量\n陌生人：不该存在的任务\n数据工程-阿数：重复的一行\n```"
    let plan = Delegation(reply: reply + "\n", team: team)!
    precondition(plan.items.map(\.member) == [data, ops] && Delegation(reply: reply + "\n还有话", team: team) == nil && Delegation(reply: "没有代码块", team: team) == nil)
    precondition(!Delegation.closing(reply).contains("myteam-delegate"))
    let withMemory = reply + "\n\n```myteam-memory\n进度：已拆分给两位下属\n```"
    precondition(Delegation(reply: withMemory, team: team)?.items == plan.items, "a trailing memory block does not hide the hand-out")
    precondition(!Delegation.closing(withMemory).contains("myteam-delegate"))
    precondition(Delegation(reply: reply + "\n还有话\n```myteam-memory\n进度：x\n```", team: team) == nil, "text between the blocks still cancels it")

    var peers = archive.projects
    let sender = peers.submit("检查远端环境", to: data)[0]
    let receiver = peers.submit("检查任务状态", to: ops)[0]
    precondition(peers.canRequestHandoff(sender) && peers.collaborators(for: sender).contains(ops))
    let queued = peers.delegate(plan.items[1], from: sender)!
    precondition(queued.started.isEmpty && peers.progress(of: queued.run, by: ops) == .queued)
    precondition(peers.delegate(plan.items[0], from: receiver) == nil, "concurrent peer requests must not deadlock")
    var direct = archive.projects
    let original = direct.submit("让同事核对日志", to: data)[0]
    let child = direct.delegate(plan.items[1], from: original)!.started[0]
    precondition(!direct.canRequestHandoff(child) && direct.collaborators(for: child).isEmpty)
    let switchBlock = "```myteam-handoff\ncodex\n继续检查主机\n```"
    precondition(AgentHandoff(reply: switchBlock + "\n```myteam-memory\n进度：已交接\n```")?.engine == .codex)
    precondition(AgentHandoff(reply: switchBlock + "\n仅举例") == nil)
    precondition(AgentHandoff(reply: switchBlock.replacingOccurrences(of: "codex", with: "unknown")) == nil)
    for tool in Engine.allCases {
        let check = TaskPreflight(task: "ssh worker", member: data.title, engine: tool, access: .workspaceWrite,
                                  canGrant: true, brief: DeviceBrief.make(task: "ssh worker", cards: [], credentials: []),
                                  deviceCheck: false, macSSH: true)
        precondition(check.needs == [.device] && check.gaps.isEmpty)
    }

    let top = archive.projects.submit("整理数据", to: chief)[0]
    let (run, started) = archive.projects.delegate(plan.items[0], from: top)!
    precondition(started.count == 1 && archive.projects.events.last?.by == chief.id && archive.projects.recentRecipients == [chief.id], "a hand-out does not reorder the list")
    precondition(archive.projects.delegate(.init(member: chief, task: "给自己派活"), from: top) == nil)
    archive.projects.finish(started[0], summary: "共 120 行\n```myteam-memory\n进度：清洗完成\n```", thread: UUID())
    precondition(archive.projects.outcome(of: run)?.contains("120") == true)
    let other = archive.projects.delegate(plan.items[1], from: top)!
    archive.projects.stop(other.started[0], reason: "已停止")
    precondition(archive.projects.outcome(of: other.run) == nil, "a stopped task has no result")
    archive.projects.finish(top, summary: "好了\n```myteam-memory\n约定：日志保留 30 天\n待办：只和我有关的事\n```", thread: UUID())
    func known(_ role: Role) -> String { archive.projects.memoryBrief(for: role)?.items.map(\.text).joined(separator: "\n") ?? "" }
    precondition(known(chief).contains("清洗完成"), "the lead knows what its people did")
    precondition(known(data).contains("日志保留 30 天") && !known(data).contains("只和我有关"), "people know the lead's rules, not its to-dos")
    precondition(!known(ops).contains("清洗完成"), "colleagues are not given each other's progress")

    var hire = HireRequest(question: "新成员档案，确认后上岗：\n姓名：算法研究-阿研\n职能：技术\n岗位职责：做实验\n关键词：训练\n头像：机器人7\nAI：Codex\n备用：无\n权限：只读\n上级：韦大黑\n配置文件：\n# 身份\n你是研究员")
    precondition(hire?.lead == "韦大黑", "HR can name the lead")
    hire = HireRequest(question: "新成员档案，确认后上岗：\n姓名：甲\n职能：技术\n岗位职责：乙\n关键词：\n头像：机器人7\nAI：Codex\n备用：无\n权限：只读\n配置文件：\n丙")
    precondition(hire != nil && hire?.lead == nil, "older profiles still open")

    let folder = try makeDatabaseTestFolder()
    try checkTrial(folder, chief, data, archive.projects)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appendingPathComponent("team.sqlite3")
    let db = try TeamDatabase(url: url)
    _ = try db.load()
    try db.save(archive)
    precondition(try! db.load().projects.team(of: chief) == [data, ops], "the department was not saved")
    try checkKeys(url, archive)
    var free = EmployeeForm(role: ops, state: archive.projects.roles[ops]!); free.lead = nil
    _ = try archive.projects.upsert(free)
    let again = try TeamDatabase(url: url)
    _ = try again.load()
    try again.save(archive)
    precondition(try! again.load().projects.team(of: chief) == [data])
    print("PASS: departments, routing to the lead, memory within a department")
}

/// The same file seen without Myteam: every message and task is tied to its sender, receiver and origin.
@MainActor private func checkKeys(_ url: URL, _ archive: Archive) throws {
    var pointer: OpaquePointer?
    guard sqlite3_open(url.path, &pointer) == SQLITE_OK, let raw = pointer else { fatalError("cannot open") }
    defer { sqlite3_close(raw) }
    func run(_ text: String) -> Bool { sqlite3_exec(raw, text, nil, nil, nil) == SQLITE_OK }
    func value(_ text: String) -> String {
        var row: OpaquePointer?
        guard sqlite3_prepare_v2(raw, text, -1, &row, nil) == SQLITE_OK else { fatalError(String(cString: sqlite3_errmsg(raw))) }
        defer { sqlite3_finalize(row) }
        return sqlite3_step(row) == SQLITE_ROW ? sqlite3_column_text(row, 0).map { String(cString: $0) } ?? "null" : "none"
    }
    func intact() {
        precondition(value("PRAGMA foreign_key_check") == "none")
        precondition(value("SELECT (SELECT COUNT(*) FROM messages) = (SELECT COUNT(*) FROM group_events)") == "1")
        // Lead's task <- its people's tasks <- their replies, each with the right names on both ends.
        precondition(value("SELECT COUNT(*) FROM message_tasks c JOIN message_tasks p ON p.id = c.parent_id WHERE p.instruction = '整理数据'") == "2")
        precondition(value("SELECT GROUP_CONCAT(given_by) FROM task_overview WHERE parent_id IS NOT NULL") == "韦大黑,韦大黑")
        precondition(value("SELECT e.name FROM messages r JOIN message_tasks t ON t.id = r.task_id JOIN employees e ON e.id = t.employee_id WHERE r.body LIKE '共 120 行%' AND r.sender_id = e.id AND r.reply_to = t.message_id") == "数据工程-阿数")
        precondition(value("SELECT sender FROM messages WHERE kind = 'assignment' ORDER BY seq LIMIT 1") == "user", "sent straight to a member")
    }
    intact()
    precondition(run("PRAGMA foreign_keys=ON"))
    let ids = archive.projects.employees.map(\.id)
    precondition(!run("UPDATE employee_leads SET lead_id='\(ids[1])' WHERE employee_id='\(ids[2])'"), "a second level was accepted")
    precondition(!run("INSERT INTO employee_leads VALUES('\(ids[0])','\(ids[0])')"), "own lead accepted")
    precondition(!run("INSERT INTO employee_leads VALUES('nobody','\(ids[0])')"), "unknown member accepted")
    precondition(!run("DELETE FROM employees WHERE id='\(ids[1])'"), "a member with messages was deleted")
    precondition(!run("UPDATE messages SET reply_to='nothing' WHERE seq=1"), "a reply to nothing was accepted")
    // As after using an earlier version, which does not know these tables.
    precondition(run("PRAGMA foreign_keys=OFF") && run("DELETE FROM message_tasks") && run("DELETE FROM messages"))
    _ = try TeamDatabase(url: url).load()
    intact()
    print("PASS: keys between members, leads, messages and tasks")
}

/// Adds members from profile files to a database Myteam is not using.
@MainActor func hireFrom(_ file: String, profiles: [String]) throws {
    let db = try TeamDatabase(url: URL(fileURLWithPath: file))
    var state = try db.load()
    for path in profiles {
        let text = try String(contentsOfFile: path, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let hire = HireRequest(question: text) else { fatalError("not a profile: \(path)") }
        let lead = hire.lead.flatMap { name in state.projects.employees.first { $0.title == name } }
        guard let folder = (lead.flatMap { state.projects.roles[$0]?.directory }) else { fatalError("no lead with a project: \(path)") }
        let role = try state.projects.upsert(hire.form(directory: folder))
        print("joined:", role.title, "| lead", state.projects.lead(of: role)?.title ?? "-", "|", state.projects.roles[role]!.access.label, "|", role.duty)
    }
    try db.save(state)
}

@MainActor private func checkTrial(_ root: URL, _ chief: Role, _ data: Role, _ existing: Workspace) throws {
    let base = root.resolvingSymlinksInPath()
    let product = base.appendingPathComponent("product")
    let link = base.appendingPathComponent("link")
    let hidden = base.appendingPathComponent(".private")
    let fm = FileManager.default
    try fm.createDirectory(at: product, withIntermediateDirectories: true)
    try fm.createDirectory(at: hidden, withIntermediateDirectories: true)
    try fm.createSymbolicLink(at: link, withDestinationURL: product)
    func grant(_ dir: URL) throws -> ProjectTrial {
        try ProjectTrial(directory: dir.path, workspace: base.path, lead: chief.id, writers: [chief.id, data.id], objective: "离线复核")
    }
    for bad in [base, base.deletingLastPathComponent(), link, hidden, product.appendingPathComponent("missing")] {
        precondition((try? grant(bad)) == nil)
    }
    let scope = try grant(product)
    precondition(try! scope.access(member: data.id, engine: .codex, workspace: base.path, work: .build, delegated: true) == .workspaceWrite)
    precondition(try! scope.access(member: data.id, engine: .codex, workspace: base.path, work: .acceptance, delegated: true) == .readOnly)
    precondition(try! scope.access(member: data.id, engine: .cursor, workspace: base.path, work: .build, delegated: true) == .readOnly)
    precondition((try? scope.access(member: data.id, engine: .codex, workspace: product.path, work: .build, delegated: true)) == nil)
    var office = existing
    let seat = office.roles[data]!
    let job = office.submit("复核样本", to: data)[0]
    let report = String(repeating: "证", count: 14_000) + "交付尾标"
    office.finish(job, summary: report, thread: UUID(), isolated: true)
    precondition(office.roles[data]?.thread == seat.thread && office.roles[data]?.access == seat.access)
    precondition(Delegation.report([(data, office.outcome(of: job.id))], last: true).contains("交付尾标"))
    var item = try Initiative(goal: "验收长篇交付物", ownerID: chief.id)
    item.record(pledge())
    func finishRound(_ result: String) {
        let ready = item.ready()
        precondition(!ready.isEmpty)
        for work in ready {
            let id = UUID()
            item.started(work, by: chief, run: id)
            item.finished(id, result: work == .research ? "【竞品】示例甲 | https://a.example.org | 批量导入缺逐行记录\n【竞品】示例乙 | https://b.example.org | 单行核对耗时\n【现有用户】无 | 已查客户和工单记录 | 先在采购社群找试点\n【现有产品】无 | 已查产品记录 | 新产品\n【用户证据】合成访谈，付费待验证\n【差异】用同批数据核对异常留痕\n【需求来源】访谈/甲.md | 采购每周手工核价三次\n【需求来源】反馈/乙.md | 报价员逐项查找原表\n【投入】已承诺试点 | 访谈/试点.md | 采购负责人约定周二提供脱敏清单" : work == .proposal ? strategyFixture : result)
        }
    }
    for _ in 0..<5 { finishRound("已评审") }
    precondition(item.stage == .deciding)
    var incomplete = item
    incomplete.revise("只核对客户证据")
    while let work = incomplete.ready().first {
        let id = UUID()
        incomplete.started(work, by: chief, run: id)
        incomplete.finished(id, result: "仅有宣传口号")
    }
    incomplete.startTrial(scope)
    precondition(incomplete.stage == .deciding && incomplete.trial == nil && incomplete.approved == nil)
    incomplete.reassessDemand("追加实施商访谈")
    precondition(incomplete.ready() == [.research] && incomplete.step(.cost).result.isEmpty &&
                 incomplete.background(for: .research).contains("追加实施商访谈"))
    item.startTrial(scope)
    let approved = item.approved
    finishRound(report)
    item.startTrial(scope)
    precondition(item.previousRounds == nil && item.ready() == [.operations, .purchaseCheck, .actualCost])
    precondition(item.background(for: .operations).contains("交付尾标"))
    finishRound("已核验")
    precondition(item.ready() == [.content] && item.background(for: .content).contains("已核验"))
    finishRound("实机演示")
    finishRound("跟进")
    finishRound("【返工】build 补回缺失列")
    precondition(item.ready() == [.build] && item.background(for: .build).contains("补回缺失列"))
    item = try JSONDecoder().decode(Initiative.self, from: JSONEncoder().encode(item))
    finishRound("修复")
    precondition(item.ready() == [.operations, .purchaseCheck, .actualCost])
    finishRound("复测")
    precondition(item.ready() == [.content] && item.step(.leads).status == .waiting)
    finishRound("重新演示")
    finishRound("重新核对")
    finishRound("【返工】build 再次失败")
    item.complete()
    precondition(item.stage == .running && !item.canComplete && item.canRepeat && item.ready().isEmpty)
    let blockedID = item.reviewID!
    item.startTrial(scope)
    precondition(item.approved == approved && item.previousRounds == nil && item.ready().isEmpty)
    item.enterReleaseReview(blockedID)
    precondition(item.stage == .running)
    item.parkRound(blockedID)
    item = try JSONDecoder().decode(Initiative.self, from: JSONEncoder().encode(item))
    precondition(item.stage == .parked && !item.canRepeat && !item.requestReview("新材料"))
    item.resumeReview(blockedID)
    precondition(!item.requestReview("  ") && item.requestReview("计时记录.csv"))
    precondition(item.ready() == [.acceptance] && item.background(for: .acceptance).contains("计时记录.csv"))
    finishRound("【返工】build 仍缺条件")
    precondition(item.ready().isEmpty && !item.canComplete && !item.requestReview("计时记录.csv"))
    precondition(item.requestReview("新计时记录.csv"))
    finishRound("已复核\n【验收】通过")
    precondition(item.canComplete && item.priorReviews?.count == 2)
    item.parkRound(blockedID)
    precondition(item.stage == .running)
    var releasing = item
    let id = releasing.reviewID!
    releasing.enterReleaseReview(id)
    precondition(releasing.stage == .running && !releasing.approveMaterials(id, records: [:]))
    let proof = Dictionary(uniqueKeysWithValues: Initiative.MaterialReview.items.map { ($0, "材料-" + $0) })
    var noPrice = proof
    noPrice.removeValue(forKey: "定价与回本依据")
    precondition(!releasing.approveMaterials(id, records: noPrice))
    var noChannel = proof
    noChannel.removeValue(forKey: "宣发渠道与停止条件")
    precondition(!releasing.approveMaterials(id, records: noChannel))
    precondition(!releasing.approveMaterials(blockedID, records: proof))
    precondition(releasing.approveMaterials(id, records: proof))
    releasing = try JSONDecoder().decode(Initiative.self, from: JSONEncoder().encode(releasing))
    precondition(releasing.materialsApproved)
    releasing.enterReleaseReview(id)
    precondition(releasing.stage == .release && !releasing.canRepeat && releasing.ready().isEmpty)
    precondition(!releasing.recordRelease(id, version: "1", target: "测试", rollback: "0", receipt: "  "))
    precondition(!releasing.recordRelease(blockedID, version: "1", target: "测试", rollback: "0", receipt: "已确认"))
    precondition(releasing.recordRelease(id, version: "1", target: "测试", rollback: "0", receipt: "已确认"))
    releasing = try JSONDecoder().decode(Initiative.self, from: JSONEncoder().encode(releasing))
    precondition(releasing.stage == .done && releasing.release?.version == "1")
    precondition(!releasing.recordRelease(id, version: "2", target: "测试", rollback: "1", receipt: "重复"))
    precondition(item.approveMaterials(id, records: proof))
    item.startTrial(scope)
    precondition(!item.materialsApproved)
    precondition(item.approved == approved && item.previousRounds?.count == 1 && item.correction == nil && item.evidence == nil)
    finishRound("开发完成")
    finishRound("复核完成")
    finishRound("新版本演示")
    finishRound("更新跟进")
    finishRound("已复核\n【验收】通过")
    precondition(item.canComplete)
    item.complete()
    precondition(item.stage == .done && !item.canRepeat)
    print("PASS: scoped trial, lossless handoff, one rework, restart and explicit acceptance")
}

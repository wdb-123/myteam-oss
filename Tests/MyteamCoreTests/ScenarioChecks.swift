import Foundation
import MyteamCore
import SQLite3

/// The original end-to-end script: one team goes from routing and chat through archives, shared memory,
/// tool switches, hiring, accounts, capabilities, migration and company knowledge. Each step builds on the
/// state the previous ones left, so it stays one group.
@MainActor func checkScenario() async throws {
    expect(Role.allCases.count == 12, "exactly 12 roles")
    let quotaFixture = try CodexUsage.parse(Data(#"{"rateLimits":{"primary":{"usedPercent":95}},"rateLimitsByLimitId":{"codex":{"primary":{"windowDurationMins":300,"usedPercent":20},"secondary":{"windowDurationMins":10080,"usedPercent":100},"credits":{"balance":"0"}}}}"#.utf8))
    expect(quotaFixture.windows.map(\.label) == ["5h","周"], "use Codex-specific windows")
    expect(quotaFixture.windows.map(\.remaining) == ["80%","0%"] && quotaFixture.credits == "0","separate credits and remaining percentages")
    let weekly = try CodexUsage.parse(Data(#"{"rateLimits":{"primary":{"usedPercent":20,"resetsAt":1},"secondary":{"usedPercent":16,"windowDurationMins":10080}}}"#.utf8))
    expect(weekly.windows.count == 1 && weekly.windows[0].remaining == "84%" && weekly.credits == nil, "no invented or expired balances")
    expect((try? CodexUsage.parse(Data(#"{"rateLimits":{"primary":null}}"#.utf8))) == nil, "unavailable is not zero")
    expect(Set(Role.allCases.map(\.id)).count == 12, "unique role ids")
    expect(Role.allCases.prefix(6).last == .diagnostics && Role.allCases.suffix(6).first == .pi, "stable left and right rails")

    let router = SecretaryRouter()
    guard case let .dispatch(assignments) = router.route("查一下昨晚训练有没有掉点，再跑一遍回归测试。") else { fatalError("Expected dispatch") }
    expect(assignments.map(\.role) == [.pi, .xdec], "two-project split")
    expect(assignments[1].instruction.hasPrefix("跑"), "preserves the verb")
    expect(router.route("@Pi0.5 帮我看看回归任务") == .dispatch([Assignment(role: .pi, instruction: "帮我看看回归任务")]), "explicit mention wins")
    for invalid in ["@Pi0.5x 查训练", "@不存在 跑回归", "@Pi0.5", "@Pi0.5 测试 @X-Dec"] {
        guard case .clarify = router.route(invalid) else { fatalError("Should clarify: \(invalid)") }
        checks += 1
    }

    var state = Workspace()
    if case .dispatch(let whole) = state.plan("跑回归测试，再把那个服务重启一下") { expect(whole.map(\.role) == [.xdec] && whole[0].instruction == "跑回归测试，再把那个服务重启一下", "a second half without an owner stays with the first, word for word") } else { fatalError("lost task") }
    expect(state.submit("把那个东西弄一下").isEmpty && state.roles[.xdec]?.current == nil, "nobody to talk to yet: ask")
    guard case .clarify? = state.events.last?.kind else { fatalError("Clarification must be visible") }
    checks += 1

    let started = state.submit("查训练掉点；跑回归测试")
    expect(Set(started.map { $0.assignment.role }) == [.pi, .xdec], "independent tasks start together")
    guard let first = state.roles[.xdec]?.current else { fatalError("Missing regression run") }
    expect(state.submit("@X-Dec 再检查一轮").isEmpty, "busy role does not start twice")
    expect(state.roles[.xdec]?.pending.count == 1, "same-role task queued")
    guard let next = state.finish(first, summary: "样例完成") else { fatalError("Queue did not move forward") }
    expect(next.assignment.instruction == "再检查一轮", "FIFO")
    expect(state.roles[.pi]?.current != nil, "other role unaffected")
    expect(state.finish(first, summary: "重复回调") == nil, "duplicate completion ignored")
    expect(state.artifacts == Artifact.examples, "no automatic reports")
    guard case .report(.xdec, "演示完成：样例完成", nil)? = state.events.last?.kind else { fatalError("missing chat reply") }
    expect(state.finish(next, summary: "第二项结束") == nil, "no more queued work")
    expect(state.roles[.xdec]?.current == nil, "finished role returns idle")
    let allIDs = state.events.map(\.id)
    let xOnly = state.groupEvents(for:.xdec)
    expect(xOnly.count == 6, "two X-Dec turns without the unrelated clarification")
    guard case .user(let ownText) = xOnly[0].kind, case .dispatch(let ownTasks) = xOnly[1].kind else { fatalError("missing request context") }
    expect(ownText == "跑回归测试" && ownTasks.map(\.role) == [.xdec], "multi-recipient turn scoped to the member")
    expect(state.groupEvents(for:.pi).count == 2, "pending reports not fabricated")
    expect(state.groupEvents(for:.secretary).count == 6, "secretary shows dispatches and clarifications without reports")
    expect(state.groupEvents(for:nil).map(\.id) == allIDs && xOnly.map(\.id) == state.groupEvents(for:.xdec).map(\.id), "stable view IDs and untouched originals")
    expect(state.groupEvents(for:.center).isEmpty, "no conversations yet")
    var interleaved = state
    interleaved.stop(interleaved.roles[.pi]!.current!,reason:"停止")
    expect(interleaved.groupEvents(for:.xdec).map(\.id) == xOnly.map(\.id), "other member's interruption does not move this view")
    guard case .report(.pi,_,nil)? = interleaved.groupEvents(for:.pi).last?.kind else { fatalError("missing interruption") }
    checks += 1
    var archive = Archive()
    archive.live = true
    archive.projectDraft = "draft"
    archive.demoDraft = "hidden-data"
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent("Myteam checks \(UUID())").resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: temp) }
    let path = temp.appendingPathComponent("state.json")
    var office = Workspace(live: true)
    var hrForm = EmployeeForm()
    hrForm.name = "HR-大黄"
    hrForm.job = "帮你招到合适的人"
    hrForm.directory = temp.path
    let hr = try office.upsert(hrForm)
    var designerForm = EmployeeForm()
    designerForm.name = "小陈"
    designerForm.job = "负责机械设计和图纸校对"
    designerForm.words = "机械设计"
    designerForm.directory = temp.path
    let designer = try office.upsert(designerForm)
    do {
        var chats = office
        let original = chats.active
        func order(_ team: Workspace) -> [Role] { team.activeByConversation(team.recentRecipients) }
        expect(order(chats) == original, "untouched roster keeps configured order")
        let older = chats.submit("整理需求", to: hr)[0]
        chats.submit("@小陈 校对图纸")
        expect(order(chats) == [designer, hr], "most recently messaged member first")
        chats.finish(older, summary: "收到", thread: UUID())
        expect(order(chats) == [designer, hr], "late replies do not steal focus")
        chats.submit("后台任务", to: hr, automatic: true)
        expect(order(chats) == [designer, hr], "automatic work does not reorder staff")
        chats.submit("补充说明", to: hr)
        expect(order(chats) == [hr, designer] && chats.active == original, "queued direct messages promote without changing routing")
        let reopened = try JSONDecoder().decode(Workspace.self, from: JSONEncoder().encode(chats))
        expect(order(reopened) == [hr, designer], "conversation order survives archive reload")
    }
    let query = "这样的，你帮我看看当前市面上的机械设计的岗位"
    let hiringPlan = RouteDecision.dispatch([Assignment(role: hr, instruction: query)])
    expect(office.plan(query) == hiringPlan, "job search routes to HR, not mechanical design")
    expect(office.plan("@秘书 " + query) == hiringPlan, "explicit secretary uses auto routing")
    expect(office.plan(query,to:designer) == .dispatch([Assignment(role:designer,instruction:query)]), "selected employee bypasses hiring routing")
    expect(office.plan("＠小陈：你好",to:designer) == .dispatch([Assignment(role:designer,instruction:"你好")]), "redundant direct mention is stripped")
    var directCheck = office
    expect(directCheck.submit("@HR-大黄 你好",to:designer).isEmpty && directCheck.events.isEmpty,"a conflicting mention never changes recipient")
    expect(directCheck.submit(query,to:.secretary).isEmpty && directCheck.events.isEmpty,"secretary log does not route")
    let chatText = try ChatFile(name:"test.txt",data:Data("消息正文".utf8))
    let refs = [chatText.ref]
    expect(office.plan("招聘；宣传",attachments:refs,to:designer) == .dispatch([Assignment(role:designer,instruction:"招聘；宣传",attachments:refs)]),"files stay with one direct message")
    let chatStore = try TeamDatabase(url:temp.appendingPathComponent("chat.sqlite3"))
    var chatState = try chatStore.load()
    chatState.projects = office
    chatState.projectAttachments = refs
    try chatStore.save(chatState, adding:[chatText])
    guard case .clarify = office.plan("机械设计；招聘", attachments:refs) else { fatalError("multi-recipient attachment leak") }
    let sendOne = chatState.projects.submit("@小陈 查看文件",attachments:refs)[0]
    chatState.projectAttachments = nil
    try chatStore.save(chatState)
    chatState.projects.stop(sendOne,reason:"retry")
    try chatStore.save(chatState)
    let chatRecovered = try chatStore.load()
    var replayTeam = chatRecovered.projects
    var switchedTeam = replayTeam
    let switchedTask = sendOne.assignment.selecting(.claude)!
    expect(!switchedTeam.matchesRetry(sendOne.id, task: Assignment(role: sendOne.assignment.role, instruction: "different")), "retry rejects different payload")
    let switchedRun = try switchedTeam.retryStopped(sendOne.id, task: switchedTask, skipping: [17])
    expect(switchedRun.assignment.attachments == refs && switchedRun.assignment.skipped == [17] &&
           switchedRun.assignment.modelChoice?.engine == .claude, "manual takeover preserves files and exclusions")
    let replayedRun = try replayTeam.retryStopped(sendOne.id, task: sendOne.assignment, skipping: [])
    expect(replayedRun.id != sendOne.id && replayedRun.assignment == sendOne.assignment, "retry restores original assignment and files")
    expect(replayTeam.retryTask(sendOne.id, for: sendOne.assignment.role) == nil, "double retry is unavailable")
    replayTeam.stop(replayedRun, reason: "失败")
    expect(replayTeam.retryTask(sendOne.id, for: sendOne.assignment.role) == nil, "stale retry cannot dispatch a newer failure")
    expect(replayTeam.retryTask(replayedRun.id, for: sendOne.assignment.role) != nil, "new failure can retry")
    do {
        // A phone sends its picture straight into a message, never through the composer's draft.
        let phoneStore = try TeamDatabase(url:temp.appendingPathComponent("phone-picture.sqlite3"))
        var phoneState = try phoneStore.load()
        phoneState.projects = office
        let phonePicture = try ChatFile(name:"phone.txt",data:Data("手机截图".utf8))
        _ = phoneState.projects.submit("@小陈 看这张图",attachments:[phonePicture.ref])
        do { try phoneStore.save(phoneState, adding:[phonePicture]) } catch { fatalError("a phone picture is saved with its message: \(error)") }
        expect((try? phoneStore.file(phonePicture.ref)) != nil, "the phone picture is kept")
    }
    var trial = chatRecovered
    var accounts = OperatingMonth()
    expect(accounts.balance == nil && accounts.gap == nil, "unknowns are not zeros")
    accounts.revenue = 0
    accounts.costs = 120
    accounts.target = 900
    expect(accounts.balance == -120 && accounts.gap == 1020, "loss and distance to target")
    do { try accounts.validate(); fatalError("accepted unsourced accounts") } catch { checks += 1 }
    accounts.source = "测试月报"
    var metric = Contribution.suggestions(for:.engineering)[1]
    metric.target = 0
    expect(metric.attained == nil, "no actual is not a failure")
    metric.actual = 0
    metric.evidence = "本月故障记录"
    expect(metric.attained == true, "zero ceiling reached")
    metric.actual = 2
    expect(metric.attained == false, "incident budget exceeded")
    accounts.goals[designer.id] = [metric]
    trial.operations = ["2026-01":accounts, "2026-02":OperatingMonth()]
    var revised = EmployeeForm(role:designer,state:trial.projects.roles[designer]!)
    revised.name = "产品研发"
    revised.unit = .engineering
    let tech = try trial.projects.upsert(revised)
    try chatStore.save(trial)
    let reopenedTrial = try chatStore.load()
    let renamedEvents = reopenedTrial.projects.groupEvents(for:tech)
    guard renamedEvents.count == 3, case .dispatch(let retained) = renamedEvents[1].kind else { fatalError("lost old name's chat") }
    expect(retained.first?.attachments == refs, "reopened, renamed member keeps attachment references")
    expect(reopenedTrial.operations?["2026-01"] == accounts && reopenedTrial.operations?["2026-02"]?.balance == nil, "months and contribution survive rename without double counting")
    expect(reopenedTrial.projects.employees.first(where:{ $0.id == tech.id })?.department == .engineering, "department survives restart")
    expect(reopenedTrial.projects.plan("找好用的 skill") == .dispatch([Assignment(role:hr,instruction:"找好用的 skill")]), "discover skills via HR")
    expect(reopenedTrial.projects.plan("debug") == .dispatch([Assignment(role:tech,instruction:"debug")]), "debug goes to engineering")
    var reviewMonth = accounts
    reviewMonth.goals[hr.id] = [Contribution.suggestions(for:.hr)[0]]
    let review = reviewMonth.reviewDraft(for:tech,period:"2026-01") ?? ""
    expect(review.contains("目标≤0小时，实际2小时") && review.contains("2026-01"), "review includes target and actual of selected staff")
    expect(!review.contains("关键岗位") && !review.contains("故障记录") && !review.contains("测试月报") && !review.contains("900"), "review omits other staff, evidence and books")
    guard case .dispatch(let reviewPlan) = reopenedTrial.projects.plan(review), reviewPlan.count == 1, reviewPlan.first?.role == tech else { fatalError("review not directed to owner") }
    checks += 1
    var duplicate = accounts
    duplicate.goals[designer.id] = [metric,metric]
    do { try duplicate.validate(); fatalError("duplicate goal") } catch { checks += 1 }
    var org = reopenedTrial.projects
    guard case .clarify = org.plan("新版本功能宣发") else { fatalError("marketing should not fall to engineering") }
    checks += 1
    var marketing = EmployeeForm()
    marketing.name = "小夏"
    marketing.job = "面向客户"
    marketing.unit = .marketing
    marketing.directory = temp.path
    let promoter = try org.upsert(marketing)
    expect(org.plan("新版本功能宣发") == .dispatch([Assignment(role:promoter,instruction:"新版本功能宣发")]), "marketing by explicit role")
    expect(org.plan("找实用的开发 Skill") == .dispatch([Assignment(role:hr,instruction:"找实用的开发 Skill")]), "find skill before engineering")
    let memoryDB = try TeamDatabase(url:temp.appendingPathComponent("secretary.sqlite3"))
    var memoryState = try memoryDB.load()
    var memoryForm = EmployeeForm()
    memoryForm.name = tech.title
    memoryForm.job = tech.responsibility
    memoryForm.directory = temp.path
    memoryForm.unit = .engineering
    let rememberedTech = try memoryState.projects.upsert(memoryForm)
    let rememberedHR = try memoryState.projects.upsert(hrForm)
    let rememberedMarketing = try memoryState.projects.upsert(marketing)
    let atlas = memoryState.projects.submit("@产品研发 整理 AtlasKit 截图")[0]
    memoryState.projects.finish(atlas,summary:"InternalOnlyTopic",thread:UUID())
    let cancelled = memoryState.projects.submit("@产品研发 CancelledTopic")[0]
    memoryState.projects.stop(cancelled,reason:"已停止")
    let recent = memoryState.projects.submit("@HR-大黄 安排面试")[0]
    memoryState.projects.finish(recent,summary:"已安排",thread:UUID())
    try memoryDB.save(memoryState)
    var remembered = try memoryDB.load().projects
    @MainActor func isOwner(_ text:String, _ role:Role) -> Bool {
        if case .dispatch(let tasks) = remembered.plan(text) { return tasks.count == 1 && tasks.first?.role == role }
        return false
    }
    expect(isOwner("继续",rememberedHR), "short continuation stays with current conversation")
    expect(isOwner("继续看看 AtlasKit",rememberedTech), "reopened successful tasks beat last contact")
    expect(isOwner("截图呢？",rememberedTech), "Chinese screenshot memory")
    expect(isOwner("@小夏 看看 AtlasKit",rememberedMarketing), "mention overrides work topics")
    expect(isOwner("招聘 AtlasKit 工程师",rememberedHR), "hiring intent outranks past work")
    expect(isOwner("看看群聊的输入框",rememberedTech), "composer belongs to engineering")
    for text in ["InternalOnlyTopic","CancelledTopic","继续催一下陌生订单"] {
        expect(isOwner(text,rememberedHR), "nothing points to somebody else, so the conversation goes on")
    }
    var secondDev = EmployeeForm()
    secondDev.directory = temp.path
    secondDev.name = "小张"
    secondDev.job = "技术研发，负责数据库"
    let peer = try remembered.upsert(secondDev)
    expect(isOwner("修复数据库",peer), "differentiate specialists in one department")
    expect(isOwner("修复 AtlasKit",rememberedTech), "history breaks department tie")
    let shared = remembered.submit("@小张 AtlasKit")[0]
    remembered.finish(shared,summary:"OK",thread:UUID())
    expect(isOwner("修复 AtlasKit",peer), "equal claims: whoever the user is talking to")
    expect(remembered.bind(peer,to:temp.appendingPathComponent("other").path) && isOwner("修复 AtlasKit",rememberedTech), "different project does not carry over task topics")
    var offDuty = EmployeeForm(role:rememberedTech,state:remembered.roles[rememberedTech]!)
    offDuty.cached = true
    try remembered.upsert(offDuty)
    expect(remembered.groupEvents(for:rememberedTech).count == 6,"cached employees keep original conversations")
    guard case .recall(let recalled) = remembered.preview("AtlasKit"), recalled == rememberedTech else { fatalError("silent dispatch to cached employee") }
    checks += 1
    let legacyText = String(repeating:"中文",count:96)
    let snippet = String(legacyText.prefix(160)) + "…"
    let report = Artifact(id:"id",role:hr,filename:"old.md",title:"报告",body:"说明\n\n任务：问\n\n" + legacyText)
    expect(report.fullReply(for:snippet) == legacyText && report.fullReply(for:"其他…") == "其他…", "only expand an exact old prefix")
    expect(chatRecovered.projects.roles[designer]?.retry?.attachments == refs, "attachment survives retry and reopen")
    expect((try? chatStore.file(chatText.ref))?.ref == chatText.ref, "sent file retained after clearing draft")
    expect((try? ChatFile(name:".env",data:Data("test".utf8))) == nil, "block obvious secrets")
    expect((try? ChatFile(name:"test.dat",data:Data([0,1]))) == nil, "reject unsupported binary")
    expect((try? ChatFile(name:"test.txt",data:Data(repeating:65,count:131073))) == nil, "no silent text truncation")
    expect(office.secretary.title == "秘书" && EmployeeAvatar.robots.contains(office.secretary.index) && office.plan("@秘书 " + query) == hiringPlan, "a new team has a neutral secretary")
    do { try office.nameSecretary("HR-大黄", avatar: 5); fatalError("took a member's name") } catch { checks += 1 }
    do { try office.nameSecretary("小@安", avatar: 5); fatalError("name that cannot be mentioned") } catch { checks += 1 }
    do { try office.nameSecretary("小安", avatar: 99); fatalError("unknown picture") } catch { checks += 1 }
    try office.nameSecretary(" 钟大屁 ", avatar: EmployeeAvatar.chikorita)
    expect(office.plan("@秘书 " + query) == hiringPlan, "the job always works as a name")
    expect(office.plan("@钟大屁 " + query) == hiringPlan && office.plan("＠钟大屁：" + query) == hiringPlan, "named secretary uses auto routing")
    expect(office.secretary.index == EmployeeAvatar.chikorita && office.secretary == .secretary && !office.active.contains(.secretary), "coordinator has a portrait without consuming a project slot")
    var duplicateSecretary = EmployeeForm()
    duplicateSecretary.name = "秘书"
    duplicateSecretary.job = "其它岗位"
    do { _ = try office.upsert(duplicateSecretary); fatalError("the job is taken too") } catch { checks += 1 }
    duplicateSecretary.name = "钟大屁"
    do { _ = try office.upsert(duplicateSecretary); fatalError("ambiguous mention") } catch { checks += 1 }
    expect(office.plan("＠小陈：" + query) == .dispatch([Assignment(role: designer, instruction: query)]), "manual recipient overrides inferred topic")
    expect(office.plan("请做机械设计") == .dispatch([Assignment(role: designer, instruction: "请做机械设计")]), "design task still goes to designer")
    expect(office.plan("校对图纸") == .dispatch([Assignment(role: designer, instruction: "校对图纸")]), "responsibility matches without keywords")
    let firstQuestion = office.submit("@HR-大黄 你知道你的工作内容吗？")[0]
    office.finish(firstQuestion, summary: "招聘", thread: UUID())
    expect(office.plan("展开说") == .dispatch([Assignment(role: hr, instruction: "展开说")]), "follow-up keeps previous conversation")
    expect(office.plan("然后呢") == .dispatch([Assignment(role: hr, instruction: "然后呢")]), "follow-up keeps full wording")
    let selector = SecretaryRouter(roster: office.employees, secretary: office.secretary)
    expect(selector.replacingRecipient(in: "@钟大屁 " + query, with: hr) == "@HR-大黄 " + query, "replace secretary with employee")
    expect(selector.replacingRecipient(in: "@HR", with: hr) == "@HR-大黄 ", "complete partial mention")
    expect(selector.replacingRecipient(in: "＠小陈：" + query, with: nil) == query, "switch back to auto without losing draft")
    var resting = EmployeeForm(role: hr, state: office.roles[hr]!)
    resting.cached = true
    try office.upsert(resting)
    guard case .recall(let who) = office.preview(query), who == hr else { fatalError("missing recall hint") }
    expect(office.submit(query).isEmpty && office.roles[designer]?.current == nil, "cached HR never silently reroutes to designer")
    let eventCount = office.events.count
    expect(office.submit("校对图纸",to:hr).isEmpty && office.events.count == eventCount, "cached direct recipient cannot fall back")
    resting.cached = false
    try office.upsert(resting)
    expect(office.plan(query) == hiringPlan, "recall restores HR routing")
    var another = EmployeeForm()
    another.directory = temp.path
    another.name = "招聘小助手"
    another.job = "人力资源"
    try office.upsert(another)
    expect(office.plan(query) == hiringPlan, "two recruiters: the one the user is talking to")
    do {
        var fresh = office
        fresh.submit("@小陈 校对图纸")
        guard case .clarify(let who) = fresh.plan(query), who.contains("HR-大黄"), who.contains("招聘小助手") else { fatalError("two recruiters must clarify") }
        checks += 1
    }
    expect(archive.projects.roles.isEmpty, "no demo employees in live roster")
    func hire(_ sample: Role, in team: inout Workspace) throws -> Role {
        var form = EmployeeForm()
        form.name = sample.title
        form.job = sample.responsibility
        form.words = sample.keywords.joined(separator:",")
        form.avatar = sample.index
        return try team.upsert(form)
    }
    let vision = try hire(.xdec, in: &archive.projects)
    let station = try hire(.workstation, in: &archive.projects)
    let robot = try hire(.robot, in: &archive.projects)
    let trainer = try hire(.pi, in: &archive.projects)
    expect(archive.projects.artifacts.isEmpty, "no live fixture results")
    expect(archive.projects.bind(vision, to: temp.path), "bind project")
    expect(archive.projects.submit("跑回归；查训练指标").isEmpty, "one missing binding prevents all dispatch")
    let job = archive.projects.submit("@X-Dec probe-only")[0]
    let source = UUID()
    let record: [String:Any] = ["id":source.uuidString, "source":"vscode", "cwd":temp.path, "name":"工作台"]
    let entry = HistoryThread(record: record)!
    expect(HistoryThread(record: ["source":["subagent":"test"],"cwd":temp.path,"id":source.uuidString]) == nil, "hide subagents")
    expect(!archive.projects.link(entry, to: vision), "busy role protected")
    expect(archive.projects.link(entry, to: station), "link workspace")
    expect(archive.projects.roles[station]?.needsFork == true, "cannot resume external original")
    expect(archive.projects.roles[station]?.directory == temp.path, "exact cwd")
    archive.projects.bind(robot, to: "/another")
    expect(!archive.projects.link(entry, to: robot), "reject cross-project history")
    expect(archive.projects.link(entry, to: robot, directoryChoice: .keepProject), "confirmed cross-project context link")
    expect(archive.projects.roles[robot]?.directory == "/another" && archive.projects.roles[robot]?.needsFork == true, "keep employee execution root")
    expect(!archive.projects.link(entry, to: vision, directoryChoice: .useSource), "consent cannot bypass busy guard")
    let linkedState = archive.projects.roles[robot]!
    let info = try ProjectContext(state: linkedState, source: entry)
    expect(info.description.contains("/another") && info.description.contains(temp.path), "both directories visible")
    expect((try? ProjectContext(state: linkedState, source: nil)) == nil, "missing source blocks dispatch")
    let unrelated = HistoryThread(record:["id":UUID().uuidString, "cwd":temp.path,"source":"cli"])!
    expect((try? ProjectContext(state: linkedState, source: unrelated)) == nil, "reject unrelated open tab")
    expect(archive.projects.link(entry, to: robot, directoryChoice: .useSource), "adopt source directory")
    expect(archive.projects.roles[robot]?.directory == temp.path && archive.projects.roles[robot]?.linkedSource == source, "directory and context adopted together")
    archive.projects.configure(robot, engine: .cursor)
    expect(!archive.projects.link(entry, to: robot, directoryChoice: .keepProject), "never link Codex context to Cursor")
    archive.selectedHistory = source
    let page = try HistoryPage(result:["data":[["items":[["type":"agentMessage","id":"a","text":"ok"],["type":"reasoning","id":"b","text":"ignore"]]],["items":[["type":"userMessage","id":"u","content":[["type":"text","text":"hi"]]]]]],"nextCursor":"more"])
    expect(page.messages.map(\.text) == ["hi","ok"] && page.next == "more", "visible messages only, chronological order")
    expect(!archive.projects.bind(vision, to: "/"), "no rebinding during a task")
    archive.projects.configure(vision, engine: .cursor)
    expect(archive.projects.roles[vision]?.engine == .codex, "no engine switch during a task")
    // CLI doubles must never discover the owner's SSH grant or change live Cursor settings.
    let offlineHelper = temp.appendingPathComponent("no-installed-member-tools")
    let client = AgentClient(engine: .codex, executable: URL(fileURLWithPath: args[0]).standardizedFileURL,
                             memoryProgram: offlineHelper, memoryHome: temp)
    do {
        let folder = temp.appendingPathComponent("word")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func wordFile(_ body: String) throws -> URL {
            let xml = """
            <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
            <w:body>\(body)</w:body></w:document>
            """
            try xml.write(to: folder.appendingPathComponent("document.xml"), atomically: true, encoding: .utf8)
            try "附件外的文字".write(to: folder.appendingPathComponent("comments.xml"), atomically: true, encoding: .utf8)
            let target = temp.appendingPathComponent("工作说明.DOCX")
            let zip = Process()
            zip.currentDirectoryURL = temp
            zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
            zip.arguments = ["-q", target.path, "word/document.xml", "word/comments.xml"]
            try zip.run()
            zip.waitUntilExit()
            precondition(zip.terminationStatus == 0)
            return target
        }
        let document = try ChatFile(url: wordFile("""
            <w:p><w:r><w:t>岗位</w:t></w:r><w:r><w:t>说明</w:t></w:r></w:p>
            <w:del><w:r><w:t>已删除字段</w:t></w:r></w:del>
            <w:tbl><w:tr><w:tc><w:p><w:r><w:t>设备验收</w:t></w:r></w:p></w:tc>
            <w:tc><w:p><w:r><w:t>A&amp;B</w:t><w:br/><w:t>第二行</w:t></w:r></w:p></w:tc></w:tr></w:tbl>
            """))
        let task = Assignment(role: station, instruction: "probe-only docx-probe", attachments: [document.ref])
        let result = try await client.run(task, directory: temp.path, thread: nil, files: [document])
        expect(result.text == "verified" && !document.ref.image, "Word text, cell boundaries and Unicode reach employee")
        for body in ["<w:p/>", "<w:p>", "<w:p><w:r><w:t>" + String(repeating: "a", count: 131073) + "</w:t></w:r></w:p>"] {
            let url = try wordFile(body)
            expect((try? ChatFile(url: url)) == nil, "reject empty, invalid or oversized Word text")
        }
        expect((try? ChatFile(name: "bad.docx", data: Data("not a Word file".utf8))) == nil, "reject disguised text")
    }
    do {
        _ = try await client.run(sendOne.assignment, directory:temp.path, thread:nil)
        fatalError("missing attachment silently ignored")
    } catch is ClientError { checks += 1 }
    let reply = try await client.run(job.assignment, directory: temp.path, thread: nil)
    let otherRoot = temp.appendingPathComponent("employee project")
    try FileManager.default.createDirectory(at: otherRoot, withIntermediateDirectories: false)
    expect(ProjectContext.directoryWarning(otherRoot.path) != nil, "empty project warning")
    expect(ProjectContext.directoryWarning(temp.path) == nil, "populated project directory")
    expect(ProjectContext.directoryWarning(otherRoot.appendingPathComponent("missing").path) != nil, "missing project warning")
    let branch = try await client.run(Assignment(role:station, instruction:"probe-only branch-probe"), directory:otherRoot.path, thread:nil, source:entry)
    expect(branch.thread != source, "fork returns separate id")
    let baseline: [String:Any] = ["id":"old","status":"completed","items":[]]
    let advanced: [String:Any] = ["id":"new","status":"completed","items":[
        ["type":"userMessage","id":"u","content":[["type":"text","text":"sync-new-question"]]],
        ["type":"agentMessage","id":"p","phase":"commentary","text":"hidden-data"],
        ["type":"hookPrompt","id":"h","text":"hidden-data"],
        ["type":"agentMessage","id":"a","phase":"final_answer","text":"sync-new-answer"]]]
    let syncRows: [[String:Any]] = [["id":"busy","status":"interrupted","items":[]],advanced,advanced,baseline]
    let delta = try CodexDelta(source:source,branch:branch.thread,checkpoint:nil,inherited:["old"],newestFirst:syncRows)
    expect(delta.messages.map(\.text) == ["sync-new-question","sync-new-answer"] && delta.unfinished, "exclude progress, hooks, duplicates and ongoing turns")
    let repeated = try CodexDelta(source:source,branch:branch.thread,checkpoint:delta.through,inherited:[],newestFirst:syncRows)
    expect(repeated.messages.isEmpty && repeated.through == "new", "checkpoint prevents reimport")
    expect((try? CodexDelta(source:source,branch:branch.thread,checkpoint:"reverted",inherited:["old"],newestFirst:syncRows)) == nil, "reverted source stops send")
    let syncJob = Assignment(role:station,instruction:"probe-only sync-probe")
    let syncReply = try await client.run(syncJob,directory:otherRoot.path,thread:branch.thread,source:entry,sync:delta)
    expect(syncReply.thread == branch.thread, "prompt delivered to the same branch")
    do {
        _ = try await client.run(syncJob,directory:otherRoot.path,thread:UUID(),source:entry,sync:delta)
        fatalError("sync must match branch")
    } catch is ClientError { checks += 1 }
    let linkedFollow = try await client.run(Assignment(role:station, instruction:"probe-only linked-follow-up"), directory:otherRoot.path, thread:branch.thread, source:entry)
    expect(linkedFollow.thread == branch.thread, "linked resume includes both identities and the project path")
    let editJob = Assignment(role:station, instruction:"probe-only linked-follow-up write-probe")
    let writeReply = try await client.run(editJob, directory:otherRoot.path, thread:branch.thread, source:entry, access:.workspaceWrite)
    expect(writeReply.thread == branch.thread, "write resume preserves linked session")
    do {
        _ = try await client.run(editJob, directory:"/", thread:branch.thread, access:.workspaceWrite)
        fatalError("root write accepted")
    } catch is ClientError { checks += 1 }
    do {
        let same = HistoryThread(record: ["source":"cli","cwd":temp.path,"id":branch.thread.uuidString])!
        _ = try await client.run(job.assignment, directory:temp.path, thread:nil, source:same)
        fatalError("must not accept original thread as branch")
    } catch is ClientError { checks += 1 }
    expect(reply.text == "verified", "Codex adapter")
    archive.projects.finish(job, summary: reply.text, thread: reply.thread)
    let follow = try await client.run(Assignment(role: vision, instruction: "probe-only follow-up"), directory: temp.path, thread: reply.thread)
    expect(follow.thread == reply.thread, "resume specific thread")
    // What a member does while it works reaches whoever watches, one short line per step.
    final class Heard: @unchecked Sendable {
        private let lock = NSLock()
        private var steps: [AgentStep] = []
        func add(_ found: [AgentStep]) { lock.withLock { steps += found } }
        func take() -> [AgentStep] { lock.withLock { defer { steps = [] }; return steps } }
    }
    let heard = Heard()
    _ = try await client.run(Assignment(role: vision, instruction: "probe-only follow-up"), directory: temp.path, thread: reply.thread, progress: heard.add)
    expect(heard.take() == [AgentStep(.run, "swift build")], "Codex shows the command without its shell, and not the final answer twice")
    let cursor = AgentClient(engine: .cursor, executable: URL(fileURLWithPath: args[0]).standardizedFileURL,
                             memoryProgram: offlineHelper, memoryHome: temp)
    // Cursor resumes read-only through a copy of the chat, and writes only into a chat last run in Agent mode.
    func cursorChat(_ id: UUID) throws {
        try FileManager.default.createDirectory(at: CursorChats.root.appendingPathComponent("project/\(id.uuidString.lowercased())"), withIntermediateDirectories: true)
    }
    try cursorChat(reply.thread)
    let answer = try await cursor.run(job.assignment, directory: temp.path, thread: reply.thread, progress: heard.add)
    expect(answer.text == "verified", "Cursor adapter")
    expect(heard.take() == [AgentStep(.read, "note.txt"), AgentStep(.say, "verified")], "Cursor shows each tool call once, with the path inside the project")
    func mockClient(_ engine: Engine) -> AgentClient {
        AgentClient.$offlineFixture.withValue(true) {
            AgentClient(engine: engine, executable: URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL)
        }
    }
    let claude = mockClient(.claude)
    do {
        _ = try await AgentClient(engine: .claude, executable: URL(fileURLWithPath: "/usr/bin/false"))
            .run(job.assignment, directory: temp.path, thread: nil)
        fatalError("Claude accepted an unverified executable")
    } catch let error as ClientError { expect(error.localizedDescription.contains("已验证的 Cage"), "reject host CLI") }
    let freshClaude = try await claude.run(job.assignment, directory:temp.path, thread:nil, progress: heard.add)
    expect(heard.take() == [AgentStep(.draft, ""), AgentStep(.draft, "\n\n"), AgentStep(.draft, "先找 "), AgentStep(.draft, "**TODO**"),
                            AgentStep(.say, "先找 TODO，〔密码已隐去〕"), AgentStep(.search, "TODO")],
           "Claude Code streams its own reply text, then shows what it says and searches, without the password")
    let nextClaude = try await claude.run(editJob, directory:temp.path, thread:freshClaude.thread, access:.workspaceWrite)
    expect(freshClaude.text == "verified" && nextClaude.thread == freshClaude.thread, "Claude Code new and resume")
    do {
        _ = try await claude.run(job.assignment, directory:temp.path, thread:UUID())
        fatalError("Claude Code accepted an unrelated session")
    } catch { checks += 1 }
    expect(answer.thread == reply.thread && (try? FileManager.default.contentsOfDirectory(atPath: CursorChats.root.appendingPathComponent("project").path))?.count == 1,
           "a read-only Cursor turn keeps the member's chat and removes its copy")
    CursorChats.markAgent(reply.thread)
    let cursorEdit = try await cursor.run(editJob, directory:temp.path, thread:reply.thread, access:.workspaceWrite)
    expect(cursorEdit.thread == reply.thread, "Cursor write enables sandbox without bypass")
    do {
        _ = try await cursor.run(job.assignment, directory: temp.path, thread: UUID())
        fatalError("must reject cross-session output")
    } catch is ClientError { checks += 1 }
    do {
        _ = try await cursor.run(Assignment(role:vision,instruction:"trust-probe"), directory:temp.path, thread:nil)
        fatalError("untrusted folder accepted")
    } catch let error as ClientError { expect(error.localizedDescription.contains("连接设置") && !error.localizedDescription.contains("终端"), "explain Cursor workspace trust") }
    let hanging = Assignment(role: vision, instruction: "pause-probe")
    let task = Task { try await client.run(hanging, directory: temp.path, thread: nil) }
    try await Task.sleep(for: .milliseconds(200))
    task.cancel()
    do { _ = try await task.value; fatalError("must cancel") } catch is CancellationError { checks += 1 }
    do {
        _ = try await client.run(hanging, directory: temp.path, thread: nil, timeout: .milliseconds(200))
        fatalError("must timeout")
    } catch is Stalled { checks += 1 }
    let pending = archive.projects.submit("@X-Dec 继续")[0]
    _ = archive.projects.submit("@X-Dec 排队")
    try archive.save(to: path)
    let perms = try FileManager.default.attributesOfItem(atPath: path.path)[.posixPermissions] as? Int
    expect(perms == 0o600, "private file")
    var restored = try Archive.load(from: path)
    expect(restored.selectedHistory == source && restored.projects.roles[station]?.linkedSource == source, "restore linked history")
    let branchedJob = restored.projects.submit("@Workstation 查看项目入口")[0]
    restored.projects.finish(branchedJob, summary:"ok", thread:branch.thread)
    expect(restored.projects.roles[station]?.needsFork == false && restored.projects.roles[station]?.thread == branch.thread, "subsequent turns follow branch")
    var conversation = restored.projects
    let fullText = "招聘；probe-only linked-follow-up\n同时检查 test@example.com"
    let directTurn = conversation.submit(fullText,to:station)
    expect(directTurn.count == 1 && directTurn.first?.assignment.instruction == fullText, "no split or keyword routing in a selected conversation")
    let directContext = try ProjectContext(state:conversation.roles[station]!,source:entry)
    let directReply = try await client.run(directTurn[0].assignment,directory:directContext.directory,thread:directContext.thread,source:directContext.source)
    conversation.finish(directTurn[0],summary:directReply.text,thread:directReply.thread,sync:delta)
    expect(conversation.roles[station]?.syncedTurn == "new", "commit after successful reply")
    var syncArchive = Archive()
    syncArchive.projects = conversation
    let syncDB = try TeamDatabase(url:temp.appendingPathComponent("sync.sqlite3"))
    _ = try syncDB.load()
    try syncDB.save(syncArchive)
    let syncedState = try syncDB.load()
    expect(syncedState.projects.roles[station]?.syncedTurn == "new", "restore checkpoint after relaunch")
    expect(directReply.thread == branch.thread && conversation.roles[station]?.linkedSource == source, "filtered send resumes the group employee's branch, not the source")
    expect(conversation.groupEvents(for:station).last?.id == conversation.events.last?.id && conversation.groupEvents(for:.secretary).count == restored.projects.groupEvents(for:.secretary).count,"direct response visible in both views without a secretary dispatch")
    let backInGroup = conversation.submit("@Workstation probe-only linked-follow-up")[0]
    let resumedContext = try ProjectContext(state:conversation.roles[backInGroup.assignment.role]!,source:entry)
    let resumedReply = try await client.run(backInGroup.assignment,directory:resumedContext.directory,thread:resumedContext.thread,source:resumedContext.source)
    expect(resumedReply.thread == directReply.thread, "return to group uses the same ID")
    conversation.stop(backInGroup,reason:"cancelled")
    expect(conversation.roles[station]?.syncedTurn == "new", "cancel cannot advance checkpoint")
    conversation.configure(station,engine:.codex,reset:true)
    expect(conversation.roles[station]?.syncedTurn == nil, "reset invalidates checkpoint")
    restored.projects.configure(station, engine:.cursor)
    expect(restored.projects.roles[station]?.linkedSource == nil, "never send Codex history to Cursor")
    expect(restored.live && restored.projectDraft == "draft" && restored.demoDraft == "hidden-data", "restore independent drafts")
    expect(restored.projects.roles[vision]?.thread == reply.thread, "restore last known thread")
    expect(restored.projects.roles[vision]?.current == nil && restored.projects.roles[vision]?.pending.isEmpty == true, "never replay on launch")
    expect(restored.projects.roles[vision]?.retry == pending.assignment, "retry available")
    expect(restored.projects.artifacts.isEmpty && restored.projects.events.contains { if case .report(_,let text,nil) = $0.kind { return text.contains("verified") }; return false }, "restore chat without reports")
    expect(restored.projects.finish(pending, summary: "late") == nil && restored.projects.artifacts.isEmpty, "ignore stale callback")
    restored.projects.configure(vision, engine: .cursor)
    expect(restored.projects.roles[vision]?.thread == nil, "new engine never inherits session")
    try Data("bad".utf8).write(to: path)
    do { _ = try Archive.load(from: path); fatalError("must reject broken archive") } catch { checks += 1 }
    let dbURL = temp.appendingPathComponent("team.sqlite3")
    let db = try TeamDatabase(url:dbURL)
    var live = try db.load()
    expect(live.live && live.projects.active.isEmpty && live.demo.active.count == 12, "first launch without demo roster")
    var recruit = EmployeeForm()
    recruit.name = "小林"
    recruit.job = "分析日志"
    recruit.words = "日志, 部署，日志"
    recruit.directory = temp.path
    let lin = try live.projects.upsert(recruit)
    do {
        var team = live.projects
        var peer = EmployeeForm()
        peer.job = recruit.job
        peer.words = recruit.words
        peer.directory = recruit.directory
        peer.name = "小陈"
        _ = try team.upsert(peer)
        let id = UUID().uuidString
        let file = Artifact(id:id, role:lin, filename:"run-\(id.prefix(6).lowercased()).md",
                            title:"小林 · 任务回报", body:"Codex · \(temp.path)\n\n任务：nebulaomega\n\n" + legacyText)
        expect(file.isLegacyRunReport && !report.isLegacyRunReport, "recognize only generated legacy reports")
        let kind = GroupEvent.Kind.report(lin, snippet, file)
        let encoder = JSONEncoder()
        var json = try JSONSerialization.jsonObject(with: encoder.encode(team)) as! [String:Any]
        json["events"] = [["id":UUID().uuidString, "kind":try JSONSerialization.jsonObject(with:encoder.encode(kind))]]
        var loaded = try JSONDecoder().decode(Workspace.self, from:JSONSerialization.data(withJSONObject:json))
        loaded.recover()
        guard case .dispatch(let tasks) = loaded.plan("nebulaomega") else { fatalError("lost legacy routing topics") }
        expect(loaded.artifacts.isEmpty && tasks.map(\.role) == [lin], "recover routing from chat without the board copy")
        expect(file.fullReply(for:snippet) == legacyText, "retain full legacy reply without a board copy")
    }
    expect(live.projects.roles[lin]?.access == .workspaceWrite, "a member reads and writes in its project by default")
    expect(lin.keywords == ["日志","部署"], "keyword cleanup")
    let external = HistoryThread(record: ["id":source.uuidString,"source":"vscode","cwd":otherRoot.path])!
    expect(live.projects.link(external, to:lin, directoryChoice: .keepProject), "link source")
    let task1 = live.projects.submit("分析部署日志")[0]
    expect(task1.assignment.role.id == lin.id,"new keyword routing")
    var edit = EmployeeForm(role:lin, state:live.projects.roles[lin]!)
    edit.name = "Echo"
    edit.job = "审核质量"
    edit.words = "质量"
    edit.avatar = 5
    edit.access = .workspaceWrite
    do { _ = try live.projects.upsert(edit); fatalError("busy employee edited") } catch { checks += 1 }
    live.projects.finish(task1, summary:"ok", thread:branch.thread)
    let renamed = try live.projects.upsert(edit)
    expect(renamed.id == lin.id && live.projects.active.first?.title == "Echo", "stable identity")
    expect(live.projects.roles[renamed]?.thread == branch.thread && live.projects.groupEvents(for:renamed).last?.id == live.projects.events.last?.id, "retain history ownership")
    guard case .clarify = live.projects.plan("@小林 继续") else { fatalError("old name routed") }
    guard case .dispatch(let direct) = live.projects.plan("@echo 继续"), direct.first?.role.responsibility == "审核质量" else { fatalError("new profile missing") }
    checks += 2
    try db.save(live)
    let contender = try TeamDatabase(url: dbURL)
    let stale = try contender.load()
    edit = EmployeeForm(role:renamed,state:live.projects.roles[renamed]!)
    edit.cached = true
    try live.projects.upsert(edit)
    var other = EmployeeForm()
    other.name = "echo"
    other.job = "测试"
    do { _ = try live.projects.upsert(other); fatalError("cache duplicates") } catch { checks += 1 }
    other.name = "小王"
    other.directory = temp.path
    try live.projects.upsert(other)
    guard case .clarify = live.projects.plan("@Echo 继续"), case .clarify = live.projects.plan("质量检查") else { fatalError("cached staff was routed") }
    expect(live.projects.cached.count == 1 && live.projects.active.count == 1,"separate duty and bench")
    try db.save(live)
    do { try contender.save(stale); fatalError("stale writer not rejected") } catch { checks += 1 }
    let reader = try TeamDatabase(url: dbURL)
    var saved = try reader.load()
    expect(saved.projects.cached.first?.title == "Echo" && saved.projects.cached.first?.index == 5, "restart preserves cache and avatar")
    expect(saved.projects.roles[lin]?.access == .workspaceWrite && saved.projects.roles[saved.projects.active[0]]?.access == .workspaceWrite, "same directory: both members read and write after restart")
    var changed = saved.projects
    changed.configure(lin, engine: .cursor)
    expect(changed.roles[lin]?.access == .workspaceWrite, "changing tool in the same project keeps the grant")
    changed = saved.projects
    changed.bind(lin, to:otherRoot.path)
    expect(changed.roles[lin]?.access == .workspaceWrite, "a member reads and writes in the project it moved to")
    expect(saved.projects.roles[lin]?.linkedSource == source && saved.projects.roles[lin]?.thread == branch.thread, "both history IDs retained")
    expect(saved.projects.roles[lin]?.directory == temp.path, "cross-project source did not replace directory after restart")
    expect(saved.projects.roles[lin]?.history == live.projects.roles[lin]?.history && saved.projects.artifacts.isEmpty, "history survives without reports")
    var back = EmployeeForm(role:saved.projects.cached[0],state:saved.projects.roles[lin]!)
    back.cached = false
    try saved.projects.upsert(back)
    let again = saved.projects.submit("质量检查")
    expect(again.first?.assignment.role.id == lin.id,"restored receives work")
    try reader.save(saved)
    let recovery = try TeamDatabase(url: dbURL)
    let after = try recovery.load()
    expect(after.projects.roles[lin]?.current == nil && after.projects.roles[lin]?.retry?.role == lin,"no automatic replay")
    let permissions = try FileManager.default.attributesOfItem(atPath: dbURL.path)[.posixPermissions] as? Int
    expect(permissions == 0o600, "private SQLite")
    let snapshot = temp.appendingPathComponent("snapshot.sqlite3")
    try recovery.backup(to:snapshot)
    let legacyCopy = temp.appendingPathComponent("claude-migration.sqlite3")
    try recovery.backup(to:legacyCopy)
    var legacyHandle: OpaquePointer?
    guard sqlite3_open(legacyCopy.path, &legacyHandle) == SQLITE_OK,
          sqlite3_exec(legacyHandle, "PRAGMA user_version=1", nil, nil, nil) == SQLITE_OK else { fatalError("migration fixture") }
    sqlite3_close(legacyHandle)
    let upgradedDB = try TeamDatabase(url:legacyCopy)
    var upgradedTeam = try upgradedDB.load()
    expect(upgradedTeam.projects.roles[lin]?.thread == branch.thread && upgradedTeam.projects.events.count == after.projects.events.count, "migration preserves team history")
    var versionHandle: OpaquePointer?, versionStatement: OpaquePointer?
    guard sqlite3_open(legacyCopy.path, &versionHandle) == SQLITE_OK,
          sqlite3_prepare_v2(versionHandle, "PRAGMA user_version", -1, &versionStatement, nil) == SQLITE_OK,
          sqlite3_step(versionStatement) == SQLITE_ROW else { fatalError("version fixture") }
    let upgradedVersion = sqlite3_column_int(versionStatement, 0)
    sqlite3_finalize(versionStatement)
    expect(upgradedVersion == 6, "an opened team is stamped with the current schema version, so older builds refuse it")
    guard sqlite3_exec(versionHandle, "PRAGMA user_version=7", nil, nil, nil) == SQLITE_OK else { fatalError("version fixture") }
    sqlite3_close(versionHandle)
    expect((try? TeamDatabase(url:legacyCopy)) == nil, "a newer schema is refused instead of rewritten")
    guard sqlite3_open(legacyCopy.path, &versionHandle) == SQLITE_OK,
          sqlite3_exec(versionHandle, "PRAGMA user_version=6", nil, nil, nil) == SQLITE_OK else { fatalError("version fixture") }
    sqlite3_close(versionHandle)
    let linAccess = upgradedTeam.projects.roles[lin]?.access
    upgradedTeam.projects.configure(lin, engine:.claude)
    try upgradedDB.save(upgradedTeam)
    let claudeRow = try TeamDatabase(url:legacyCopy).load().projects.roles[lin]
    expect(claudeRow?.engine == .claude && claudeRow?.access == linAccess && claudeRow?.thread == nil && claudeRow?.linkedSource == nil, "Claude stored without previous engine context, same-project grant kept")
    let snapshotDB = try TeamDatabase(url:snapshot)
    let snapshotData = try snapshotDB.load()
    expect(snapshotData.projects.events.count == after.projects.events.count && snapshotData.projects.artifacts == after.projects.artifacts, "backup restored history and reports")
    expect(snapshotData.projects.roles[lin]?.thread == branch.thread && snapshotData.projects.active.count == 2, "backup restored employee bindings")
    var avatarState = snapshotData
    var costume = EmployeeForm(role: avatarState.projects.active.first { $0 == lin }!, state: avatarState.projects.roles[lin]!)
    costume.avatar = 99
    do { _ = try avatarState.projects.upsert(costume); fatalError("unknown avatar accepted") } catch { checks += 1 }
    costume.avatar = EmployeeAvatar.gengar
    costume.cached = true
    try avatarState.projects.upsert(costume)
    try snapshotDB.save(avatarState)
    let avatarDB = try TeamDatabase(url: snapshot)
    var bench = try avatarDB.load()
    expect(bench.projects.cached.first?.index == EmployeeAvatar.gengar, "Gengar survives restart in cache")
    expect(bench.projects.roles[lin]?.thread == branch.thread, "avatar edit preserves conversation")
    var revert = EmployeeForm(role: bench.projects.cached[0], state: bench.projects.roles[lin]!)
    revert.avatar = EmployeeAvatar.chikorita
    try bench.projects.upsert(revert)
    try avatarDB.save(bench)
    bench = try avatarDB.load()
    expect(bench.projects.cached.first?.index == EmployeeAvatar.chikorita && bench.projects.roles[lin]?.access == .workspaceWrite, "Chikorita persists independently of access")
    expect(EmployeeAvatar.pokemon.map(\.id) == Array(12...18), "seven stable avatar IDs after robots")
    for avatar in EmployeeAvatar.pokemon where avatar.id >= 14 {
        revert.avatar = avatar.id
        try bench.projects.upsert(revert)
        try avatarDB.save(bench)
        let reopened = try TeamDatabase(url:snapshot).load()
        expect(reopened.projects.cached.first(where:{ $0 == lin })?.index == avatar.id, "persist \(avatar.asset) across reopen")
        expect(reopened.projects.roles[lin]?.thread == branch.thread && reopened.projects.roles[lin]?.access == .workspaceWrite, "preserve conversation and permissions")
    }
    revert.avatar = 5
    revert.access = .readOnly
    revert.cached = false
    try bench.projects.upsert(revert)
    try avatarDB.save(bench)
    let returned = try TeamDatabase(url: snapshot).load()
    expect(returned.projects.active.first(where: { $0 == lin })?.index == 5, "robot reselected after Gengar")
    expect(returned.projects.roles[lin]?.access == .readOnly && returned.projects.roles[lin]?.thread == branch.thread, "revoke persisted without resetting thread")
    do { try recovery.backup(to:snapshot); fatalError("backup overwritten") } catch { checks += 1 }
    let legacy = temp.appendingPathComponent("legacy.json")
    var seed = Archive()
    seed.projectDraft = "draft"
    seed.selectedHistory = source
    seed.live = true
    var root = try JSONSerialization.jsonObject(with:JSONEncoder().encode(seed)) as! [String:Any]
    var projects = root["projects"] as! [String:Any]
    var slots: [Any] = []
    for item in Role.allCases {
        var r: [String:Any] = ["engine":"Codex","history":[],"pending":[]]
        if item == .xdec { r["directory"] = temp.path; r["thread"] = branch.thread.uuidString }
        slots += [item.id,r]
    }
    projects["roles"] = slots
    root["projects"] = projects
    let original = try JSONSerialization.data(withJSONObject:root)
    try original.write(to:legacy)
    let migration = try TeamDatabase(url:temp.appendingPathComponent("upgraded.sqlite3"))
    let upgraded = try migration.load(legacy:legacy)
    expect(upgraded.projects.active.isEmpty && upgraded.projects.cached == [.xdec], "only used legacy slots retained in cache")
    expect(upgraded.selectedHistory == source && upgraded.projectDraft == "draft" && upgraded.projects.roles[.xdec]?.thread == branch.thread,"legacy migration")
    let preserved = try Data(contentsOf:legacy)
    expect(preserved == original, "legacy file untouched")

    // Shared project memory across all three tools, through the real client and database.
    let cli = URL(fileURLWithPath: args[0]).standardizedFileURL
    let sharedRoot = temp.appendingPathComponent("shared")
    let foreignRoot = temp.appendingPathComponent("foreign")
    for dir in [sharedRoot,foreignRoot] { try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false) }
    let teamURL = temp.appendingPathComponent("memory.sqlite3")
    let teamDB = try TeamDatabase(url:teamURL)
    var team = try teamDB.load()
    @MainActor func member(_ name: String, _ engine: Engine, _ root: URL) throws -> Role {
        var form = EmployeeForm()
        form.name = name
        form.job = "开发"
        form.directory = root.path
        form.engine = engine
        return try team.projects.upsert(form)
    }
    @MainActor func perform(_ role: Role, _ text: String, thread: UUID? = nil) async throws {
        let run = team.projects.submit(text,to:role)[0]
        let state = team.projects.roles[role]!
        let brief = team.projects.memoryBrief(for:role)
        let reply = try await mockClient(state.engine)
            .run(run.assignment,directory:state.directory!,thread:state.thread ?? thread,memory:brief)
        team.projects.finish(run,summary:reply.text,thread:reply.thread,memory:brief,started:Date(),files:["a.swift"])
    }
    let coder = try member("码农",.codex,sharedRoot)
    let writerRole = try member("文案",.claude,sharedRoot)
    let reviewer = try member("审查",.cursor,sharedRoot)
    let outsider = try member("外部",.claude,foreignRoot)
    try await perform(coder,"probe-only note-blue no-blue")
    guard case .report(_,let shown,_)? = team.projects.events.last?.kind else { fatalError("missing reply") }
    expect(shown == "方案已定。", "memory block hidden from the chat")
    expect(team.projects.memories.map(\.text) == ["采用蓝色方案"] && team.projects.memories[0].kind == .decision && team.projects.memories[0].engine == .codex, "Codex note stored with its source")
    try await perform(writerRole,"probe-only needs-blue note-button")
    try await perform(reviewer,"probe-only needs-blue needs-claude-note",thread:UUID(uuidString:"ad258ad6-0e91-4155-92b8-c0daa7463cb6"))
    expect(team.projects.memories.count == 4 && team.projects.memories.last?.engine == .cursor, "Cursor received both tools; unformatted reply leaves a progress note")
    try await perform(writerRole,"probe-only no-blue")
    try await perform(coder,"probe-only no-blue needs-claude-note")
    try await perform(outsider,"probe-only no-blue")
    expect(team.projects.memories(in:foreignRoot.path).count == 1 && team.projects.memories(in:foreignRoot.path)[0].employee == "外部", "memories stay inside their project")
    expect(team.projects.runs.map(\.engine) == [.codex,.claude,.cursor,.claude,.codex,.claude] && team.projects.runs.allSatisfy { $0.outcome == .completed && $0.files == ["a.swift"] }, "each run records tool and files")
    let unread = team.projects.memoryBrief(for:coder)!
    let stopped = team.projects.submit("会失败的任务",to:coder)[0]
    team.projects.stop(stopped,reason:"失败")
    expect(team.projects.runs.last?.outcome == .stopped && team.projects.memoryBrief(for:coder)!.items == unread.items, "failure neither writes memory nor marks it read")

    // Switching tools parks the conversation; switching back resumes it without the write grant.
    let codexThread = team.projects.roles[coder]?.thread
    var grant = EmployeeForm(role:coder,state:team.projects.roles[coder]!)
    grant.access = .workspaceWrite
    try team.projects.upsert(grant)
    team.projects.configure(coder,engine:.claude)
    expect(team.projects.roles[coder]?.thread == nil && team.projects.roles[coder]?.hasSession(with:.codex,directory:sharedRoot.path) == true, "new tool starts fresh, old session parked")
    expect(team.projects.memoryBrief(for:coder)?.items.contains { $0.text == "采用蓝色方案" } == true, "new tool is handed the project memory")
    try teamDB.save(team)
    team = try TeamDatabase(url:teamURL).load()
    let reopenedMemory = try TeamDatabase(url:teamURL)
    team = try reopenedMemory.load()
    expect(team.projects.memories.count == 7 && team.projects.runs.count == 7 && team.projects.runs[0].files == ["a.swift"], "memory and runs survive restart")
    team.projects.configure(coder,engine:.codex)
    expect(codexThread != nil && team.projects.roles[coder]?.thread == codexThread && team.projects.roles[coder]?.access == .workspaceWrite, "previous tool resumes after restart, grant kept")
    expect(team.projects.memoryBrief(for:coder)!.items.map(\.seq) == unread.items.map(\.seq), "read marker resumes with the thread")
    team.projects.bind(coder,to:foreignRoot.path)
    expect(team.projects.roles[coder]?.thread == nil, "another project never inherits the session")
    team.projects.bind(coder,to:sharedRoot.path)
    expect(team.projects.roles[coder]?.thread == codexThread, "project switch is reversible")
    team.projects.configure(coder,engine:.codex,reset:true)
    team.projects.configure(coder,engine:.cursor)
    team.projects.configure(coder,engine:.codex)
    expect(team.projects.roles[coder]?.thread == nil, "explicit reset is final")
    team.projects.forget(team.projects.memories[0])
    try reopenedMemory.save(team)
    team = try TeamDatabase(url:teamURL).load()
    expect(team.projects.memoryBrief(for:coder)?.items.contains { $0.text == "采用蓝色方案" } == false && team.projects.memories.count == 7, "removed memory is never sent again")

    // A linked Codex source and its checkpoint return together.
    var linkedTeam = syncedState.projects
    let linkedThread = linkedTeam.roles[station]?.thread
    linkedTeam.configure(station,engine:.claude)
    expect(linkedTeam.roles[station]?.linkedSource == nil, "Codex source hidden from other tools")
    linkedTeam.configure(station,engine:.codex)
    expect(linkedTeam.roles[station]?.linkedSource == source && linkedTeam.roles[station]?.thread == linkedThread && linkedTeam.roles[station]?.syncedTurn == "new", "linked session restored with checkpoint")

    @MainActor func notes(_ reply: String) -> (String,[String]) {
        var office = team.projects
        let count = office.memories.count
        let run = office.submit("整理",to:reviewer)[0]
        office.finish(run,summary:reply,thread:UUID())
        guard case .report(_,let text,_)? = office.events.last?.kind else { fatalError("missing report") }
        return (text,office.memories.dropFirst(count).map { $0.kind.rawValue + $0.text })
    }
    let block = "```myteam-memory\n"
    expect(notes("好\n\(block)无\n```") == ("好",[]), "explicitly nothing to keep")
    expect(notes("好\n\(block)密码：hunter2222\n约定：token=abcdef123\n约定：两空格缩进\n其他：忽略\n```") == ("好",["约定两空格缩进"]), "drop credentials and unknown kinds")
    let quoted = "格式如下\n\(block)进度：示例\n```\n以上是说明"
    expect(notes(quoted).0 == quoted, "an example inside the reply stays visible")
    expect(notes("\(block)进度：只有记录\n```").1 == ["进度只有记录"], "reply with only a block")
    var crowded = team.projects
    for i in 0..<120 {
        let run = crowded.submit("任务",to:outsider)[0]
        crowded.finish(run,summary:"好\n\(block)约定：\(i)\(String(repeating:"长",count:150))\n进度：第\(i)步\n```",thread:UUID())
    }
    crowded.configure(outsider,engine:.claude,reset:true)
    let budget = crowded.memoryBrief(for:outsider)!
    expect(budget.omitted > 0 && budget.items.contains { $0.text == "第119步" } && budget.items.reduce(0) { $0 + $1.text.utf8.count } <= 12_000, "bounded brief keeps recent progress")

    // Quota detection must never fire on other failures.
    for engine in Engine.allCases {
        do {
            _ = try await mockClient(engine).run(Assignment(role:vision,instruction:"quota-probe"),directory:temp.path,thread:nil)
            fatalError("quota ignored")
        } catch let quota as QuotaExhausted {
            expect(quota.engine == engine && (quota.resets != nil) == (engine == .claude), "\(engine.rawValue) quota recognised")
        }
    }
    for task in ["talk-probe","trust-probe"] {
        do {
            _ = try await client.run(Assignment(role:vision,instruction:task),directory:temp.path,thread:nil)
            fatalError("expected failure")
        } catch { expect(!(error is QuotaExhausted), "\(task) is not a quota failure") }
    }

    // One member, one conversation, interchangeable tools.
    let relayURL = temp.appendingPathComponent("relay.sqlite3")
    let relayDB = try TeamDatabase(url:relayURL)
    var relay = try relayDB.load()
    var relayForm = EmployeeForm()
    relayForm.name = "阿墨"
    relayForm.job = "开发"
    relayForm.directory = sharedRoot.path
    relayForm.access = .workspaceWrite
    relayForm.backups = [BackupEngine(engine:.claude,write:true),BackupEngine(engine:.cursor)]
    let dev = try relay.projects.upsert(relayForm)
    expect(relay.projects.lineup(for:Assignment(role:dev,instruction:"改")) == [.codex,.claude,.cursor], "every stand-in takes over write tasks with the member's own access")
    expect(relay.projects.handoff(for:dev) == nil, "nothing to hand over at first")
    let codexSession = UUID(), claudeSession = UUID()
    let one = relay.projects.submit("做登录页",to:dev)[0]
    relay.projects.finish(one,summary:"登录页用邮箱验证码",thread:codexSession)
    expect(relay.projects.handoff(for:dev) == nil, "the same session needs no handoff")
    let two = relay.projects.submit("加上找回密码",to:dev)[0]
    relay.projects.handOver(two,from:.codex,to:.claude,started:Date(),files:["Login.swift"])
    expect(relay.projects.roles[dev]?.current?.id == two.id, "the task survives the change of tool")
    let relayed = relay.projects.handoff(for:dev,on:.claude,continuing:two.assignment)!
    let relayText = String(describing:relayed)
    expect(relayed.count == 2 && relayText.contains("登录页用邮箱验证码") && relayText.contains("Login.swift"), "conversation, interrupted task and touched files are handed over")
    _ = relay.projects.submit("@阿墨 再排一个")
    let queued = relay.projects.finish(two,summary:"找回密码已加",on:.claude,thread:claudeSession,files:["Reset.swift"])
    let home = relay.projects.roles[dev]!
    expect(home.engine == .codex && home.thread == codexSession && home.access == .workspaceWrite, "preferred tool, session and grant untouched")
    expect(home.seat(on:.claude).thread == claudeSession && queued != nil, "stand-in keeps its own session and the queue goes on")
    expect(relay.projects.runs.map(\.engine) == [.codex,.codex,.claude] && relay.projects.runs.map(\.outcome) == [.completed,.stopped,.completed], "both attempts recorded")
    let comeback = relay.projects.handoff(for:dev)!
    expect(comeback.count == 2 && String(describing:comeback).contains("找回密码已加") && !String(describing:comeback).contains("登录页用邮箱验证码"), "returning tool only receives what it missed")
    try relayDB.save(relay)
    var relayAgain = try TeamDatabase(url:relayURL).load()
    expect(relayAgain.projects.roles[dev]?.backups == relayForm.backups && relayAgain.projects.roles[dev]?.seat(on:.claude).thread == claudeSession, "backup order and consent survive restart")
    expect(relayAgain.projects.handoff(for:dev)?.count == 3, "handoff survives restart, including the interrupted task")
    var untouched = relayAgain.projects
    untouched.configure(dev,engine:.codex,reset:true)
    expect(untouched.handoff(for:dev) == nil && untouched.seat(dev,.claude)?.thread == nil, "a new session starts clean for every tool")
    untouched = relayAgain.projects
    untouched.bind(dev,to:foreignRoot.path)
    expect(untouched.roles[dev]?.backups.map(\.engine) == [.claude,.cursor] && untouched.handoff(for:dev) == nil, "another project: the stand-ins come along, the conversation does not")
    // Conversations from versions without run links still reach a new tool.
    var olderChat = syncedState.projects
    olderChat.configure(station,engine:.claude)
    expect((olderChat.handoff(for:station)?.count ?? 0) > 0, "older conversation handed over")

    // Questions for the user.
    let askReply = "先做了草稿。\n\n```myteam-ask\n问题：登录用短信还是邮箱？\n选项：短信，每条收费\n- 选项：邮箱，免费\n```\n```myteam-memory\n进度：草稿完成\n```"
    let three = relayAgain.projects.submit("继续登录",to:dev)[0]
    relayAgain.projects.finish(three,summary:askReply,thread:codexSession)
    let asked = relayAgain.projects.openDecisions
    expect(asked.count == 1 && asked[0].question == "登录用短信还是邮箱？" && asked[0].options == ["短信，每条收费","邮箱，免费"], "question and options extracted")
    guard case .report(_,let askShown,_)? = relayAgain.projects.events.last?.kind else { fatalError("missing question") }
    expect(askShown == "先做了草稿。\n\n**等你决定：** 登录用短信还是邮箱？" && relayAgain.projects.memories.last?.text == "草稿完成", "chat shows the question without raw blocks")
    let relayDB2 = try TeamDatabase(url:relayURL)
    _ = try relayDB2.load()
    try relayDB2.save(relayAgain)
    var decided = try TeamDatabase(url:relayURL).load().projects
    expect(decided.openDecisions == asked || decided.openDecisions.map(\.id) == asked.map(\.id), "open question survives restart")
    let answered = try decided.answer(decided.openDecisions[0],with:"邮箱，免费")
    expect(answered.count == 1 && answered[0].assignment.role == dev && answered[0].assignment.instruction.contains("邮箱，免费") && decided.openDecisions.isEmpty, "answer resumes the same member")
    do { _ = try decided.answer(asked[0],with:"短信"); fatalError("answered twice") } catch { checks += 1 }
    var ignored = try TeamDatabase(url:relayURL).load().projects
    ignored.dismiss(ignored.openDecisions[0])
    expect(ignored.openDecisions.isEmpty && ignored.roles[dev]?.current == nil, "dismissing sends nothing")

    let repo = temp.appendingPathComponent("repo 项目")
    try FileManager.default.createDirectory(at:repo.appendingPathComponent("子目录"),withIntermediateDirectories:true)
    let plainFolder = await FileSnapshot.capture(sharedRoot.path)
    expect(plainFolder == nil, "no Git, no guess")
    let initialize = Process()
    initialize.executableURL = URL(fileURLWithPath:"/usr/bin/env")
    initialize.arguments = ["git","init","-q",repo.path]
    try initialize.run()
    initialize.waitUntilExit()
    try "old".write(to:repo.appendingPathComponent("旧 文件.txt"),atomically:true,encoding:.utf8)
    let beforeEdit = await FileSnapshot.capture(repo.path)!
    try "changed".write(to:repo.appendingPathComponent("子目录/新.txt"),atomically:true,encoding:.utf8)
    let afterEdit = await FileSnapshot.capture(repo.path)!
    expect(beforeEdit.changes(to:afterEdit) == ["子目录/新.txt"], "only files touched during the run")
    let nested = await FileSnapshot.capture(repo.appendingPathComponent("子目录").path)!
    try "again!".write(to:repo.appendingPathComponent("子目录/新.txt"),atomically:true,encoding:.utf8)
    let nestedAfter = await FileSnapshot.capture(repo.appendingPathComponent("子目录").path)!
    expect(nested.changes(to:nestedAfter) == ["新.txt"], "paths relative to the employee's folder")

    // HR writes a profile, the user approves it, and the member exists with everything set.
    let hireURL = temp.appendingPathComponent("hire.sqlite3")
    let hireRoot = temp.appendingPathComponent("hire")
    try FileManager.default.createDirectory(at:hireRoot,withIntermediateDirectories:true)
    var hiringState = Archive()
    hiringState.live = true
    var recruiterForm = EmployeeForm()
    (recruiterForm.name,recruiterForm.job,recruiterForm.directory) = ("HR-大黄","帮我招人",hireRoot.path)
    let recruiter = try hiringState.projects.upsert(recruiterForm)
    hiringState.projects.capabilities = try Capability.load(from:URL(fileURLWithPath:"Sources/MyteamApp/Resources/Capabilities"))
    let hireRun = hiringState.projects.submit("帮我招聘一个市场总监")[0]
    expect(hireRun.assignment.role == recruiter && hiringState.projects.capabilities(for:hireRun.assignment).map(\.id) == ["employee-hire"], "hiring reaches HR with its method")
    func profile(_ name: String, _ job: String, access: String = "只读") -> String {
        "```myteam-hire\n姓名：\(name)\n职能：市场\n岗位职责：\(job)\n关键词：品牌、投放\n头像：喷火龙\nAI：Claude Code\n备用：Codex\n权限：\(access)\n配置文件：\n# 身份\n你是市场总监。\n\n- 姓名：不是字段\n- 先问用户：花钱\n```"
    }
    hiringState.projects.finish(hireRun,summary:"这样设计的理由。\n\n" + profile("市场@-妙蛙","制定市场策略") + "\n```myteam-memory\n进度：市场岗位已设计\n```",thread:UUID())
    let firstProfile = hiringState.projects.openDecisions[0]
    let readBack = HireRequest(question:firstProfile.question)!
    expect(readBack.name == "市场-妙蛙" && readBack.unit == .marketing && readBack.avatar == 15 && readBack.engine == .claude && readBack.backup == .codex && readBack.access == .readOnly, "profile fields")
    expect(readBack.handbook.hasPrefix("# 身份") && readBack.handbook.hasSuffix("- 先问用户：花钱") && readBack.handbook.contains("姓名：不是字段"), "handbook keeps its own lines")
    expect(hiringState.projects.employees.count == 1, "nobody joins before approval")
    guard case let .report(_, hireReply, _) = hiringState.projects.events.last!.kind else { fatalError("no reply") }
    expect(hireReply.contains(readBack.notice) && !hireReply.contains("myteam-hire") && !hireReply.contains("# 身份"), "chat shows the reason, the card shows the profile")
    let revision = try hiringState.projects.answer(firstProfile,with:"改名叫花花，可以改文件")[0]
    expect(hiringState.projects.openDecisions.count == 1 && revision.assignment.context == firstProfile.question && !revision.assignment.instruction.contains("# 身份"), "profile stays until the new one arrives")
    expect(hiringState.projects.capabilities(for:revision.assignment).map(\.id) == ["employee-hire"], "revising uses the same method")
    hiringState.projects.finish(revision,summary:profile("市场-花花","制定市场策略",access:"工作区读写"),thread:UUID())
    expect(hiringState.projects.openDecisions.count == 1, "the revised profile replaces the old one")
    let secondProfile = hiringState.projects.openDecisions[0]
    let newcomer = try hiringState.projects.hire(HireRequest(question:secondProfile.question)!.form(directory:hireRoot.path),for:secondProfile)
    do { try hiringState.projects.hire(readBack.form(directory:hireRoot.path),for:secondProfile); fatalError("approved twice") } catch { checks += 1 }
    expect(hiringState.projects.openDecisions.isEmpty && newcomer.duty == "市场" && hiringState.projects.roles[newcomer]?.access == .workspaceWrite, "member joins as approved")
    let hireDB = try TeamDatabase(url:hireURL)
    _ = try hireDB.load()
    try hireDB.save(hiringState)
    let staffed = try TeamDatabase(url:hireURL).load()
    let joined = staffed.projects.employees.first { $0.title == "市场-花花" }!
    expect(staffed.projects.roles[joined]?.handbook == readBack.handbook && staffed.projects.roles[joined]?.backups == [BackupEngine(engine:.codex,write:true)] && staffed.projects.roles[joined]?.engine == .claude, "profile survives a restart")
    expect(EmployeeForm(role:joined,state:staffed.projects.roles[joined]!).handbook == readBack.handbook, "editor shows the handbook")
    expect(HireRequest(question:"要发布吗？") == nil, "ordinary questions stay questions")

    // Daily brief, customers and cost lines.
    var briefTeam = Workspace(live:true)
    @MainActor func hire(_ name: String, _ job: String) throws -> Role {
        var form = EmployeeForm()
        form.name = name
        form.job = job
        return try briefTeam.upsert(form)
    }
    let hrDog = try hire("HR-大黄","帮我招人")
    let architect = try hire("韦大黑","架构师，负责软件的架构设计")
    let accountant = try hire("财务可达鸭","帮我做财务和会计")
    let seller = try hire("销售-皮卡丘","帮我找到销售线索，为业务和成交负责")
    expect([hrDog,architect,accountant,seller].map(\.duty) == ["HR","研发","财务","销售"], "duties")
    expect([hrDog,architect,accountant,seller].map(\.shortName) == ["大黄","韦大黑","可达鸭","皮卡丘"], "short names")
    var december = OperatingMonth()
    expect(DailyBrief(month:december,active:briefTeam.active,withoutBackup:[],customers:[]).focuses.first?.action == .accounts, "numbers come first")
    december.target = 1000
    december.revenue = 0
    december.costs = 2240
    december.source = "截至 2026-12-15，团队负责人提供：收入 0 元，确认收入 0 元；月费 Codex 1400 元、Cursor 140 元、Claude Code 700 元。"
    try december.validate()
    expect(december.gap == 3240 && december.costBreakdown.map(\.name) == ["Codex","Cursor","Claude Code"], "cost lines from the note")
    december.costs = 2000
    expect(december.costBreakdown.isEmpty, "never guess when the note does not add up")
    december.costItems = [CostItem("Codex",1400)]
    do { try december.validate(); fatalError("cost lines must add up") } catch { checks += 1 }
    december.costs = 1400
    try december.validate()
    let empty = DailyBrief(month:december,active:briefTeam.active,withoutBackup:[architect],customers:[])
    expect(empty.focuses.isEmpty && empty.proposals == [.setBackup([architect])], "empty records do not imply a sales task")
    do {
        var board = Business()
        let file = try board.collectProject("青杉设备", summary: "样机待核算", keys: [])
        var product = Product()
        product.name = "青杉设备"
        product.fileID = file
        product.stage = .building
        var part = Product.Part()
        part.name = "定位座"
        part.quantity = 1
        product.parts = [part]
        board.products = [product]
        func agenda(_ book: Business, _ clients: [Customer] = []) -> [DailyBrief.Focus] {
            DailyBrief(month: december, active: [], withoutBackup: [], customers: clients, business: book).focuses
        }
        let cost = agenda(board)[0]
        expect(cost.action == .project(file,"查看物料") && cost.why.contains("定位座") && cost.why.contains("缺单价"), "real BOM gap")
        var due = Customer()
        due.name = "客户甲"
        due.followUp = Date(timeIntervalSince1970: 1)
        expect(agenda(board, [due]).first?.id.hasPrefix("customer-") == true, "due beats speculative work")
        var issue = Issue()
        issue.product = product.id
        issue.text = "样机缺少标识"
        board.issues = [issue]
        expect(agenda(board).first?.why.contains(issue.text) == true, "open feedback before costs")
        board.issues[0].closed = Date()
        board.products[0].parts[0].price = 10
        expect(agenda(board).first?.action == .preview(file), "re-evaluate when evidence changes")
        board.products[0].stage = .retired
        expect(agenda(board).isEmpty, "do not reactivate retired projects")
    }
    var lead = Customer(created:Date(timeIntervalSince1970:1))
    lead.name = "线索甲"
    var deal = Customer(created:Date(timeIntervalSince1970:2))
    deal.name = "成交乙"
    deal.stage = .won
    deal.received = 3000
    expect(deal.margin == nil, "unknown costs are not zero")
    deal.acquisition = 200
    deal.delivery = 350
    expect(deal.margin == 2450, "customer margin")
    expect(CustomerFigures([lead,deal]).paying == 1 && CustomerFigures([lead,deal]).acquisitionCost == 200 && CustomerFigures([lead,deal]).repeatRate == 0, "customer figures")
    expect(CustomerFigures([lead]).acquisitionCost == nil && CustomerFigures([]).repeatRate == nil, "no data, no figure")
    let busy = DailyBrief(month:december,active:briefTeam.active,withoutBackup:[],customers:[lead,deal])
    expect(busy.focuses[0].title.contains("成交乙") && busy.focuses[1].title.contains("线索甲") && busy.proposals.isEmpty, "closest to money first")
    deal.accepted = true
    expect(!DailyBrief(month:december,active:briefTeam.active,withoutBackup:[],customers:[deal]).focuses.contains { $0.title.contains("成交乙") }, "accepted work is done")
    let bookURL = temp.appendingPathComponent("customers.sqlite3")
    let bookDB = try TeamDatabase(url:bookURL)
    var book = try bookDB.load()
    deal.record("客户确认验收")
    book.customers = [lead,deal]
    book.briefChoices = ["first-buyer":"2026-12-15 skipped"]
    try bookDB.save(book)
    var bookAgain = try TeamDatabase(url:bookURL).load()
    expect(bookAgain.customers == [lead,deal] && bookAgain.briefChoices == book.briefChoices, "customers survive restart")
    book.customers = [deal]
    try bookDB.save(book)
    bookAgain = try TeamDatabase(url:bookURL).load()
    expect(bookAgain.customers == [deal], "removed customer stays removed")

    // The secretary looks things up without disturbing task routing.
    for text in ["之前报价怎么定的？","帮我找一下上次聊的定价","查找 登录页","我们以前讨论过退款吗","上次说的客户是谁"] { expect(SearchQuery.asks(text), "lookup: \(text)") }
    for text in ["帮我找 10 个潜在客户","找一个能节省时间的 skill","查一下昨晚训练有没有掉点，再跑一遍回归测试。","修复之前提过的登录问题","按照上次说的优化页面","继续","写一份报价"] {
        expect(!SearchQuery.asks(text), "task: \(text)")
    }
    expect(SearchQuery("之前的？") == nil, "nothing to look for")
    expect(SearchQuery("小安，找一下之前的",secretary:{ var t = Workspace(live:true); try! t.nameSecretary("小安",avatar:5); return t.secretary }()) == nil && SearchQuery("小安，找一下之前的") != nil, "its name is not a search word")
    // Name and picture are kept; a team from before they could be changed keeps whom it knows.
    let starterFile = temp.appendingPathComponent("starter/team.sqlite3")
    let starterDB = try TeamDatabase(url: starterFile)
    let starter = try starterDB.load(starterTeam: true).projects
    expect(starter.secretary.title == "秘书-菊草叶" && starter.employees.map(\.title) == ["HR-大黄"], "starter team")
    if case .dispatch(let tasks) = SecretaryRouter(roster: starter.employees).route("帮我组建一个机器人研发团队") {
        expect(tasks.map(\.role) == starter.employees, "starter hiring routes to HR")
    } else { fatalError("starter team failed to route") }
    let reopenedStarter = try TeamDatabase(url: starterFile).load(starterTeam: true).projects
    expect(reopenedStarter.employees == starter.employees, "opening again preserves the starter")
    let secretaryFile = temp.appendingPathComponent("secretary/team.sqlite3")
    var namedTeam = try TeamDatabase(url:secretaryFile)
    var namedArchive = try namedTeam.load()
    expect(namedArchive.projects.secretary.title == "秘书" && namedArchive.projects.secretary.index == 5, "new database, neutral secretary")
    try namedTeam.save(namedArchive)
    namedTeam = try TeamDatabase(url:secretaryFile)
    namedArchive = try namedTeam.load(starterTeam: true)
    expect(namedArchive.projects.employees.isEmpty && namedArchive.projects.secretary.title == "秘书", "still neutral when opened again")
    try namedArchive.projects.nameSecretary("小安",avatar:3)
    try namedTeam.save(namedArchive)
    let namedAgain = try TeamDatabase(url:secretaryFile).load().projects.secretary
    expect(namedAgain.title == "小安" && namedAgain.index == 3, "the choice survives a restart")
    let dropTable = Process()
    (dropTable.executableURL,dropTable.arguments) = (URL(fileURLWithPath:"/usr/bin/sqlite3"),[secretaryFile.path,"DROP TABLE secretary_profile"])
    try dropTable.run()
    dropTable.waitUntilExit()
    let earlier = try TeamDatabase(url:secretaryFile).load().projects.secretary
    expect(earlier.title == "钟大屁" && earlier.index == EmployeeAvatar.chikorita, "an existing team sees no change")
    expect(SearchQuery("帮我找一下上次聊的定价方案")!.terms.contains("定价"), "topic kept")
    let fakeHome = temp.appendingPathComponent("home")
    func transcript(_ path: String, _ lines: [String]) throws {
        let url = fakeHome.appendingPathComponent(path)
        try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
        try (lines.joined(separator:"\n") + "\n").write(to:url,atomically:true,encoding:.utf8)
    }
    let ownThread = UUID()
    let codexLine = { (role: String, text: String, phase: String) in
        #"{"timestamp":"2026-12-01T08:00:00.000Z","type":"response_item","payload":{"type":"message","role":"\#(role)","phase":"\#(phase)","content":[{"type":"output_text","text":"\#(text)"}]}}"#
    }
    try transcript(".codex/sessions/2026/12/01/rollout-a.jsonl",[
        #"{"type":"session_meta","payload":{"cwd":"/Projects/Shop"}}"#,
        codexLine("assistant","定价方案：基础版每月 99 元","final_answer"),
        codexLine("assistant","正在查定价方案","commentary"),
        codexLine("developer","定价方案 系统指令","final_answer"),
        #"{"type":"response_item","payload":{"type":"custom_tool_call_output","output":"定价方案 工具输出"}}"#])
    try transcript(".codex/sessions/2026/12/01/rollout-\(ownThread.uuidString.lowercased()).jsonl",[codexLine("assistant","定价方案 成员自己的会话","final_answer")])
    try transcript(".claude/projects/P/b.jsonl",[
        #"{"type":"user","timestamp":"2026-12-02T08:00:00.000Z","cwd":"/Projects/Site","message":{"role":"user","content":"定价方案要不要加年付"}}"#,
        #"{"type":"user","isMeta":true,"message":{"role":"user","content":"定价方案 元信息"}}"#])
    try transcript(".cursor/projects/Users-x-Landing/agent-transcripts/c.jsonl",[
        #"{"role":"user","message":{"content":[{"type":"text","text":"<user_query>\n定价方案页面\n</user_query>"}]}}"#, "坏行 定价方案"])
    var searchTeam = briefTeam
    searchTeam.bind(seller,to:temp.path)
    let chore = searchTeam.submit("@销售-皮卡丘 整理资料")[0]
    searchTeam.finish(chore,summary:"整理好了",thread:ownThread)
    let pricing = SearchQuery("查找 定价方案")!
    var priced = Customer()
    priced.name = "甲公司"
    priced.need = "想了解定价方案"
    let lookup = await TeamSearch.run(pricing,in:searchTeam,customers:[priced],home:fakeHome)
    let sources = Set(lookup.hits.map(\.source))
    expect(sources == ["Codex","Claude Code","Cursor","客户"] && lookup.hits.count == 4, "one search across tools: \(lookup.hits.map(\.text))")
    expect(lookup.checked == 3 && lookup.total == 3, "members' own sessions are not repeated")
    expect(lookup.hits.first { $0.source == "Codex" }?.title == "AI · Shop" && lookup.hits.first { $0.source == "Cursor" }?.text == "定价方案页面", "where it was said")
    searchTeam.recordSearch("查找 定价方案",answer:"找到 4 条",hits:lookup.hits)
    let searched = try JSONDecoder().decode(GroupEvent.self,from:JSONEncoder().encode(searchTeam.events.last!))
    expect(searched.hits == lookup.hits, "findings survive restart")
    let nothing = await TeamSearch.run(SearchQuery("查找 不存在的词汇")!,in:searchTeam,customers:[],home:fakeHome)
    expect(nothing.hits.isEmpty, "no invented answer")
    expect(SearchQuery("查找 定价 退款")!.score("只谈定价") == 0 && SearchQuery("查找 定价 退款")!.score("退款按定价算") > 0, "both words must match")

    // Business figures: prove it from records or say nothing.
    var ledger = Business()
    let noon = Date(timeIntervalSince1970:1_800_000_000)
    func day(_ n: Int) -> Date { noon.addingTimeInterval(Double(n)*86_400) }
    var blank = BusinessFigures(ledger,customers:[],now:noon)
    expect(blank.onTime == nil && blank.yield == nil && blank.newProductShare == nil && blank.overBudget == nil && blank.channels.isEmpty, "no records, no figures")
    var gadget = Product()
    (gadget.name,gadget.price,gadget.revenue,gadget.spent,gadget.launched) = ("传感器",100,300,200,day(-30))
    var chip = Product.Part(), shell = Product.Part()
    (chip.name,chip.quantity,chip.price) = ("芯片",2,15)
    shell.name = "外壳"
    gadget.parts = [chip,shell]
    expect(gadget.unitCost == nil && gadget.unitMargin == nil, "a missing part price is not free")
    (gadget.parts[1].quantity,gadget.parts[1].price) = (1,10)
    expect(gadget.unitCost == 40 && gadget.unitMargin == 60 && gadget.returnRate == 50, "BOM cost, margin and return")
    var oldGadget = Product()
    (oldGadget.name,oldGadget.revenue,oldGadget.launched) = ("旧产品",100,day(-800))
    ledger.products = [gadget,oldGadget]
    for (supplier,due,arrived) in [("甲",-5,-5),("甲",-5,-3),("乙",-1,nil),("乙",3,nil)] as [(String,Int,Int?)] {
        var order = Purchase(due:day(due))
        (order.item,order.supplier,order.amount,order.budget,order.arrived) = ("料",supplier,90,100,arrived.map(day))
        ledger.purchases.append(order)
    }
    var run1 = Batch(due:day(0))
    (run1.name,run1.made,run1.good) = ("批次",50,48)
    ledger.batches = [run1]
    var complaint = Issue()
    complaint.text = "打不开"
    ledger.issues = [complaint]
    var leadA = Customer(), leadB = Customer(), leadC = Customer()
    (leadA.name,leadA.source,leadA.received,leadA.acquisition) = ("A","社群",300,100)
    (leadB.name,leadB.source,leadB.acquisition) = ("B"," 社群 ",50)
    leadC.name = "C"
    blank = BusinessFigures(ledger,customers:[leadA,leadB,leadC],now:noon)
    expect(blank.newProductShare == 75 && blank.yield == 96 && blank.overBudget == -40 && blank.overdue == 1, "innovation, yield, cost, overdue")
    expect(blank.onTime.map { NSDecimalNumber(decimal:$0).doubleValue.rounded() } == 33 && blank.suppliers.first { $0.id == "甲" }?.onTime == 50, "open orders are neither early nor late")
    expect(blank.channels.map(\.id) == ["社群","未记录来源"] && blank.channels[0].returnRate == 100 && blank.channels[0].paying == 1 && blank.channels[1].cost == nil, "channels")
    ledger.issues[0].kind = .demand
    expect(BusinessFigures(ledger,customers:[],now:noon).openDemands == 1 && ledger.issues[0].text == "打不开", "a complaint can become a demand")
    run1.good = 51
    var wrong = ledger
    wrong.batches = [run1]
    expect((try? wrong.validate()) == nil, "more good than made")
    let bookFile = temp.appendingPathComponent("business.sqlite3")
    let bookDatabase = try TeamDatabase(url:bookFile)
    var bookState = try bookDatabase.load()
    bookState.business = ledger
    try bookDatabase.save(bookState)
    let reread = try TeamDatabase(url:bookFile).load()
    expect(reread.business == ledger, "records survive restart")

    // Capabilities: one method per job, whichever tool runs it. Nothing that reaches outside may claim to be ready.
    let moduleFolder = URL(fileURLWithPath:#filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/MyteamApp/Resources/Capabilities").standardizedFileURL
    let modules = try Capability.load(from:moduleFolder)
    try await checkSkillReview(modules)
    try checkProjectSkills(modules)
    try checkProductDiscovery()
    try checkLocalProjects(modules)
    expect(Set(modules.map(\.duty)) == ["全员","HR","产品","销售","采购","研发","市场","财务","数据工程","算法研究","平台运维","机械设计"] && Set(modules.map(\.id)).count == modules.count, "modules load")
    expect(!modules.contains { $0.stage == .ready && $0.connector == nil && $0.effects.contains(where:\.external) }, "no outside action without approval")
    var trade = Workspace(live:true)
    trade.capabilities = modules
    @MainActor func recruitMember(_ name: String, _ job: String, _ engine: Engine) throws -> Role {
        var form = EmployeeForm()
        form.name = name
        form.job = job
        form.engine = engine
        form.directory = temp.path
        return try trade.upsert(form)
    }
    let maker = try recruitMember("研发-小黑","写软件",.codex)
    guard case .clarify(let vacancy) = trade.preview("帮我起草询价单") else { fatalError("vacant job dispatched") }
    expect(vacancy.contains("采购"), "say which job is missing")
    let buyer = try recruitMember("采购-小蓝","找供应商",.claude)
    expect(buyer.duty == "采购", "procurement is a job")
    guard case .ready(let order) = trade.preview("对比报价和交期：甲 10 元，乙 12 元") else { fatalError("capability routing") }
    expect(order.map(\.role) == [buyer] && trade.capabilities(for:order[0]).map(\.id) == ["quote-compare"], "secretary routes by capability")
    expect(trade.capabilities(for:Assignment(role:maker,instruction:"对比报价和交期")).isEmpty, "a method stays with its job")
    expect(trade.capabilities(for:Assignment(role:buyer,instruction:"整理文件夹")).isEmpty, "unrelated tasks carry no extra method")
    let plainTeam = try JSONDecoder().decode(Workspace.self,from:JSONEncoder().encode(trade))
    expect(plainTeam.capabilities.isEmpty, "modules are not stored with the team")
    let quiet = temp.appendingPathComponent("capability project")
    try FileManager.default.createDirectory(at:quiet,withIntermediateDirectories:false)
    for engine in Engine.allCases {
        // The stand-in tool fails unless the method arrived on stdin.
        let sent = try await mockClient(engine)
            .run(Assignment(role:buyer,instruction:"probe-only capability-probe handbook-probe 对比报价"),directory:quiet.path,thread:engine == .codex ? nil : reply.thread,capabilities:trade.capabilities(for:order[0]),handbook:"你是市场总监。")
        expect(!sent.text.isEmpty, "\(engine.rawValue) receives the method and the member's own file")
    }
    // Public research: the tool asks, the user approves, Myteam fetches, the same member continues.
    let planner = try recruitMember("产品经理","挖掘客户需求",.claude)
    expect(planner.duty == "产品" && planner.shortName == "产品经理", "product is a job")
    guard case .ready(let study) = trade.preview("调研一下付费意愿") else { fatalError("research routing") }
    expect(study.map(\.role) == [planner] && trade.capabilities(for:study[0]).map(\.id) == ["demand-research", "product-discovery"], "research goes to product")
    try checkDiscovery(trade, planner: planner, modules: modules)
    let studyRun = trade.submit("调研一下付费意愿",to:planner)[0]
    trade.finish(studyRun,summary:"先验证谁在付钱。\n\n```myteam-collect\n来源：Hacker News、GitHub、evil.example\n关键词：agent orchestrator、would pay、password: hunter22、agent orchestrator\n```\n\n```myteam-memory\n无\n```")
    let request = trade.openDecisions.last!
    let wanted = CollectRequest(question:request.question)
    expect(wanted?.sources == [.hackerNews,.github] && wanted?.words == ["agent orchestrator","would pay"], "known sites only, no secrets, no repeats")
    expect(request.options == [CollectRequest.approve], "one clear approval")
    expect(CollectRequest(question:"允许发布吗？\n来源：GitHub\n关键词：x") == nil, "ordinary questions never fetch")
    final class Calls: @unchecked Sendable { var urls: [URL] = [] }
    let calls = Calls()
    let found = try await PublicSearch.run(wanted!,pause:.zero) { request in
        calls.urls.append(request.url!)
        if request.url!.host == "api.github.com" { return (Data(),403) }
        return (Data(#"{"hits":[{"objectID":"42","created_at":"2026-04-02T10:00:00Z","author":"someone","comment_text":"I would <i>pay</i> for it&#x27;s value","story_title":"Agents"},{"objectID":"../x","title":"bad"}]}"#.utf8),200)
    }
    expect(calls.urls.count == 3 && Set(calls.urls.compactMap(\.host)) == ["hn.algolia.com","api.github.com"], "a refused site is not asked again")
    expect(found.hits.count == 1 && found.hits[0].text == "I would pay for it's value" && found.hits[0].link == "https://news.ycombinator.com/item?id=42" && found.problems.count == 1, "clean, linked, deduplicated, honest about gaps")
    let keyed = CollectRequest(question:"允许我查公开资料吗？只读，不登录，不联系任何人。\n来源：Brave 全网搜索、YouTube\n关键词：would pay")!
    let unkeyed = try await PublicSearch.run(keyed,pause:.zero) { _ in fatalError("no key, no request") }
    expect(unkeyed.hits.isEmpty && unkeyed.problems.count == 2, "sources without a key are skipped and named")
    let secretKey = "test-key-123456"
    let withKeys = try await PublicSearch.run(keyed,pause:.zero,keys:[.web:secretKey,.youtube:secretKey]) { request in
        guard !request.url!.absoluteString.contains(secretKey), request.allHTTPHeaderFields!.values.contains(secretKey) else { fatalError("key in address") }
        return request.url!.host == "api.search.brave.com"
            ? (Data(#"{"web":{"results":[{"title":"A <strong>b</strong>","url":"https://example.com/a","description":"paid","page_age":"2026-11-02T00:00:00"},{"title":"x","url":"javascript:1"}]}}"#.utf8),200)
            : (Data(#"{"items":[{"id":{"videoId":"abc_DEF-123"},"snippet":{"title":"Demo","description":"d","publishedAt":"2026-10-01T00:00:00Z"}}]}"#.utf8),200)
    }
    expect(withKeys.hits.map(\.link) == ["https://example.com/a","https://www.youtube.com/watch?v=abc_DEF-123"] && withKeys.hits[0].date != nil && withKeys.problems.isEmpty, "keyed sources")
    let shownBackground = try PublicSearch.background(withKeys.hits)
    expect(!shownBackground.contains(secretKey) && trade.capabilities(for:study[0])[0].filling(["来源":"GitHub"]).guide.contains("来源：GitHub"), "tools see source names, never keys")
    let sequel = try trade.answer(request,with:"已批准",material:found.hits)
    expect(sequel.first?.assignment.material == found.hits && trade.events.contains { $0.hits == found.hits }, "findings reach the member and the chat")
    let keptTask = try JSONDecoder().decode(Assignment.self,from:JSONEncoder().encode(sequel[0].assignment))
    expect(keptTask == sequel[0].assignment, "findings survive restart")
    var materialTeam = trade
    let materialJob = materialTeam.submit("probe-only material-probe",to:planner,material:found.hits).first?.assignment ?? materialTeam.roles[planner]!.pending.last!.assignment
    let studied = try await mockClient(.claude)
        .run(materialJob,directory:quiet.path,thread:reply.thread)
    expect(!studied.text.isEmpty, "findings are in the prompt")
    func module(_ json: String, guide: String? = "方法") throws -> [Capability] {
        let root = temp.appendingPathComponent("modules-" + UUID().uuidString)
        let dir = root.appendingPathComponent("probe")
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        try Data(json.utf8).write(to:dir.appendingPathComponent("capability.json"))
        if let guide { try Data(guide.utf8).write(to:dir.appendingPathComponent("GUIDE.md")) }
        return try Capability.load(from:root)
    }
    func probe(_ stage: String, _ effect: String) -> String {
        #"{"id":"probe","name":"测试","duty":"销售","purpose":"测试","stage":"\#(stage)","effects":["\#(effect)"],"triggers":["测试"],"needs":[]}"#
    }
    let draftModule = try module(probe("ready","draft")), contactModule = try module(probe("planned","contact"),guide:nil)
    expect(draftModule.count == 1 && contactModule.count == 1, "valid modules")
    for effect in ["collect","contact","spend","device"] {
        expect((try? module(probe("ready",effect))) == nil, "\(effect) needs an approved executor first")
    }
    expect((try? module(probe("ready","draft"),guide:nil)) == nil, "a ready module has a method")
    if let i = CommandLine.arguments.firstIndex(of:"--check-search"), CommandLine.arguments.indices.contains(i+1) {
        // Counts and timing only: never print what was found.
        for word in CommandLine.arguments[(i+1)...] {
            let began = Date()
            let real = await TeamSearch.run(SearchQuery(word)!,in:Workspace(live:true),customers:[],seconds:60)
            print("search \(word): \(real.hits.count) hits from \(Set(real.hits.map(\.source)).sorted()), \(real.checked)/\(real.total) conversations, \(String(format:"%.1f",Date().timeIntervalSince(began)))s")
        }
    }
    if CommandLine.arguments.contains("--check-public") {
        // Two real, read-only requests to official interfaces.
        let real = try await PublicSearch.run(CollectRequest(question:"允许我查公开资料吗？只读，不登录，不联系任何人。\n来源：Hacker News、GitHub\n关键词：claude code codex switch context、pay for agent orchestrator")!)
        print("public:",real.hits.count,"problems:",real.problems)
        for hit in real.hits { print("-",hit.source,hit.date?.formatted(.iso8601.year().month().day()) ?? "",hit.link ?? "",hit.title.prefix(70),"|",hit.text.prefix(230)) }
    }
    // Projects: the parts a rehearsal with stand-in tools does not reach.
    func figures(_ line: String) -> Estimate? { Estimate("评审\n" + line) }
    let sure = figures("**【评审】工期：12 天；成本：¥3,500.5 元；结论：有条件支持**")
    expect(sure?.days == 12 && sure?.cost == Decimal(string:"3500.5") && sure?.verdict == .conditional, "estimate line")
    let vague = figures("【评审】工期：10-15 天；成本：未知；结论：支持／有条件支持／反对")
    expect(vague != nil && vague?.days == nil && vague?.cost == nil && vague?.verdict == nil, "a range, a gap or the copied template is not a number or a vote")
    expect(Estimate("没有评审行") == nil, "no line, no estimate")
    let briefData = Data("\u{FEFF}智能询价比价助手\n对比三方报价".utf8)
    let brief = try Initiative.importedGoal(briefData, existing: [])
    let importedItem = try Initiative(goal: brief)
    expect(importedItem.title == "智能询价比价助手" && importedItem.ready() == [.research], "brief starts in research")
    expect((try? Initiative.importedGoal(briefData, existing: [importedItem])) == nil, "duplicate brief")
    expect([Data(), Data([255]), Data(repeating: 65, count: 32769)].allSatisfy { (try? Initiative.importedGoal($0, existing: [])) == nil }, "invalid brief")
    var venture = try Initiative(goal:"做一个对账工具")
    expect((try? Initiative(goal:" ")) == nil && venture.ready() == [.research], "starts with demand")
    venture.absent(.research)
    expect(venture.step(.research).status == .failed && venture.ready().isEmpty, "nobody replaces the product member")
    venture.retry(.research)
    @MainActor func complete(_ works: [Initiative.Work], _ text: String = "好\n【评审】工期：5 天；成本：100 元；结论：支持") {
        for work in works { let run = UUID(); venture.started(work,by:.pi,run:run); venture.finished(run,result:text) }
    }
    venture.approve()
    expect(venture.approved == nil, "cannot be approved before the proposal")
    complete([.research], "竞品很多，建议直接开发")
    expect(venture.ready().isEmpty && venture.step(.research).status == .failed, "unsupported research blocks planning")
    venture.supplementResearch("两个原始来源")
    expect(venture.background(for: .research).contains("两个原始来源"), "source supplement reaches product owner")
    let research = "【竞品】示例甲 | https://a.example.org | 批量导入缺逐行记录\n【竞品】示例乙 | https://b.example.org | 单行核对耗时\n【现有用户】无 | 已查客户和工单记录 | 先在采购社群找试点\n【现有产品】无 | 已查产品记录 | 新产品\n【用户证据】合成访谈，付费待验证\n【差异】用同批数据核对异常留痕\n【需求来源】访谈/甲.md | 采购每周手工核价三次\n【需求来源】反馈/乙.md | 报价员逐项查找原表\n【投入】已承诺试点 | 访谈/试点.md | 采购负责人约定周二提供脱敏清单"
    expect(Initiative.researchGap(research.replacingOccurrences(of: "b.example.org", with: "www.a.example.org")) != nil, "duplicate host")
    checkProductStrategy(research)
    expect(Initiative.ownEvidenceGap(research) == nil && Initiative.ownEvidenceGap(research.replacingOccurrences(of: "【现有产品】", with: "【产品】")) != nil, "research names our own products")
    expect(Initiative.ownEvidenceGap("【现有用户】无 |  | 社群\n【现有产品】无 | 已查产品记录 | 新产品") != nil, "an empty field is not an answer")
    expect(Initiative.Strategy(research: research.replacingOccurrences(of: "【现有用户】", with: "旧"), proposal: "", funded: true).gaps.allSatisfy { !$0.contains("现有用户") }, "older research is not judged by the new rule")
    do {
        let ask = venture.instruction(for: .research)
        var book = Business(), product = Product(), issue = Issue(), buyer = Customer()
        product.name = "对账助手"
        issue.text = "导入后总额对不上"
        buyer.name = "示例商行"
        buyer.need = "月底对账"
        book.products = [product]
        book.issues = [issue]
        let sheet = try Governance.background(for: planner, task: ask, business: book, customers: [buyer], month: OperatingMonth(), relevantOnly: true)
        expect(ask.contains("【现有用户】") && ask.contains("【现有产品】"), "research asks for our own users and products")
        expect(sheet.contains("示例商行") && sheet.contains("导入后总额对不上") && sheet.contains("对账助手"), "research sees our customers, tickets and products")
    }
    complete([.research], research)
    expect(venture.awaitsCommitment && venture.ready().isEmpty, "the member's report alone hands out nothing after demand research")
    venture.record(pledge(.verbal))
    expect(venture.awaitsCommitment && venture.ready().isEmpty && !venture.funded, "interest without a figure keeps the project waiting")
    let promise = pledge()
    venture.record(promise)
    expect(!venture.awaitsCommitment && venture.ready() == [.plan] && venture.background(for: .plan).contains("299 元") &&
           !venture.background(for: .plan).contains("示例客户"), "a concrete commitment opens planning without naming the customer")
    venture.withdrawCommitment(promise.id)
    expect(venture.awaitsCommitment && venture.ready().isEmpty, "withdrawing it closes the gate again")
    venture.record(pledge(.deposit))
    let savedVenture = try JSONDecoder().decode(Initiative.self, from: JSONEncoder().encode(venture))
    expect(savedVenture == venture && savedVenture.funded && savedVenture.commitments?.count == 2, "commitments survive a save")
    complete([.plan])
    expect(Set(venture.ready()) == [.tech,.supply,.market,.sales], "reviews run side by side")
    venture.absent(.supply)
    complete([.tech,.market,.sales])
    venture.absent(.cost)
    complete([.proposal])
    expect(venture.stage == .deciding && venture.cost == 300 && venture.absentDuties == ["采购","财务"], "without finance, only complete reviews are added up")
    venture.approve()
    expect(venture.stage == .deciding && venture.approved == nil, "incomplete strategy cannot dispatch")
    venture.retry(.supply)
    expect(venture.stage == .preparing && venture.ready() == [.supply] && venture.step(.proposal).status == .waiting, "a filled seat reopens the numbers")
    complete([.supply],"没有报价\n【评审】工期：未知；成本：未知；结论：支持")
    venture.absent(.cost)
    complete([.proposal])
    expect(venture.cost == nil, "one unknown cost keeps the total unknown")
    venture.revise("只做网页版")
    expect(venture.step(.research).status == .done && venture.ready() == [.plan] && venture.background(for:.plan).contains("只做网页版"), "a revision keeps the research")
    venture.approve()
    expect(venture.approved == nil, "revision alone is not consent")
    complete([.plan,.tech,.supply,.market,.sales,.cost])
    complete([.proposal], strategyFixture)
    venture.approve(Date(timeIntervalSince1970:0))
    expect(venture.due() == Calendar.current.date(byAdding:.day,value:5,to:Date(timeIntervalSince1970:0)) && venture.ready() == [.build], "marketing waits for a verified handoff")
    var noDeveloper = venture
    noDeveloper.absent(.build)
    expect(noDeveloper.ready().isEmpty && noDeveloper.step(.build).status == .failed, "no campaign without a builder")
    venture.started(.build,by:.pi,run:UUID())
    venture.lost(alive:[],questions:[])
    expect(venture.step(.build).status == .failed && venture.ready().isEmpty, "a lost run is never repeated by itself")
    venture.drop()
    expect(venture.ready().isEmpty, "a stopped project hands out nothing")
    var booked = Business()
    booked.initiatives = [venture]
    let rebooked = try JSONDecoder().decode(Business.self,from:JSONEncoder().encode(booked))
    expect(rebooked == booked, "projects survive restart")
    let oldBook = try JSONDecoder().decode(Business.self,from:Data(#"{"products":[],"issues":[],"purchases":[],"batches":[]}"#.utf8))
    expect(oldBook.initiatives == nil && oldBook.todos == nil, "older records open")
    var listed = Business()
    var mailed = Todo("给老客户发试用邀请")
    mailed.done = Date(timeIntervalSince1970:0)
    listed.todos = [mailed,Todo("定月费")]
    try listed.validate()
    let relisted = try JSONDecoder().decode(Business.self,from:JSONEncoder().encode(listed))
    expect(relisted == listed, "the user's list survives restart")
    listed.todos?[1].text = " "
    expect((try? listed.validate()) == nil, "an empty item is refused")
    let parent = Process()
    parent.executableURL = URL(fileURLWithPath: "/bin/sh")
    parent.arguments = ["-c", "/bin/sleep 120 & wait"]
    try parent.run()
    var orphan: [Int32] = []
    for _ in 0..<40 where orphan.isEmpty { usleep(50_000); orphan = ProcessTree.descendants(of: parent.processIdentifier) }
    expect(!orphan.isEmpty, "the tool's own child is found")
    ProcessTree.stop(parent)
    expect(!parent.isRunning && orphan.allSatisfy { kill($0, 0) != 0 }, "stopping a member also stops what its tool started")
    let crew = Squad(reply:"分工\n```myteam-squad\n甲：检查登录流程\n乙：检查支付流程\n甲：重复的名字\n丙：检查导出\n丁：第四个人\n```")
    expect(crew?.helpers.map(\.name) == ["甲","乙","丙"], "three helpers at most")
    expect(Squad(reply:"```myteam-squad\n甲：检查登录流程\n```\n这是格式示例") == nil, "a quoted example starts nobody")
    expect(Squad(reply:"分工\n```myteam-squad\n甲：检查登录流程\n```\n```myteam-memory\n进度：请了助手\n```")?.helpers.map(\.name) == ["甲"], "a trailing memory block does not hide the helpers")
    var later = Customer(), sooner = Customer()
    (later.name,later.stage,later.next) = ("已报价",.quoted,"等回复")
    (sooner.name,sooner.followUp) = ("今天要回",Date())
    expect(DailyBrief(month:OperatingMonth(),active:[],withoutBackup:[],customers:[later,sooner]).focuses.first { $0.id.hasPrefix("customer") }?.title.contains("今天要回") == true, "a due follow-up comes first")
    // Memories that do not fit stay owed to the conversation and arrive with its next tasks.
    let crowdedURL = temp.appendingPathComponent("owed.sqlite3")
    let crowdedDB = try TeamDatabase(url:crowdedURL)
    var owing = try crowdedDB.load()
    func seatForm(_ name: String, _ engine: Engine) -> EmployeeForm {
        var form = EmployeeForm()
        (form.name,form.job,form.directory,form.engine) = (name,"开发",sharedRoot.path,engine)
        return form
    }
    let scribe = try owing.projects.upsert(seatForm("记录员",.codex))
    let readerRole = try owing.projects.upsert(seatForm("读者",.claude))
    for i in 0..<120 {
        let run = owing.projects.submit("任务",to:scribe)[0]
        owing.projects.finish(run,summary:"好\n\(block)约定：\(i)\(String(repeating:"长",count:150))\n```",thread:codexSession)
    }
    var delivered: [Int] = []
    var rounds = 0
    let readerThread = UUID()
    while let brief = owing.projects.memoryBrief(for:readerRole), rounds < 30 {
        rounds += 1
        let failing = owing.projects.submit("失败",to:readerRole)[0]
        owing.projects.stop(failing,reason:"失败")
        expect(owing.projects.memoryBrief(for:readerRole)!.items == brief.items, "a failed task leaves owed memories owed")
        let run = owing.projects.submit("读",to:readerRole)[0]
        owing.projects.finish(run,summary:"好\n\(block)无\n```",thread:readerThread,memory:brief)
        delivered += brief.items.map(\.seq)
        if rounds == 2 {
            // Away to another tool, through a restart, and back.
            owing.projects.configure(readerRole,engine:.cursor)
            try crowdedDB.save(owing)
            owing = try TeamDatabase(url:crowdedURL).load()
            owing.projects.configure(readerRole,engine:.claude)
            let file = try TeamDatabase(url:crowdedURL)
            _ = try file.load()
            try file.save(owing)
            owing = try TeamDatabase(url:crowdedURL).load()
        }
    }
    expect(rounds > 3 && delivered.count == 120 && Set(delivered).count == 120, "every memory arrives exactly once")

    // A change of tool hands over the whole conversation, the old part in brief.
    var long = Workspace(live:true)
    let talker = try long.upsert(seatForm("长谈",.codex))
    for i in 0..<60 {
        let run = long.submit("问题\(i)-",to:talker)[0]
        long.finish(run,summary:"回答\(i)-" + String(repeating:"细",count:1200),thread:codexSession)
    }
    for engine in [Engine.cursor,.claude] {
        let whole = long.handoff(for:talker,on:engine)!
        let text = String(describing:whole)
        expect(whole.count == 60 && whole.omitted == 0 && (0..<60).allSatisfy { text.contains("问题\($0)-") && text.contains("回答\($0)-") }, "\(engine.rawValue) receives every turn")
    }
    // The Codex conversation the member grew out of.
    func originTurn(_ i: Int, _ status: String = "completed") -> [String:Any] {
        ["id":"t\(i)","status":status,"items":[
            ["id":"u\(i)","type":"userMessage","content":[["type":"text","text":"原问\(i)-"]]],
            ["id":"a\(i)","type":"agentMessage","phase":"final_answer","text":"原答\(i)-"]]]
    }
    let originTurns = [originTurn(3,"inProgress"),originTurn(2),originTurn(1),originTurn(0)]
    let wholeOrigin = try OriginHistory(newestFirst:originTurns,checkpoint:nil,reachedStart:true)!
    expect(wholeOrigin.through == "t2" && wholeOrigin.complete && wholeOrigin.messages.map(\.text) == ["原问0-","原答0-","原问1-","原答1-","原问2-","原答2-"], "origin in order, unfinished turn left out")
    do { let ok = try OriginHistory(newestFirst:originTurns,checkpoint:"t1",reachedStart:false)!.messages.count == 2; expect(ok, "only what is new since the checkpoint") }
    do { let ok = try OriginHistory(newestFirst:originTurns,checkpoint:"t2",reachedStart:false) == nil; expect(ok, "nothing new, nothing sent") }
    var rooted = syncedState.projects
    rooted.configure(station,engine:.claude)
    expect(rooted.origin(for:station,on:.claude)?.source == source && rooted.origin(for:station,on:.codex) == nil, "other tools are given the Codex origin")
    let rootedRun = rooted.submit("继续",to:station)[0]
    rooted.finish(rootedRun,summary:"好",thread:UUID(),origin:wholeOrigin)
    expect(rooted.origin(for:station,on:.claude)?.checkpoint == "t2", "origin is handed over once")

    // The memory interface, used by tools the user opens directly.
    let program = cli.deletingLastPathComponent().appendingPathComponent(MemoryInterface.program)
    func call(_ engine: String, _ name: String, _ input: [String:Any], member: Bool = false) throws -> (text: String, failed: Bool, lines: [[String:Any]]) {
        let process = Process(), stdin = Pipe(), stdout = Pipe()
        process.executableURL = program
        process.arguments = ["--tool",engine,"--database",crowdedURL.path,"--home",temp.appendingPathComponent("home").path]
        // Simulate both tool modes independently of the test runner, using only the fixture database and home.
        process.environment = member ? [MemoryInterface.memberFlag:"1"] : [:]
        (process.standardInput,process.standardOutput) = (stdin,stdout)
        try process.run()
        let messages: [[String:Any]] = [
            ["jsonrpc":"2.0","id":1,"method":"initialize","params":["protocolVersion":"2025-06-18"]],
            ["jsonrpc":"2.0","method":"notifications/initialized"],
            ["jsonrpc":"2.0","id":2,"method":"tools/list"],
            ["jsonrpc":"2.0","id":3,"method":"tools/call","params":["name":name,"arguments":input]]]
        for message in messages { try stdin.fileHandleForWriting.write(contentsOf:JSONSerialization.data(withJSONObject:message) + Data([10])) }
        try stdin.fileHandleForWriting.close()
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let lines = data.split(separator:10).compactMap { try? JSONSerialization.jsonObject(with:Data($0)) as? [String:Any] }
        let result = lines.last?["result"] as? [String:Any]
        return ((result?["content"] as? [[String:Any]])?.first?["text"] as? String ?? "",result?["isError"] as? Bool ?? true,lines)
    }
    let here = ["project":sharedRoot.path]
    let hello = try call("claude","myteam_recall",here)
    expect(hello.lines.count == 3 && ((hello.lines[1]["result"] as? [String:Any])?["tools"] as? [Any])?.count == 3, "handshake lists three tools, notifications get no answer")
    expect(!hello.failed && hello.text.contains("共 120 条") && hello.text.contains("119长"), "a directly opened tool reads the shared memory")
    let openTeam = try TeamDatabase(url:crowdedURL)
    owing = try openTeam.load()
    do { let ok = try !call("cursor","myteam_remember",here.merging(["kind":"决策","text":"定价每月 29 元"]) { $1 }).failed; expect(ok, "a note can be left while Myteam is open") }
    do { let ok = try !call("codex","myteam_remember",here.merging(["kind":"决策","text":"定价每月 29 元"]) { $1 }).failed; expect(ok, "repeating it is harmless") }
    do { let ok = try call("codex","myteam_recall",here.merging(["query":"定价"]) { $1 }).text.contains("共 1 条"); expect(ok, "the next tool sees it at once, before Myteam does") }
    do { let ok = try call("codex","myteam_remember",here.merging(["kind":"约定","text":"密码：hunter2222"]) { $1 }).failed; expect(ok, "credentials are refused") }
    do { let ok = try call("codex","myteam_recall",["project":temp.appendingPathComponent("unknown").path]).failed; expect(ok, "unknown folders get nothing") }
    do { let ok = try call("codex","myteam_recall",here,member:true).failed; expect(ok, "silent for tasks sent by Myteam") }
    let earlierChat = try call("codex","myteam_conversation",["project":sharedRoot.path,"member":"记录员","before":50])
    let chat = try call("claude","myteam_conversation",here.merging(["member":"记录员"]) { $1 })
    expect(!chat.failed && chat.text.contains("共 120 轮") && earlierChat.text.contains("第 1 到 49 轮"), "a member's conversation can be read and paged")
    do { let ok = try call("claude","myteam_conversation",here).text.contains("读者"); expect(ok, "members are listed") }
    let arrived = try openTeam.inbox()
    expect(arrived.count == 1, "one note waiting")
    owing.projects.receive(arrived)
    owing.projects.receive(arrived)
    let afterNote = owing.projects.submit("继续",to:scribe)[0]
    owing.projects.finish(afterNote,summary:"好\n\(block)进度：接着做\n```",thread:codexSession)
    try openTeam.save(owing)
    do { let ok = try openTeam.inbox().isEmpty; expect(ok, "note taken in once") }
    owing = try TeamDatabase(url:crowdedURL).load()
    expect(owing.projects.memories.map(\.seq) == Array(1...122) && owing.projects.memories[120].text == "定价每月 29 元" && owing.projects.memories[120].engine == .cursor && owing.projects.memories[120].run == nil, "it joins the shared order and survives restart")
    expect(owing.projects.memoryBrief(for:readerRole)?.items.contains { $0.text == "定价每月 29 元" } == true, "members receive it with the next task")
    owing.projects.forget(owing.projects.memories[120])
    let cleaner = try TeamDatabase(url:crowdedURL)
    _ = try cleaner.load()
    try cleaner.save(owing)
    do { let ok = try call("codex","myteam_recall",here.merging(["query":"定价"]) { $1 }).text.contains("没有包含"); expect(ok, "a removed note is gone for every tool") }
    let installedCopy = temp.appendingPathComponent("bin/myteam-memory")
    expect(MemoryInterface.install(from:program,to:installedCopy) && MemoryInterface.install(from:program,to:installedCopy) && FileManager.default.isExecutableFile(atPath:installedCopy.path), "installed outside the versioned app")
    // What the user did in each tool directly becomes one record per project.
    let toolsHome = temp.appendingPathComponent("home")
    func transcript(_ path: String, _ rows: [[String:Any]]) throws {
        let file = toolsHome.appendingPathComponent(path)
        try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
        try rows.reduce(into:Data()) { $0 += try JSONSerialization.data(withJSONObject:$1,options:[.withoutEscapingSlashes]) + Data([10]) }.write(to:file)
    }
    func codexSay(_ role: String, _ text: String, _ time: String, _ phase: String? = nil) -> [String:Any] {
        var item: [String:Any] = ["type":"message","role":role,"content":[["type":role == "user" ? "input_text" : "output_text","text":text]]]
        item["phase"] = phase
        return ["type":"response_item","timestamp":"2026-12-0\(time):00.000Z","payload":item]
    }
    let sharedSlug = String(sharedRoot.path.unicodeScalars.map { $0.isASCII && CharacterSet.alphanumerics.contains($0) ? Character($0) : "-" })
    let directCodex = [codexSay("user","<environment_context>x</environment_context>","1T01:00"),codexSay("user","用 Codex 做登录","1T01:01"),
        codexSay("assistant","过程说明","1T01:02","commentary"),codexSay("assistant","登录做好了 password=abcd1234","1T01:03","final_answer")]
    let codexMeta: (String,Any) -> [String:Any] = { ["type":"session_meta","payload":["cwd":$0,"source":$1]] }
    try transcript(".codex/sessions/2026/12/01/rollout-a-11111111-1111-1111-1111-111111111111.jsonl",[codexMeta(sharedRoot.path,"cli")] + directCodex)
    try transcript(".codex/sessions/2026/12/01/rollout-b-11111111-1111-1111-1111-111111111112.jsonl",[codexMeta(sharedRoot.path,"cli")] + directCodex)
    try transcript(".codex/sessions/2026/12/01/rollout-c-11111111-1111-1111-1111-111111111113.jsonl",[codexMeta(sharedRoot.path,["subagent":"x"]),codexSay("user","助手任务","1T02:00"),codexSay("assistant","助手结果","1T02:01")])
    try transcript(".codex/sessions/2026/12/01/rollout-d-11111111-1111-1111-1111-111111111114.jsonl",[codexMeta(sharedRoot.path + "-other","cli"),codexSay("user","别的项目","1T02:00"),codexSay("assistant","不该出现","1T02:01")])
    try transcript(".codex/sessions/2026/12/01/rollout-e-11111111-1111-1111-1111-111111111115.jsonl",[codexMeta(sharedRoot.path,"exec"),codexSay("user","你是 Myteam 的 开发 角色","1T02:00"),codexSay("assistant","成员结果","1T02:01")])
    func claudeSay(_ role: String, _ content: Any, _ time: String, _ extra: [String:Any] = [:]) -> [String:Any] {
        ["type":role,"cwd":sharedRoot.path,"timestamp":"2026-12-0\(time):00.000Z","message":["role":role,"content":content]].merging(extra) { $1 }
    }
    try transcript(".claude/projects/\(sharedSlug)/22222222-2222-2222-2222-222222222222.jsonl",[
        claudeSay("user","用 Claude 改按钮<system-reminder>内部</system-reminder>","3T01:00"),claudeSay("assistant",[["type":"text","text":"先看看"]],"3T01:01"),
        claudeSay("user",[["type":"tool_result","content":"工具输出"]],"3T01:02"),claudeSay("user","压缩摘要","3T01:02",["isCompactSummary":true]),
        claudeSay("assistant",[["type":"text","text":"按钮改好了"]],"3T01:03")])
    try transcript(".cursor/projects/\(sharedSlug.drop { $0 == "-" })/agent-transcripts/s1/s1.jsonl",[
        ["role":"user","message":["content":[["type":"text","text":"<timestamp>Wednesday, Dec 2, 2026, 9:31 PM (UTC+8)</timestamp>\n<user_query>用 Cursor 写文档</user_query>"]]]],
        ["role":"assistant","message":["content":[["type":"text","text":"文档写好了"]]]]])
    let outsideTalk = ToolHistory(home:toolsHome).turns(in:sharedRoot.path)
    expect(outsideTalk.map(\.engine) == [.codex,.cursor,.claude] && outsideTalk.map(\.user) == ["用 Codex 做登录","用 Cursor 写文档","用 Claude 改按钮"], "three tools, one order, no copies, helpers or other projects")
    expect(outsideTalk[0].reply == "登录做好了 〔凭证已隐去〕" && outsideTalk[2].reply == "按钮改好了", "final replies only, credentials removed")
    let together = owing.projects.timeline(in:sharedRoot.path,direct:outsideTalk)
    expect(together.map(\.id) == Array(1...together.count) && together.filter { $0.member == nil }.count == 3 && together.contains { $0.member == "记录员" }, "members and direct work in one record")
    let missed = owing.projects.directTalk(for:readerRole,on:.cursor,from:outsideTalk)!
    expect(missed.count == 3, "a tool new to the member learns what happened elsewhere")
    expect(owing.projects.directTalk(for:scribe,on:.codex,from:outsideTalk) == nil, "work from before the member's last task is not repeated")

    // Another account: same conversation, new sessions.
    var moved = owing.projects
    moved.reconnect()
    expect(moved.roles[scribe]?.thread == nil && moved.handoff(for:scribe)?.count == moved.runs.filter { $0.employeeID == scribe.id }.count, "a new account receives the whole conversation")
    expect(moved.memoryBrief(for:scribe)?.items.isEmpty == false, "and the shared memory")

    // Another computer: files, team, memory and conversations travel in one file.
    let gitProject = temp.appendingPathComponent("带走 项目")
    try FileManager.default.createDirectory(at:gitProject.appendingPathComponent("源码"),withIntermediateDirectories:true)
    let gitInit = Process()
    (gitInit.executableURL,gitInit.arguments) = (URL(fileURLWithPath:"/usr/bin/env"),["git","init","-q",gitProject.path])
    try gitInit.run()
    gitInit.waitUntilExit()
    for (name,text) in [("源码/主.swift","let a = 1"),(".gitignore","build/\n.env\n"),(".env","KEY=1")] { try text.write(to:gitProject.appendingPathComponent(name),atomically:true,encoding:.utf8) }
    try FileManager.default.createDirectory(at:gitProject.appendingPathComponent("build"),withIntermediateDirectories:true)
    try "x".write(to:gitProject.appendingPathComponent("build/big.o"),atomically:true,encoding:.utf8)
    let homeDB = temp.appendingPathComponent("home-team.sqlite3")
    let homeTeam = try TeamDatabase(url:homeDB)
    var leaving = try homeTeam.load()
    var moverForm = seatForm("搬家",.codex)
    (moverForm.directory,moverForm.access) = (gitProject.path,.workspaceWrite)
    let mover = try leaving.projects.upsert(moverForm)
    let packing = leaving.projects.submit("写第一版",to:mover)[0]
    leaving.projects.finish(packing,summary:"第一版在 \(gitProject.path)/源码，旧版在 \(gitProject.path)2\n\n\(block)决策：用蓝色\n```",thread:codexSession)
    // Cards that Git ignores, media outside the project and reports in a folder with other things in it.
    try DeviceCard.create(in:gitProject,hosts:KnownHost.read("Host 机器甲\n HostName 10.0.0.2\n"),items:[])
    let moverCard = DeviceCard.load(gitProject)[0]
    try (moverCard.text + "\n密码：fake-Pw1!").write(to:moverCard.file,atomically:true,encoding:.utf8)
    let oldLibrary = StudioLibrary(folder:temp.appendingPathComponent("old-studio")), newLibrary = StudioLibrary(folder:temp.appendingPathComponent("new-studio"))
    var moverCampaign = Campaign()
    moverCampaign.title = "新品"
    let moverMedia = ["片.mp4","丢了.png"].map { StudioAsset(kind:.film,name:$0,owner:moverCampaign.id) }
    try Data("film".utf8).write(to:oldLibrary.prepare(moverMedia[0]))
    moverCampaign.assets = moverMedia
    let moverShelf = temp.appendingPathComponent("文稿")
    var moverRoutine = Routine()
    (moverRoutine.title,moverRoutine.task,moverRoutine.member,moverRoutine.folder) = ("晨报 2","查新闻",mover.id,moverShelf.path)
    // Reports saved by versions before results stayed in the chat.
    try FileManager.default.createDirectory(at:moverShelf,withIntermediateDirectories:true)
    for (name,text) in [("晨报 2","第一份"),("晨报 2 2","第二份")] {
        try text.write(to:moverShelf.appendingPathComponent("\(Routine.day(Date())) \(name).md"),atomically:true,encoding:.utf8)
    }
    moverRoutine.file = moverShelf.appendingPathComponent("\(Routine.day(Date())) 晨报 2.md").path
    try "私人".write(to:moverShelf.appendingPathComponent("日记.md"),atomically:true,encoding:.utf8)
    leaving.business = Business()
    leaving.business?.campaigns = [moverCampaign]
    leaving.business?.routines = [moverRoutine]
    let sealing = VaultKey()
    try homeTeam.startVault(sealing)
    try homeTeam.collect([Finding(.password,"fake-Pw2!",host:"10.0.0.2",port:"22",user:"root",source:.init(talk:nil,title:"手动",date:nil))],sealing)
    try homeTeam.save(leaving)
    let teamCopy = temp.appendingPathComponent("copy.sqlite3")
    try homeTeam.backup(to:teamCopy)
    let package = temp.appendingPathComponent("包.\(Migration.fileExtension)")
    let packed = try Migration.pack(team:teamCopy,projects:[gitProject.path:outsideTalk],media:moverMedia,library:oldLibrary,routines:[moverRoutine],to:package)
    expect(packed.devices == 1 && packed.exposed == ["机器甲"] && packed.media == 1 && packed.missingMedia == ["丢了.png"] && packed.reports == 2, "cards, media and reports are counted: \(packed)")
    expect(packed.projects == 1 && packed.conversations == 3 && packed.notIncluded == ["带走 项目/.env"], "ignored files are named, build output is not")
    let newPlace = temp.appendingPathComponent("新电脑")
    try FileManager.default.createDirectory(at:newPlace.appendingPathComponent("带走 项目"),withIntermediateDirectories:true)
    let newDB = temp.appendingPathComponent("new/team.sqlite3")
    let oldThere = try TeamDatabase(url:newDB)
    _ = try oldThere.load()
    let unpacked = try await Migration.restore(package,into:newPlace,database:Migration.pending(for:newDB),library:newLibrary)
    expect(unpacked.devices == 1 && unpacked.media == 1 && unpacked.reports == 2, "everything that left arrives")
    try Migration.adoptPending(for:newDB)
    let besides = try FileManager.default.contentsOfDirectory(atPath:newDB.deletingLastPathComponent().path)
    expect(besides.contains { $0.hasPrefix("team-before-restore") && $0.hasSuffix("sqlite3") } , "the previous team is kept")
    let arrivedDB = try TeamDatabase(url:newDB)
    let settled = try arrivedDB.load().projects
    let newRoot = newPlace.resolvingSymlinksInPath().appendingPathComponent("带走 项目 2").path
    expect(FileManager.default.fileExists(atPath:newRoot + "/源码/主.swift") && FileManager.default.fileExists(atPath:newRoot + "/.git/HEAD") && !FileManager.default.fileExists(atPath:newRoot + "/.env"), "files and Git history arrive beside an existing folder")
    let movedRole = settled.employees.first { $0.title == "搬家" }!
    expect(settled.roles[movedRole]?.directory == newRoot && settled.roles[movedRole]?.access == .workspaceWrite && settled.roles[movedRole]?.thread == nil, "the member works in the new folder")
    let arrivedBusiness = try arrivedDB.load().business!, arrivedRoutine = arrivedBusiness.routines![0]
    let newShelf = newPlace.resolvingSymlinksInPath().appendingPathComponent("文稿").path
    expect(arrivedRoutine.folder == newShelf && (try! String(contentsOfFile:arrivedRoutine.file!,encoding:.utf8)) == "第一份" && !FileManager.default.fileExists(atPath:newShelf + "/日记.md"), "daily tasks continue in a folder that exists here, without private files")
    expect(try! Data(contentsOf:newLibrary.url(arrivedBusiness.campaigns![0].assets![0])) == Data("film".utf8) && FileManager.default.fileExists(atPath:oldLibrary.url(moverMedia[0]).path), "films arrive and stay where they were")
    let arrivedCards = DeviceCard.load(URL(fileURLWithPath:newRoot)), arrivedSecret = try arrivedDB.credentials()[0]
    expect(arrivedCards.map(\.name) == ["机器甲"] && FileManager.default.fileExists(atPath:newRoot + "/设备运维/.gitignore") && DeviceCard.matches(arrivedSecret,in:arrivedCards).count == 1, "passwords find their machine again")
    expect(try! arrivedDB.secret(of:arrivedSecret.id,VaultKey(code:sealing.code)) == "fake-Pw2!" && (try? arrivedDB.secret(of:arrivedSecret.id,VaultKey())) == nil, "and open with the recovery code only")
    let carried = String(describing:settled.handoff(for:movedRole,on:.claude)!)
    expect(carried.contains("\(newRoot)/源码") && carried.contains("\(gitProject.path)2"), "conversation follows, similar paths stay as they were")
    expect(settled.memories(in:newRoot).map(\.text) == ["用蓝色"] && settled.memoryBrief(for:movedRole)?.items.count == 1, "shared memory follows")
    let movedDirect = try arrivedDB.movedTurns(in:newRoot)
    expect(movedDirect == outsideTalk, "conversations from all three tools follow")
    let broken = temp.appendingPathComponent("坏.myteampack")
    try "不是压缩包".write(to:broken,atomically:true,encoding:.utf8)
    do { _ = try await Migration.restore(broken,into:newPlace,database:temp.appendingPathComponent("no.sqlite3")); fatalError("restored garbage") } catch { checks += 1 }
    // "New session" restarts the tools, not the record. Replies from the first versions count as conversation.
    var fresh = settled
    fresh.configure(movedRole,engine:.codex,reset:true)
    expect(fresh.handoff(for:movedRole,on:.claude) == nil && fresh.timeline(in:newRoot,direct:[]).count == 1, "a fresh start keeps the record readable")
    let firstReport = Artifact(id:"old",role:movedRole,filename:"old.md",title:"报告",body:"Codex · \(newRoot)\n\n任务：第一问\n补充\n\n" + legacyText)
    let firstExchange = firstReport.exchange(in:newRoot,reply:String(legacyText.prefix(160)) + "…")!
    expect(firstExchange.task == "第一问\n补充" && firstExchange.reply == legacyText && firstReport.exchange(in:"/elsewhere",reply:"") == nil, "first-version reports yield the task and the whole reply")
    // Connecting the tools from inside the app, in a home folder of its own.
    let setupHome = temp.appendingPathComponent("setup-home")
    for folder in [".cursor",".codex"] { try FileManager.default.createDirectory(at:setupHome.appendingPathComponent(folder),withIntermediateDirectories:true) }
    let setup = ToolSetup(home:setupHome,program:installedCopy)
    let cursorSettings = setupHome.appendingPathComponent(".cursor/mcp.json")
    try #"{"mcpServers":{"other":{"url":"https://example.com/a"}},"keep":1}"#.write(to:cursorSettings,atomically:true,encoding:.utf8)
    let cursorRules = setupHome.appendingPathComponent(".cursor/cli-config.json")
    try #"{"permissions":{"allow":["Shell(ls)"],"deny":["Shell(rm)"]},"version":1}"#.write(to:cursorRules,atomically:true,encoding:.utf8)
    try "model = \"x\"\n".write(to:setupHome.appendingPathComponent(".codex/config.toml"),atomically:true,encoding:.utf8)
    for engine in Engine.localCases {
        guard let tool = engine.installed else { print("skipped connection check:",engine.rawValue); continue }
        expect(!setup.isConnected(engine), "\(engine.rawValue) starts unconnected")
        try await setup.connect(engine,tool:tool)
        try await setup.connect(engine,tool:tool)
        expect(setup.isConnected(engine), "\(engine.rawValue) connected without a terminal")
        expect(setup.isAllowed(engine), "\(engine.rawValue) may use the memory without asking each time")
    }
    let cursorAfter = try JSONSerialization.jsonObject(with:Data(contentsOf:cursorSettings)) as! [String:Any]
    // The connection check above runs only where Cursor is installed (not on CI runners).
    let cursorServers = Engine.cursor.installed == nil ? ["other"] : ["myteam","other"]
    expect((cursorAfter["mcpServers"] as? [String:Any])?.keys.sorted() == cursorServers && cursorAfter["keep"] as? Int == 1, "other Cursor settings stay")
    for engine in Engine.localCases {
        guard let tool = engine.installed else { continue }
        try await setup.disconnect(engine,tool:tool)
        expect(!setup.isConnected(engine), "\(engine.rawValue) disconnected again")
    }
    let rulesLeft = try JSONSerialization.jsonObject(with:Data(contentsOf:cursorRules)) as! [String:Any]
    expect((rulesLeft["permissions"] as? [String:[String]]) == ["allow":["Shell(ls)"],"deny":["Shell(rm)"]] && rulesLeft["version"] as? Int == 1 && !setup.isAllowed(.claude), "permissions return to what they were")
    let codexSettings = try String(contentsOf:setupHome.appendingPathComponent(".codex/config.toml"),encoding:.utf8)
    expect(codexSettings.contains("model = \"x\""), "other Codex settings stay")
    try "{ // 备注\n}".write(to:cursorSettings,atomically:true,encoding:.utf8)
    do { try await setup.connect(.cursor,tool:installedCopy); fatalError("rewrote an unreadable file") } catch { checks += 1 }
    let unreadable = try String(contentsOf:cursorSettings,encoding:.utf8)
    expect(unreadable == "{ // 备注\n}", "a file it cannot read is left alone")
    try await setup.install(.cursor,script:Data("#!/bin/bash\nmkdir -p ~/.local/bin && echo ok > ~/.local/bin/cursor-agent\n".utf8))
    expect(FileManager.default.fileExists(atPath:setupHome.appendingPathComponent(".local/bin/cursor-agent").path), "the installer runs for this user only")
    for bad in ["<html>","#!/bin/bash\nexit 3\n"] {
        do { try await setup.install(.cursor,script:Data(bad.utf8)); fatalError("accepted a bad installer") } catch { checks += 1 }
    }
    try FileManager.default.createDirectory(at: CursorChats.root.appendingPathComponent("project/ad258ad6-0e91-4155-92b8-c0daa7463cb6"), withIntermediateDirectories: true)
    let allowedReply = try await AgentClient(engine:.cursor,executable:cli,trusted:true,memoryProgram:offlineHelper,memoryHome:temp).run(Assignment(role:vision,instruction:"probe-only allowed-folder"),directory:temp.path,thread:UUID(uuidString:"ad258ad6-0e91-4155-92b8-c0daa7463cb6"))
    expect(allowedReply.text == "verified", "only a folder the user allowed is trusted")
    // Company information: each job gets its own part, leads go into the customer system, shared knowledge needs approval.
    let firmURL = temp.appendingPathComponent("firm.sqlite3")
    let firmDB = try TeamDatabase(url:firmURL)
    var firm = try firmDB.load()
    @MainActor func staff(_ name: String, _ job: String) throws -> Role {
        var form = EmployeeForm()
        (form.name,form.job,form.directory) = (name,job,sharedRoot.path)
        return try firm.projects.upsert(form)
    }
    let firmPromoter = try staff("市场-水箭","负责推广")
    let closer = try staff("销售-皮卡","负责成交")
    let chief = try staff("采购总监-算盘","负责采购")
    let engineer = try staff("研发-大黑","写代码")
    expect(chief.duty == "采购" && chief.shortName == "算盘", "a director does the same job")
    var firmCustomers: [Customer] = [], firmBook = Business()
    var mine = Customer()
    (mine.name,mine.need) = ("老客户","我写的需求")
    firmCustomers.append(mine)
    let leadReply = """
    找到 2 条线索。

    ```myteam-record
    登记：客户
    名称：left7410
    来源：V2EX
    链接：https://v2ex.com/t/1227847
    需求：跨 AI 检索会话
    下一步：请对方做 15 分钟访谈
    登记：客户
    名称：老客户
    需求：想要导出
    进展：在 V2EX 又提了一次
    金额：9999
    阶段：成交
    登记：反馈
    类型：产品需求
    客户：老客户
    内容：希望导出对话
    ```
    ```myteam-memory
    进度：已整理 V2EX 线索
    待办@销售：访谈 left7410
    约定@全部：不该被所有人看到
    公共@客户与定价：首选买家是独立开发者
    公共@随便：没有这个主题
    ```
    """
    @MainActor func settleFirm(_ role: Role, _ text: String, _ reply: String, memory: Bool = true) {
        let run = firm.projects.submit(text,to:role)[0]
        let brief = memory ? firm.projects.memoryBrief(for:role) : nil
        let line = Governance.file(reply,by:role,customers:&firmCustomers,business:&firmBook)
        firm.projects.finish(run,summary:reply,thread:firm.projects.roles[role]?.thread ?? UUID(),memory:brief,filed:line)
    }
    settleFirm(firmPromoter,"找线索",leadReply)
    guard case .report(_,let saidFound,_)? = firm.projects.events.last?.kind else { fatalError() }
    expect(saidFound.hasPrefix("找到 2 条线索。") && !saidFound.contains("```") && saidFound.contains("客户系统新增 left7410") && saidFound.contains("老客户"), "the chat says what was entered")
    expect(firmCustomers.count == 2 && firmCustomers[1].source == "V2EX" && firmCustomers[1].link == "https://v2ex.com/t/1227847" && firmCustomers[1].stage == .lead && firmCustomers[1].received == nil, "a lead reaches the customer system")
    expect(firmCustomers[0].need == "我写的需求" && firmCustomers[0].stage == .lead && firmCustomers[0].received == nil && firmCustomers[0].notes.last!.text.contains("想要导出"), "what the user wrote is never overwritten")
    expect(firmBook.issues.map(\.kind) == [.demand], "feedback reaches its system")
    _ = Governance.file(leadReply,by:firmPromoter,customers:&firmCustomers,business:&firmBook)
    expect(firmCustomers.count == 2 && firmCustomers[0].notes.count == 1 && firmBook.issues.count == 1 && firm.projects.memories.filter({ $0.isCompany && $0.pending }).count == 1, "the same reply twice adds nothing")
    do {
        var none: [Customer] = [], book = Business()
        let line = Governance.file(leadReply,by:chief,customers:&none,business:&book)
        expect(none.isEmpty && book.issues.isEmpty && line?.contains("没有登记权限") == true, "a job without the right cannot write")
    }
    @MainActor func seen(_ role: Role) -> [String] { firm.projects.memoryBrief(for:role)!.items.map(\.text) }
    expect(seen(closer) == ["访谈 left7410"] && seen(engineer).isEmpty && seen(chief).isEmpty, "only the addressed job gets it")
    expect(firm.projects.withheld(from:engineer) == 3, "what was withheld is counted")
    @MainActor func sheet(_ role: Role, _ task: String = "任务") throws -> String {
        var month = OperatingMonth()
        (month.revenue,month.costs,month.target) = (100,40,200)
        return try Governance.background(for:role,task:task,business:firmBook,customers:firmCustomers,month:month,company:firm.projects.companyMemories(for:role.duty))
    }
    do { let a = try sheet(closer), b = try sheet(engineer), c = try sheet(chief)
        expect(a.contains("left7410") && !a.contains("利润目标") && !b.contains("left7410") && b.contains("希望导出对话") && !c.contains("left7410"), "each job sees its own systems")
        expect(!a.contains("首选买家"), "a suggestion is not yet company knowledge") }
    do { let full = try sheet(closer,"跟进 老客户"); let brief = try sheet(closer); expect(full.contains("想要导出") && !brief.contains("想要导出"), "details come only for the customer the task names") }
    try firm.projects.approve(firm.projects.memories.first { $0.isCompany && $0.pending }!)
    for role in [firmPromoter,closer,chief,engineer] { let text = try sheet(role); expect(text.contains("首选买家是独立开发者"), "approved knowledge reaches \(role.duty)") }
    try await radarChecks(sales:closer,other:chief)
    try lessonChecks(root:sharedRoot)
    try await promptChecks(root:sharedRoot)
    firmBook.setLevel(.read,.customers,for:"采购")
    firmBook.setLevel(.write,.accounts,for:"采购")
    do { let text = try sheet(chief); expect(text.contains("left7410") && !text.contains("利润目标"), "the user changes access; accounts stay read only") }
    let todoSeq = firm.projects.memories.first { $0.text == "访谈 left7410" }!.seq
    settleFirm(closer,"访谈","谈完了\n```myteam-memory\n进度：访谈完成，愿意付费（替代 #\(todoSeq)、#1）\n```")
    expect(firm.projects.memories.first { $0.seq == todoSeq }!.retired && !firm.projects.memories[0].retired, "a member closes only what their job sees")
    settleFirm(engineer,"看看","好\n```myteam-memory\n无\n```")
    let note = firm.projects.memories.last!
    expect(note.text == "访谈完成，愿意付费" && seen(engineer).isEmpty, "engineering is past it")
    firm.projects.address(note,to:["研发"])
    expect(seen(engineer) == [note.text], "opened later, it still arrives")
    let skippedBrief = firm.projects.memoryBrief(for:engineer,skipping:[note.seq])!
    expect(skippedBrief.items.isEmpty && skippedBrief.omitted == 0, "left out this once")
    let skipRun = firm.projects.submit("再看看",to:engineer,skipping:[engineer.id:[note.seq]])[0]
    expect(skipRun.assignment.skipped == [note.seq], "the choice travels with the task")
    firm.projects.finish(skipRun,summary:"好\n```myteam-memory\n无\n```",thread:firm.projects.roles[engineer]!.thread,memory:skippedBrief)
    expect(seen(engineer) == [note.text], "and stays owed")
    try firm.projects.rewrite(note,as:"访谈完成，愿付 99 元")
    (firm.customers,firm.business) = (firmCustomers,firmBook)
    try firmDB.save(firm)
    let firmAgain = try TeamDatabase(url:firmURL).load()
    expect(zip(firmAgain.projects.memories,firm.projects.memories).allSatisfy { ($0.text,$0.retired,$0.hidden) == ($1.text,$1.retired,$1.hidden) && $0.readers == $1.readers } && firmAgain.projects.memories.count == firm.projects.memories.count, "memory keeps readers, edits and archive state after restart")
    expect(firmAgain.business == firmBook && firmAgain.customers == firmCustomers, "systems survive restart")
    do {
        var crowded = firm.projects
        for _ in 0..<7 { try crowded.add(String(repeating:"长",count:300), kind:.convention, project:ProjectMemory.company, readers:[]) }
        fatalError("limit ignored")
    } catch { expect(error.localizedDescription.contains("2000"), "company memory stays short") }
    let firmTool = MemoryInterface(engine:.claude,database:firmURL)
    let firmRecall = firmTool.answer(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"myteam_recall","arguments":{"project":"\#(sharedRoot.path)"}}}"#)!
    expect(firmRecall.contains("首选买家是独立开发者") && firmRecall.contains("愿付 99 元") && !firmRecall.contains("待办\\\",\\\"text\\\":\\\"访谈 left7410"), "directly opened tools get the same knowledge, without closed items")
}

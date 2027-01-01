import Foundation
import MyteamCore

@MainActor func scheduleChecks() throws {
    try checkSecretaryCalendar()
    reportChecks()
    let calendar = Calendar.current
    let today = calendar.startOfDay(for: Date())
    let tomorrow = calendar.date(byAdding: .day, value: 1, to: today)!
    let yesterday = calendar.date(byAdding: .day, value: -1, to: today)!
    let todayTodo = Todo("今日回访", due: today)
    let tomorrowTodo = Todo("明日回访", due: tomorrow)
    var done = Todo("完成", due: today)
    done.done = today
    var routine = Routine()
    routine.title = "财报"
    routine.task = "核对财报"
    routine.days = [calendar.component(.weekday, from: today)]
    routine.folder = FileManager.default.temporaryDirectory.path
    var earlier = Routine()
    earlier.at = 60
    var paused = Routine()
    paused.paused = true
    var legacy = Todo("旧失败提醒", due: today)
    legacy.routine = routine.id
    var book = Business()
    book.todos = [todayTodo, tomorrowTodo, Todo("未安排"), done, legacy]
    var office = Workspace(live: true)
    var form = EmployeeForm()
    form.directory = FileManager.default.currentDirectoryPath
    form.name = "小夏"
    form.job = "销售"
    let member = try office.upsert(form)
    try attentionChecks(office, member: member)
    routine.member = member.id
    book.routines = [routine, earlier, paused]

    func agenda(_ date: Date) -> DailyAgenda {
        DailyAgenda(day: date, business: book, workspace: office, now: today, calendar: calendar)
    }
    expect(agenda(today).todos == [todayTodo] && agenda(tomorrow).todos == [tomorrowTodo],
           "date selection excludes completed, undated and legacy routine todos")
    expect(agenda(today).routines == [earlier, routine] && agenda(tomorrow).routines == [earlier],
           "agenda respects weekdays, pause and time order")
    expect(agenda(today).count == 3, "agenda total counts each scheduled item once")

    let first = office.submit("回访", to: member)[0]
    office.submit("回访", to: member)
    let queued = office.roles[member]!.pending[0]
    expect(Set(agenda(today).tasks.map(\.id)) == [first.id, queued.id] && agenda(tomorrow).tasks.isEmpty,
           "current and queued assignments appear only on today's agenda")
    office.handOver(first, from: .codex, to: .cursor)
    expect(agenda(today).tasks.count == 2, "engine handover does not create another agenda task")
    office.finish(first, summary: "第一份结果", started: yesterday)
    office.stop(queued, reason: "已停止", started: today)
    expect(agenda(yesterday).tasks.first?.record?.id == first.id && agenda(today).tasks.map(\.id) == [queued.id],
           "finished assignments use the date they started, including overnight runs")
    expect(office.taskReply(for: first.id) == "第一份结果" && office.taskReply(for: queued.id) == "已停止",
           "two identical instructions open the exact reply for their own run")
    let scheduled = office.begin(&routine, now: today)[0]
    expect(agenda(today).tasks.map(\.id) == [queued.id], "running routine has a single calendar entry")
    office.finish(scheduled, summary: "日报", started: today)
    expect(agenda(today).tasks.map(\.id) == [queued.id], "completed routine stays outside the one-off task list")

    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    routine.folder = folder.path
    book.routines = [routine]
    office.settle(scheduled, reply: "日报", problem: nil, in: &book, now: today)
    routine = book.routines![0]
    expect(routine.savedDay != nil && routine.reportFile(on: today) == nil &&
           office.routineTasks(routine, on: tomorrow, in: book).isEmpty,
           "a day without a report never shows the previous success")
    var old = Routine()
    old.file = folder.path + "/\(Routine.day(today)) 财报.md"
    expect(old.reportFile(on: today) != nil && old.reportFile(on: yesterday) == nil,
           "file-only reports require a matching date prefix")

    let eventCount = office.events.count
    try book.annotate(scheduled.id, text: "  私人批注  ")
    expect(book.feedback(for: scheduled.id).first?.text == "私人批注" && office.events.count == eventCount,
           "a personal annotation has no dispatch or chat event")
    routine.task = "更新后的财报要求"
    let rerun = office.begin(&routine, now: today)[0]
    book.routines = [routine]
    let waiting = try office.askAbout(scheduled.id, question: "说明依据", in: &book)
    let question = office.roles[member]!.pending[0]
    expect(waiting.isEmpty && book.feedback(for: scheduled.id).last?.questionRun == question.id &&
           question.assignment.readOnly == true && question.assignment.role == member &&
           question.assignment.context?.contains("日报") == true && question.assignment.context?.contains("私人批注") == false,
           "a queued question carries only its result to the original member, read-only")
    office.finish(rerun, summary: "第二版", started: today)
    office.settle(rerun, reply: "第二版", problem: nil, in: &book, now: today)
    routine = book.routines![0]
    office.finish(question, summary: "依据见附件", started: today)
    let attempts = office.routineTasks(routine, on: today, in: book)
    expect(attempts.map(\.id) == [rerun.id, scheduled.id] && book.feedback(for: rerun.id).isEmpty &&
           agenda(today).tasks.map(\.id) == [queued.id], "reruns keep separate discussions without extra agenda rows")
    let follow = try office.askAbout(scheduled.id, question: "再解释一下", in: &book)[0]
    expect(follow.assignment.context?.contains("依据见附件") == true &&
           follow.assignment.context?.contains("第二版") == false && follow.assignment.context?.contains("私人批注") == false,
           "follow-ups use the selected revision and its own earlier answers")
    office.finish(follow, summary: "补充说明", started: today)
    let direct = try office.askAbout(first.id, question: "有回复吗？", in: &book)[0]
    expect(direct.assignment.context?.contains("第一份结果") == true, "one-off tasks have result discussions too")
    office.finish(direct, summary: "有", started: today)
    do {
        _ = try office.askAbout(queued.id, question: "失败记录", in: &book)
        expect(false, "a stopped job cannot be quoted as a successful result")
    } catch is ClientError { expect(book.feedback(for: queued.id).isEmpty, "failed questions leave no pending message") }

    routine.retry = tomorrow
    let overnight = office.begin(&routine, now: tomorrow)[0]
    office.finish(overnight, summary: "跨日重试", started: tomorrow)
    book.routines = [routine]
    office.settle(overnight, reply: "跨日重试", problem: nil, in: &book, now: tomorrow)
    routine = book.routines![0]
    expect(office.routineTasks(routine, on: tomorrow, in: book).isEmpty && routine.reportFile(on: tomorrow) == nil &&
           office.routineTasks(routine, on: today, in: book).first?.id == overnight.id,
           "an overnight retry belongs to its original schedule day")
    routine.paused = true
    routine.title = "已改名"
    routine.day = Routine.day(tomorrow)
    book.routines = [routine]
    expect(agenda(today).routines == [routine] && agenda(tomorrow).routines.isEmpty &&
           routine.savedDay.map { calendar.isDate($0, inSameDayAs: today) } == true && routine.reportFile(on: tomorrow) == nil,
           "pausing or rescheduling preserves past results on their own day")
    let reports = office.reportEntries(in: book)
    expect(agenda(today).latestAttempts[routine.id]?.id == overnight.id &&
           agenda(tomorrow).latestAttempts[routine.id] == nil,
           "calendar status uses the same revision and original day as the report reader")
    expect(reports.first(where: { $0.id == scheduled.id })?.isReport == false &&
           reports.first(where: { $0.id == first.id })?.isReport == false &&
           reports.first(where: { $0.id == question.id })?.isReport == false,
           "plain scheduled replies and follow-ups remain searchable without filling the board")
    var sample = office, sampleBook = book
    let structured = sample.submit("汇总", to: member)[0]
    sample.finish(structured, summary: "## **经营分析** 本月\n本月交付完成。")
    let table = sample.submit("比较", to: member)[0]
    sample.finish(table, summary: "|月份|订单|\n|---|---|\n|12|3|")
    let longQuestion = try sample.askAbout(first.id, question: "请补充", in: &sampleBook)[0]
    sample.finish(longQuestion, summary: "## 补充\n说明")
    expect(!Workspace.ReportEntry.structured("帮忙修改 README.md") &&
           !Workspace.ReportEntry.structured(String(repeating: "详细说明", count: 900)) &&
           ["md", "html", "docx", "xlsx", "canvas"].allSatisfy { Workspace.ReportEntry.structured("[下载](分析.\($0))") },
           "long conversations stay inline and document links qualify for the file board")
    let classified = sample.reportEntries(in: sampleBook)
    expect(classified.first(where: { $0.id == structured.id })?.title == "经营分析 本月" &&
           classified.first(where: { $0.id == structured.id })?.isReport == true &&
           classified.first(where: { $0.id == table.id })?.isReport == false &&
           classified.first(where: { $0.id == longQuestion.id })?.isReport == false,
           "structured replies appear under reports unless they belong to a discussion")
    expect(reports.first?.id == overnight.id && reports.first.map { calendar.isDate($0.day, inSameDayAs: today) } == true &&
           routine.savedDay.map { calendar.isDate($0, inSameDayAs: today) } == true &&
           !reports.contains(where: { $0.id == queued.id }) && reports.contains(where: { $0.id == scheduled.id }),
           "report board keeps completed revisions and the dispatch date, excluding failures")
    var archive = Archive()
    archive.live = true
    archive.projects = office
    archive.business = book
    let url = folder.appendingPathComponent("schedule.sqlite")
    let db = try TeamDatabase(url: url)
    _ = try db.load()
    try db.save(archive)
    let reopened = try TeamDatabase(url: url).load()
    let saved = reopened.business!
    expect(saved.feedback(for: scheduled.id).map(\.text) == ["私人批注", "说明依据", "再解释一下"] &&
           reopened.projects.taskReply(for: question.id) == "依据见附件" &&
           reopened.projects.routineTasks(routine, on: today, in: saved).map(\.id) == [overnight.id, rerun.id, scheduled.id],
           "SQLite reload keeps dispatch date, annotations and answers")
}

@MainActor private func reportChecks() {
    let finance = ReportSeries.extract([
        ["财务指标", "2026 Q3", "2025 Q3", "同比变化"],
        ["收入", "1,855.2", "517.5", "增长"],
        ["毛利润", "850.7", "-951.2", "转正"],
        ["成本", "1,004.5", "未披露", "—"]
    ], unit: ReportSeries.statedUnit("单位为万美元。"))
    expect(finance.count == 2 && finance[0].unit == "万美元" && !finance[0].isTrend &&
           finance[0].points.map(\.value) == [517.5, 1855.2] && finance[0].change?.hasSuffix("%") == true,
           "two dated columns exclude commentary and missing observations, retain units and sort dates")
    expect(finance[1].change?.hasSuffix("万美元") == true && finance[1].points.first?.value == -951.2,
           "negative baseline uses absolute change")
    let market = ReportSeries.extract([["月份", "份额", "订单（笔）"], ["2026-12", "18%", "40"],
                                       ["2026-10", "10%", "0"], ["2026-11", "15%", "0"]])
    expect(market.count == 2 && market[0].isTrend && market[0].change == "+3 个百分点" &&
           market[1].change == "+40笔", "chronological series distinguish percentage points and zero baseline")
    expect(ReportSeries.extract([["季度","收入"], ["Q1","1"], ["Q2","2"], ["Q4","4"]]).first?.isTrend == false,
           "uneven time intervals stay as comparisons")
    let costs = ReportSeries.extract([["分类", "成本"], ["物料", "30万元"], ["运输", "7万元"], ["合计", "37万元"]])
    expect(costs.first?.points.count == 2 && costs.first?.chronological == false && costs.first?.change == nil,
           "cost categories exclude the total and do not imply a trend")
    expect(ReportSeries.extract([["指标", "2025", "2026"], ["收入", "9亿元", "1万美元"]]).isEmpty &&
           ReportSeries.extract([["指标", "2025", "2025"], ["收入", "1", "2"]]).isEmpty &&
           ReportSeries.extract([["时间", "收入"], ["2025", "8"], ["2026", "—"]]).isEmpty &&
           ReportSeries.extract([["季度", "指标"], ["Q1"], ["Q2","10"]]).isEmpty,
           "unsafe comparisons and malformed rows stay as original tables")
}

@MainActor private func attentionChecks(_ source: Workspace, member: Role) throws {
    var office = source
    var book = Business()
    func ask(_ text: String) -> Decision {
        let run = office.submit("准备方案", to: member)[0]
        let fence = "```"
        office.finish(run, summary: "请确认。\n\(fence)myteam-ask\n问题：\(text)\n选项：可以\n\(fence)")
        return office.openDecisions.last!
    }
    let ordinary = ask("不紧急，可以改成周报吗？")
    let blocked = ask("采用哪种交付方案？")
    let urgent = ask("是否立即补做今天的财报？")
    let later = ask("是否更新模板？")
    let decisionAgenda = DailyAgenda(day: Date(), business: book, workspace: office)
    expect(decisionAgenda.tasks.compactMap { decisionAgenda.pendingDecisions[$0.id] } == [later.id, urgent.id, blocked.id, ordinary.id],
           "four identical assignments by one member link to four distinct questions")
    let asked = [ordinary, blocked, urgent, later].map { office.asking($0)?.id }
    expect(Set(asked.compactMap { $0 }).count == 4 && Workspace.asking(later, in: office.events.filter { $0.id != asked[3] }) == nil,
           "each question sits under its own reply, and a question without its reply is not placed in the chat")
    func plain(_ text: String, _ options: [String] = []) -> Bool {
        Decision.asksGoAhead(text, options: options)
    }
    expect(plain("要把“低成本标定仪器”落成一份方向文档吗？") && plain("是否需要现在发布？") && !plain("要发周报吗？", ["发", "不发"])
           && !plain("目标客户是谁？") && !plain("要用方案 A 还是方案 B？") && !plain("你有预算吗？"),
           "one-click yes is offered only for a plain go-ahead question")
    var project = try Initiative(goal: "核查日报交付计划")
    let run = UUID()
    project.started(.research, by: member, run: run)
    project.asked(run, question: blocked.id)
    book.initiatives = [project]
    let failed = RoutineNotice(routine: UUID(), title: "日报", problem: "中断", tries: 3)
    var handled = failed
    handled.handled = true
    book.routineNotices = [failed, handled]
    // Members' suggestions for the whole company wait for the user. Approved memories are not events.
    var shared = Workspace(live: true)
    shared.propose("补充规则", topic: .rules, by: member)
    shared.propose("另一条规则", topic: .rules, by: member)
    try shared.add("已批准", kind: .convention, project: ProjectMemory.company, readers: [])
    func events() -> [AttentionEvent] {
        AttentionEvent.pending(decisions: office.decisions, business: book, proposals: [.setBackup([member])], memories: shared.memories)
    }
    let items = events()
    expect(items.map(\.priority) == [.urgent, .urgent, .high, .normal, .normal, .suggestion, .suggestion, .suggestion],
           "blocked and urgent decisions precede failures, ordinary questions and suggestions")
    expect(items[0].id == AttentionEvent.question(blocked, blocked: true).id &&
           items[3].id == AttentionEvent.question(ordinary, blocked: false).id &&
           items[4].id == AttentionEvent.question(later, blocked: false).id,
           "older questions lead within each priority and negated urgency stays ordinary")
    expect(Set(items.map(\.id)).count == items.count && items.map(\.id) == events().map(\.id),
           "distinct events with identical text keep independent stable pages")
    office.dismiss(blocked)
    _ = try office.answer(urgent, with: "可以")
    book.routineNotices = nil
    expect(events().map(\.id) == Array(items.dropFirst(3)).map(\.id),
           "completed, dismissed and cleared events leave the deck in priority order")
}

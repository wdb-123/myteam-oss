import Foundation
import MyteamCore

@MainActor func routineChecks() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/New_York")!
    func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))! }
    var item = Routine()
    (item.title, item.task, item.member, item.folder) = ("财报/简报", "检查新财报", "x", "/tmp/a")
    expect(!item.due(at(16, 8, 29), calendar: calendar) && item.due(at(16, 8, 30), calendar: calendar) && item.due(at(16, 23), calendar: calendar), "due from the set minute on")
    item.day = Routine.day(at(16, 9), calendar: calendar)
    expect(!item.due(at(16, 23), calendar: calendar) && !item.due(at(17, 8), calendar: calendar) && item.due(at(20, 9), calendar: calendar), "once a day, missed days are skipped")
    item.days = [2, 3, 4, 5, 6]
    expect(!item.due(at(19, 9), calendar: calendar) && item.due(at(21, 9), calendar: calendar), "weekends off")
    item.paused = true
    expect(!item.due(at(21, 9), calendar: calendar), "paused")
    // The Mac alternates between two zones; the task keeps its own and runs once per day there.
    let york = calendar.timeZone, shanghai = TimeZone(identifier: "Asia/Shanghai")!
    var china = calendar
    china.timeZone = shanghai
    for home in [york, shanghai] {
        var steady = Routine()
        (steady.at, steady.zone) = (570, home.identifier)
        var runs: [Date] = []
        for minute in stride(from: 0, to: 4 * 1_440, by: 10) {
            let now = at(16, 0).addingTimeInterval(Double(minute) * 60)
            let mac = (minute / 300).isMultiple(of: 2) ? calendar : china
            if steady.due(now, calendar: mac) { runs.append(now); steady.day = steady.today(now, calendar: mac) }
        }
        let own = steady.clock(calendar)
        expect(Set(runs.map { Routine.day($0, calendar: own) }).count == runs.count, "once per day in \(home.identifier): \(runs)")
        expect(runs.dropFirst().allSatisfy { own.component(.hour, from: $0) == 9 && own.component(.minute, from: $0) == 30 } && (4...5).contains(runs.count), "always at its own time")
    }
    // A task from before zones were kept: last run 20:51 on the 16th in New York, saved as the 17th in China.
    var travel = Routine()
    travel.at = 570
    (travel.day, travel.began, travel.offset) = ("2026-12-17", at(16, 20, 51), 8)
    var toChina = travel
    travel.pin(to: york)
    toChina.pin(to: shanghai)
    expect(travel.day == "2026-12-16" && travel.zone == york.identifier && travel.offset == nil, "the last run counts for the day it fell on")
    expect(toChina.day == "2026-12-17", "the same zone keeps the day")
    expect(!travel.due(at(16, 23), calendar: china) && !travel.due(at(17, 9, 29), calendar: china) && travel.due(at(17, 9, 30), calendar: china), "neither repeats nor drops a day")
    var stopped = Routine()
    (stopped.day, stopped.began, stopped.zone) = ("2026-12-17", at(16, 9), york.identifier)
    stopped.pin(to: shanghai)
    expect(stopped.day == "2026-12-17", "a day the owner skipped stays skipped")
    travel.retry = at(16, 22, 10)
    expect(!travel.due(at(16, 22, 9), calendar: calendar) && travel.due(at(16, 22, 10), calendar: calendar), "a failed run is due again")
    let kept = try? JSONDecoder().decode(Routine.self, from: Data(#"{"id":"7F221735-5120-446C-9CA8-ABF7D355383D","title":"a","task":"b","at":570,"days":[],"web":true,"folder":"/x","paused":false,"day":"2026-12-16"}"#.utf8))
    expect(kept?.retry == nil && kept?.day == "2026-12-16", "daily tasks saved by 0.18.0 open")
    var late = Routine()
    late.settle(at(16, 12), calendar: calendar)
    expect(late.day == "2026-12-16", "a task saved after its hour starts the next day")
    var early = Routine()
    early.settle(at(16, 7), calendar: calendar)
    expect(early.day == nil, "a task saved before its hour still runs today")
    func read(_ text: String) -> RoutineRequest? { RoutineRequest(text) }
    for (text, time, days) in [("每天早上8点半让财务整理财报", 510, []), ("每个工作日 18:05 给我汇总进度", 1085, [2,3,4,5,6]), ("每周一和周四上午十点让市场写一篇文章", 600, [2,5]),
                               ("每周一、三、五下午三点一刻帮我检查库存", 915, [2,4,6]), ("每晚九点帮我看一下待办", 1260, []), ("以后每天给我准备一份行业新闻", 510, []),
                               ("设一个定时任务，二十点十五分汇总销售", 1215, []), ("能不能每天中午12点帮我查竞品？可以吗？", 720, [])] as [(String, Int, [Int])] {
        let got = read(text)
        expect(got?.at == time && got?.days == days, "read as a daily task: \(text) -> \(String(describing: got))")
    }
    let said = read("你这样，你让财务总监 每天定时的给我准备一个 AI4S 相关 生物制药相关的 上市公司财报。 专门做一个文件夹哈。 这是每日定时任务 ，文件需要放在哪里呢 ？ 这个每日待办 ？")
    expect(said?.web == true && said?.guessed == true && said?.title.contains("AI4S") == true, "the sentence this came from: \(String(describing: said))")
    for text in ["每天的销售额怎么看？", "我每天都很忙", "帮我写一篇文章", "取消每天的财报任务", "每天活跃用户是多少？", "我有三点建议，帮我改一下首页", "把每日任务的按钮改大一点", "每天的报表写详细一点"] {
        expect(read(text) == nil, "an ordinary message: \(text) -> \(String(describing: read(text)))")
    }
    expect(read("每天9点帮我整理销售，存到 ~/Documents/销售，谢谢")?.folder?.hasSuffix("/Documents/销售") == true, "a folder in the sentence is used")
    let old = try? JSONDecoder().decode(Business.self, from: Data(#"{"products":[],"issues":[],"purchases":[],"batches":[],"todos":[]}"#.utf8))
    expect(old != nil && old?.routines == nil, "records without daily tasks open")
    var noticeBook = Business()
    var failed = Routine()
    (failed.title, failed.task, failed.member, failed.folder, failed.problem, failed.tries) = ("财报简报", "查财报", "x", "/tmp/report", "成员中途停止，未生成结果", 3)
    noticeBook.todos = [Todo("手工待办"), { var todo = Todo("旧失败提醒"); todo.routine = failed.id; return todo }()]
    noticeBook.remind(failed, now: at(16, 10))
    expect(noticeBook.userTodos.map(\.text) == ["手工待办"] && noticeBook.routineNotices?.count == 1 && noticeBook.routineNotices?.first?.problem == failed.problem, "failed routine goes to notices, old todo is hidden")
    noticeBook.remind(failed, now: at(16, 11))
    expect(noticeBook.routineNotices?.count == 1, "repeated failures update one notice")
    noticeBook.clearRoutineNotice(for: failed.id)
    expect(noticeBook.routineNotices?.isEmpty == true, "successful retry clears the routine notice")
    noticeBook.routineNotices = nil
    noticeBook.todos = [{ var todo = Todo("迁移失败提醒"); todo.routine = failed.id; return todo }()]
    noticeBook.routines = [failed]
    noticeBook.migrateRoutineTodos(now: at(16, 12))
    expect(noticeBook.todos?.isEmpty == true && noticeBook.routineNotices?.count == 1, "legacy routine todo migrates to a notice")
    let restoredNoticeBook = try? JSONDecoder().decode(Business.self, from: JSONEncoder().encode(noticeBook))
    expect(restoredNoticeBook?.routineNotices == noticeBook.routineNotices, "routine notices survive restart")
    let dated = Todo("客户回访", created: at(16, 8), due: at(20, 15), calendar: calendar)
    expect(dated.isDue(on: at(20, 9), calendar: calendar) && !dated.isDue(on: at(21, 9), calendar: calendar), "todo belongs to its selected calendar day")
    let keptDate = try? JSONDecoder().decode(Todo.self, from: JSONEncoder().encode(dated))
    expect(keptDate?.due == dated.due, "todo due date survives restart")
    // Results stay in the chat: no folder is needed, and the next run is given the last result that says something.
    do {
        var team = Workspace(live: true), book = Business(), form = EmployeeForm()
        (form.name, form.job, form.directory) = ("财务-可达鸭", "财务", FileManager.default.currentDirectoryPath)
        let member = try team.upsert(form)
        var daily = Routine()
        (daily.title, daily.task, daily.member) = ("财报简报", "检查新财报", member.id)
        try daily.validate()
        let long = "第一期：" + String(repeating: "营收增长。", count: 60)
        for (reply, carried) in [(long + "\n\n```myteam-memory\n待办：补核附注\n```", "这是第一次执行"), ("没有新内容（已查：交易所公告）", "第一期："), ("没有新内容（已查：官网）", "第一期：")] {
            let run = team.begin(&daily)[0]
            expect(run.assignment.context?.contains(carried) == true, "previous result: \(carried)")
            expect(run.assignment.context?.contains("不要生成文件") == true && run.assignment.context?.contains("正文只写一行") == true, "chat only, one line without news")
            book.routines = [daily]
            team.finish(run, summary: reply, started: Date())
            team.settle(run, reply: reply, problem: nil, in: &book)
            daily = book.routines![0]
            expect(daily.file == nil && daily.savedDay != nil && daily.problem == nil, "delivered without a file")
        }
        expect(team.memories.count == 1 && team.memories[0].project == Routine.shelf("财报简报"), "notes are kept under the daily task, none for a day without news")
        expect(team.visibleMemories(for: member).count == 1, "its member still has them")
        let chat = team.submit("看下附注", to: member)[0]
        team.finish(chat, summary: "好\n\n```myteam-memory\n决策：只看合并报表\n```")
        expect(team.memories.last?.project == form.directory, "ordinary work stays in the project")
    } catch { expect(false, "daily results in the chat: \(error)") }
    routineCommandChecks()
    do { try memberRoutineChecks() } catch { expect(false, "member routines: \(error)") }
    do { try routineRetryChecks() } catch { expect(false, "routine retry checks: \(error)") }
}

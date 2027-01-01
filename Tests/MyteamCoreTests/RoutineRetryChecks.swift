import Foundation
import MyteamCore
import MyteamExecution
import MyteamRoutines

/// Why daily tasks stop, and the one automatic retry. The messages are the ones the owner's runs ended with.
@MainActor func routineRetryChecks() throws {
    let seen: [(String, StopCause)] = [
        ("等待 Codex 超时，请检查网络后再试。", .unresponsive),
        ("Codex 一直没有回应，可能连不上网络。（Codex：Reconnecting... 1/5 (Selected model is at capacity. Please try a different model.)）", .unresponsive),
        ("Codex 启动后未返回首条事件。请先检查 macOS 是否有待处理的文件访问弹窗，再检查工具登录和网络。", .unresponsive),
        ("Codex 已开始执行，但长时间没有新进度，请检查工具状态。", .unresponsive),
        ("Codex 退出（1）。本机 CLI 登录态不可用。", .signedOut),
        ("Cage · 请在 Cage 配置网络并通过出口检查。不会改用本机直连。", .setup),
        ("Codex 退出（1）。请检查 CLI 登录、网络或项目权限。", .failed),
        ("未能读取公开技能原文，本次没有评测。", .failed),
        ("Codex 额度已用完。在员工「编辑」里设置备用引擎并授权，以后会自动接手。", .quota),
        ("上次退出时未收到结果，未自动重发", .interrupted),
        ("中途停下了，没有做完", .interrupted),
        ("没有返回正文", .noReply),
        ("负责的成员已不在团队里", .setup),
    ]
    for (text, cause) in seen {
        expect(StopCause.classify(text) == cause, "stop reason: \(text) -> \(StopCause.classify(text))")
    }
    expect(StopCause.cancelled(note: nil, byOwner: false) == .interrupted && StopCause.cancelled(note: nil, byOwner: true) == .owner
           && StopCause.cancelled(note: "", byOwner: false) == .owner && StopCause.cancelled(note: "改由研发处理。", byOwner: false) == .replaced,
           "quitting is an interruption, the stop button and the member card are the owner's")
    expect(StopCause.allCases.allSatisfy { !$0.what.isEmpty && !$0.advice.isEmpty }, "every reason says what happened and what to do")
    expect(Set(StopCause.allCases.filter(\.transient)) == [.interrupted, .unresponsive, .network, .noReply, .failed], "only transient causes retry")

    // The rule on its own: one retry after a short pause, never after a manual stop or a sign-in problem.
    let now = Date(timeIntervalSinceReferenceDate: 820_000_000)
    var once = Routine()
    once.title = "财报简报"
    once.again(now, cause: .unresponsive)
    expect(once.retry == now.addingTimeInterval(Double(Routine.pauses[0]) * 60) && once.tries == 1 && Routine.pauses == [5]
           && once.failureNote?.contains("5 分钟后自动重试一次") == true, "a transient failure retries once after five minutes")
    once.again(now, cause: .unresponsive)
    expect(once.retry == nil && once.tries == 2 && once.failureNote?.contains("自动重试后仍未完成") == true, "a failed retry is reported, not repeated")
    for cause in [StopCause.owner, .replaced, .signedOut, .quota, .setup] {
        var item = Routine()
        item.again(now, cause: cause)
        expect(item.retry == nil && item.cause == cause, "no retry: \(cause)")
    }
    var stopped = Routine()
    stopped.again(now, cause: .owner)
    expect(stopped.failureNote == nil, "a manual stop gets no extra chat note")

    // End to end through the run result, the minute tick and the database.
    let folder = try makeDatabaseTestFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    var state = Archive()
    state.live = true
    var form = EmployeeForm()
    (form.name, form.job, form.directory) = ("财务-可达鸭", "财务", folder.path)
    let member = try state.projects.upsert(form)
    func routine(_ title: String) -> Routine {
        var item = Routine()
        (item.title, item.task, item.member, item.folder, item.at) = (title, "查财报", member.id, folder.appendingPathComponent(title).path, 0)
        return item
    }
    var book = Business()
    // The other two already count as handed out today, so the minute tick only ever starts the first one's retry.
    let waiting = [routine("手动停止"), routine("退出中断")].map { var item = $0; item.day = Routine.day(Date()); return item }
    book.routines = [routine("财报简报")] + waiting
    state.business = book
    func item(_ i: Int) -> Routine { state.business!.routines![i] }
    func fail(_ i: Int, _ result: RunResult) -> Bool {
        guard let run = state.beginRoutine(item(i).id)?.first else { return false }
        _ = result.apply(to: &state, run: run, started: Date())
        return true
    }
    let hang = RunResult.failure(message: "Codex 一直没有回应，可能连不上网络。", cancelled: false, stopNote: nil, engine: nil, files: nil)
    expect(fail(0, hang), "the daily task starts")
    let first = item(0)
    expect(first.retry != nil && first.cause == .unresponsive && first.tries == 1 && first.run == nil, "first failure schedules the retry")
    expect(state.projects.runs.last?.reason == .unresponsive, "the run keeps its reason")
    let said = state.projects.events.compactMap { if case .clarify(let text) = $0.kind { text } else { nil } }
    expect(said.last?.contains("「财报简报」没有完成：AI 工具长时间没有回应。5 分钟后自动重试一次") == true, "the chat says a retry is coming: \(said.last ?? "")")
    expect(state.business?.routineNotices?.isEmpty != false, "no failure notice while a retry is pending")
    let retried = state.tickRoutines(at: first.retry!.addingTimeInterval(1))
    expect(retried?.count == 1, "the retry starts by itself")
    if let run = retried?.first { _ = hang.apply(to: &state, run: run, started: Date()) }
    let second = item(0)
    expect(second.retry == nil && second.tries == 2 && state.business?.routineNotices?.count == 1, "the failed retry becomes a notice")
    // An hour later, but never past midnight: after 23:00 that would be a new day, when every daily task is due again.
    let endOfDay = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: Date()))!.addingTimeInterval(-1)
    expect(state.tickRoutines(at: min(first.retry!.addingTimeInterval(3_600), endOfDay))?.isEmpty != false && item(0).run == nil, "never a third automatic run")

    expect(fail(1, .failure(message: "", cancelled: true, stopNote: nil, engine: nil, files: nil, byOwner: true)), "the second task starts")
    expect(item(1).retry == nil && item(1).cause == .owner && state.projects.runs.last?.reason == .owner, "the member card's stop is never retried")
    expect(fail(2, .failure(message: "", cancelled: true, stopNote: nil, engine: nil, files: nil)), "the third task starts")
    expect(item(2).retry != nil && item(2).cause == .interrupted && state.projects.runs.last?.reason == .interrupted, "quitting mid-run retries once")

    let brief = DailyAgenda(day: Date(), business: state.business!, workspace: state.projects).brief(day: Date(), workspace: state.projects)
    expect(brief.count == 3 && brief.map(\.label).first?.hasPrefix("未完成：AI 工具长时间没有回应") == true
           && brief.last.map { if case .retrying = $0.state { true } else { false } } == true, "今日简报: \(brief.map(\.label))")

    let db = try TeamDatabase(url: folder.appendingPathComponent("team.sqlite3"))
    try db.save(state)
    let loaded = try db.load()
    expect(loaded.projects.runs.map(\.reason) == state.projects.runs.map(\.reason) && loaded.business?.routines?.map(\.cause) == state.business?.routines?.map(\.cause),
           "reasons survive a restart")
}

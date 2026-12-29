import Foundation
import MyteamCore
import MyteamRoutines

/// The owner can pause, resume, delete or stop a scheduled task from the chat or the card.
@MainActor func routineCommandChecks() {
    var report = Routine(), watch = Routine()
    (report.title, report.task, report.member, report.folder) = ("财报简报", "查财报", Role.xdec.id, "/tmp/a")
    (watch.title, watch.task, watch.member, watch.folder) = ("夹爪巡检", "看日志", Role.gripper.id, "/tmp/b")
    let list = [report, watch], team = [Role.xdec, Role.gripper]
    func read(_ text: String, _ items: [Routine] = list) -> RoutineCommand? { RoutineCommand.read(text, routines: items, team: team) }

    expect(read("暂停财报简报的定时任务") == .apply(.pause, [report.id]), "pause by name")
    expect(read("把夹爪巡检删掉") == .apply(.delete, [watch.id]), "delete by name without the word 定时任务")
    expect(read("取消夹爪控制的每日任务") == .apply(.pause, [watch.id]), "by member")
    expect(read("所有定时任务都先停掉") == .apply(.pause, [report.id, watch.id]), "all of them")
    if case .clarify? = read("取消定时任务") {} else { expect(false, "two candidates are asked about") }
    var paused = report; paused.paused = true
    expect(read("恢复财报简报", [paused, watch]) == .apply(.resume, [report.id]), "resume")
    var running = report; running.run = UUID()
    expect(read("停掉这次财报简报的定时任务", [running, watch]) == .apply(.stopOnce, [report.id]), "stop the run in progress")
    if case .clarify? = read("怎么取消定时任务？") {} else { expect(false, "a how-to question gets a hint") }
    for text in ["财报简报里取消汇率那一节", "让阿维把服务器上的定时任务删掉", "每天早上8点让财务整理财报", "帮我写财报简报的结尾", "继续"] {
        expect(read(text) == nil, "left to the router: \(text) -> \(String(describing: read(text)))")
    }
    expect(RoutineCommand.read("暂停定时任务", routines: [], team: team) == nil, "nothing to control")

    var book = Business()
    running.retry = Date(); running.problem = "x"
    book.routines = [running, watch]
    book.remind(running)
    book.controlRoutines([report.id], .pause)
    let after = book.routines?.first
    expect(after?.paused == true && after?.run == nil && after?.retry == nil && after?.problem == nil && book.routineNotices?.isEmpty == true,
           "pausing clears the run so the stop is not filed as a failure or retried")
    book.controlRoutines([report.id], .resume)
    expect(book.routines?.first?.paused == false, "resumed")
    book.controlRoutines([watch.id], .delete)
    expect(book.routines?.map(\.id) == [report.id], "deleted")
}

import Foundation
import MyteamCore

package struct AgentAnswer {
    var isolated = false
    let engine: Engine
    let reply: AgentReply
    let sync: CodexDelta?
    let origin: OriginHistory?
    let memory: MemoryBrief?
    let files: [String]?
    var skillRun: SkillRun?
    var measured = false
}

package enum RunResult {
    case reply(AgentAnswer)
    case simulation(String)
    /// Scheduled-task changes the member asked for, applied by the application after the run is saved.
    package var routineChanges: [MemberRoutines.Change] {
        if case .reply(let answer) = self { answer.reply.routineChanges } else { [] }
    }
    /// `byOwner` marks a stop from the member card, which has no note but must not be retried.
    case failure(message: String, cancelled: Bool, stopNote: String?, engine: Engine?, files: [String]?, byOwner: Bool = false)

    /// Complete a run and its dependent records in the same snapshot. Only the
    /// application decides when to save and start the returned work.
    package func apply(to archive: inout Archive, run: Run, started: Date) -> (next: Run?, project: UUID?, thread: UUID?) {
        var next: Run?
        var project: UUID?
        var thread: UUID?
        switch self {
        case .simulation(let text):
            next = archive.demo.finish(run, summary: text)
        case .reply(let answer):
            if !answer.isolated, answer.engine.supportsLinkedHistory, run.assignment.readOnly != true {
                thread = answer.reply.thread
            }
            if answer.measured, archive.projects.roles[run.assignment.role]?.current?.id == run.id {
                if archive.business == nil { archive.business = Business() }
                archive.business?.trackMemory(run, usage: answer.reply.memoryUsage, tokens: answer.reply.usage,
                                              project: answer.skillRun?.projectID)
            }
            if let usage = answer.skillRun {
                if archive.business == nil { archive.business = Business() }
                archive.business?.track(usage)
            }
            let filed = answer.isolated ? nil : archive.fileReply(answer.reply.text, from: run)
            next = archive.projects.finish(run, summary: answer.reply.text, on: answer.engine, thread: answer.reply.thread,
                                           sync: answer.sync, origin: answer.origin, memory: answer.memory, started: started,
                                           files: answer.files, filed: filed, isolated: answer.isolated,
                                           proposals: answer.reply.proposals)
            if var book = archive.business, book.routines?.contains(where: { $0.run == run.id }) == true {
                archive.projects.settle(run, reply: answer.reply.text, problem: nil, in: &book)
                archive.business = book
            }
            if var items = archive.business?.initiatives {
                project = archive.projects.settle(run, in: &items)
                if items != archive.business?.initiatives { archive.business?.initiatives = items }
            }
        case let .failure(message, cancelled, stopNote, engine, files, byOwner):
            let cause = cancelled ? StopCause.cancelled(note: stopNote, byOwner: byOwner) : StopCause.classify(message)
            var team = archive.live ? archive.projects : archive.demo
            var book = archive.business
            let routine = book?.routines?.contains(where: { $0.run == run.id }) == true
            let dropped = team.roles[run.assignment.role]?.pending ?? []
            if cancelled, let note = stopNote {
                let changed = files?.count ?? 0
                let details = changed > 0 ? "停止前工作区有 \(changed) 个文件变动，没有自动还原，可在「公司信息 › 执行记录」查看。" : ""
                next = team.halt(run, reason: "已停止。" + details + note, on: engine, started: started, files: files, cause: cause)
            } else {
                // A daily task explains itself in its own note, with the retry.
                let reason = cancelled ? (cause == .interrupted ? "已停止：\(cause.what)。" : "已停止")
                    : "失败：\(message)" + (routine ? "" : "\n\(cause.what)。\(cause.advice)")
                team.stop(run, reason: reason, on: engine, started: started, files: files, cause: cause)
            }
            if routine, var routines = book {
                team.settle(run, reply: nil, problem: cancelled ? "已停止" : message, cause: cause, in: &routines)
                book = routines
            }
            // "停止任务和队列" also drops waiting daily tasks; the owner meant those too.
            if cause == .owner, stopNote == nil, var routines = book {
                for queued in dropped where routines.routines?.contains(where: { $0.run == queued.id }) == true {
                    team.settle(queued, reply: nil, problem: "已停止", cause: .owner, in: &routines)
                }
                if routines != book { book = routines }
            }
            if archive.live { archive.projects = team } else { archive.demo = team }
            if book != archive.business { archive.business = book }
            archive.refreshInitiatives()
        }
        return (next, project, thread)
    }
}

private extension Archive {
    mutating func fileReply(_ reply: String, from run: Run) -> String? {
        guard projects.roles[run.assignment.role]?.current?.id == run.id else { return nil }
        var (list, book) = (customers ?? [], business ?? Business())
        let role = projects.employees.first { $0 == run.assignment.role } ?? run.assignment.role
        guard let line = Governance.file(reply, by: role, customers: &list, business: &book) else { return nil }
        if list != (customers ?? []) { customers = list }
        if book != (business ?? Business()) { business = book }
        return line
    }
}

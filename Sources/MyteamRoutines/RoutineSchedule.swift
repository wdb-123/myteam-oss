import Foundation
import MyteamCore

extension Archive {
    /// A minute check updates interrupted runs and claims all due occurrences
    /// in one snapshot. An idle clock never queues a write.
    package mutating func tickRoutines(at now: Date) -> [Run]? {
        guard live, var book = business, let list = book.routines, !list.isEmpty else { return nil }
        var changed = false
        // Tasks saved before zones were kept take the one the Mac is on now.
        if list.contains(where: { $0.zone == nil }) {
            for i in list.indices where list[i].zone == nil { book.routines?[i].pin(to: .current) }
            business = book
            changed = true
        }
        if list.contains(where: { $0.run != nil }) {
            projects.refresh(&book, now: now)
            if book != business {
                business = book
                changed = true
            }
        }
        var started: [Run] = []
        for item in book.routines ?? [] where item.due(now) {
            if let runs = beginRoutine(item.id, now: now) {
                started += runs
                changed = true
            }
        }
        return changed ? started : nil
    }

    /// Read the current occurrence by ID. A panel may still hold an older
    /// value after the timer started a run or the owner was changed.
    package mutating func beginRoutine(_ id: UUID, now: Date = Date()) -> [Run]? {
        guard live, let i = business?.routines?.firstIndex(where: { $0.id == id }),
              var item = business?.routines?[i], item.run == nil else { return nil }
        let runs = projects.begin(&item, now: now)
        business?.routines?[i] = item
        if item.problem != nil { business?.remind(item, now: now) }
        return runs
    }

    package mutating func saveRoutine(_ routine: Routine, source: String?, now: Date = Date()) throws {
        var item = routine
        if item.zone == nil { item.zone = business?.routines?.first { $0.id == item.id }?.zone ?? TimeZone.current.identifier }
        item.settle(now)
        var book = business ?? Business()
        var list = book.routines ?? []
        if let i = list.firstIndex(where: { $0.id == item.id }) {
            // It may have run while the form was open.
            var current = list[i]
            let moved = current.zone != item.zone
            if moved, let zone = item.zone.flatMap(TimeZone.init(identifier:)) { current.pin(to: zone) }
            (item.run, item.file, item.problem, item.day) = (current.run, current.file, current.problem, current.day ?? item.day)
            item.cause = current.cause
            item.fileDay = current.fileDay
            (item.began, item.offset, item.since, item.tries, item.retry) = (current.began, current.offset, current.since, current.tries, current.retry)
            if moved { item.settle(now) }
            list[i] = item
        } else { list.append(item) }
        book.routines = list
        try book.validate()
        business = book
        if let source {
            if projectDraft.trimmingCharacters(in: .whitespacesAndNewlines) == source { projectDraft = "" }
            projects.recordRoutine(source, item)
        }
    }

    package mutating func retryRoutine(_ notice: RoutineNotice, now: Date = Date()) throws -> [Run]? {
        guard live, var book = business,
              let n = book.routineNotices?.firstIndex(where: { $0.id == notice.id && !$0.handled }) else { return nil }
        book.routineNotices?[n].handled = true
        let id = notice.routine
        if let i = book.routines?.firstIndex(where: { $0.id == id && $0.run == nil }) {
            book.routines?[i].retry = nil
            book.routines?[i].problem = nil
            book.routines?[i].cause = nil
            book.routines?[i].tries = nil
        }
        try book.validate()
        business = book
        return beginRoutine(id, now: now) ?? []
    }

    package mutating func askAboutResult(_ run: UUID, question: String) throws -> [Run] {
        var book = business ?? Business()
        let runs = try projects.askAbout(run, question: question, in: &book)
        business = book
        return runs
    }
}

extension Business {
    package mutating func toggleRoutine(_ id: UUID) {
        guard let index = routines?.firstIndex(where: { $0.id == id }) else { return }
        routines?[index].paused.toggle()
        routines?[index].settle()
    }

    /// The run each one had is left to the caller to stop. Clearing it first keeps the stop
    /// from being filed as a failure or retried.
    package mutating func controlRoutines(_ ids: [UUID], _ action: RoutineCommand.Action, now: Date = Date()) {
        for id in ids {
            if action == .delete {
                routines?.removeAll { $0.id == id }
                clearRoutineNotice(for: id)
                continue
            }
            guard let i = routines?.firstIndex(where: { $0.id == id }), var item = routines?[i] else { continue }
            switch action {
            case .resume:
                item.paused = false
                item.settle(now)
            case .pause, .stopOnce:
                if action == .pause { item.paused = true }
                item.run = nil
                (item.retry, item.problem, item.cause, item.tries) = (nil, nil, nil, nil)
                if item.day == nil || action == .stopOnce { item.day = item.today(now) }
                clearRoutineNotice(for: id)
            case .delete: break
            }
            routines?[i] = item
        }
    }

    /// Changes a member asked for with myteam_routines, limited to the member's own tasks.
    /// Returns one line per change for the chat, and the runs the caller must stop.
    package mutating func applyMemberRoutines(_ changes: [MemberRoutines.Change], member: String, now: Date = Date()) -> (notes: [String], halted: [UUID]) {
        var notes: [String] = []
        var halted: [UUID] = []
        for change in changes.prefix(MemberRoutines.changeLimit) {
            let current = change.id.flatMap { id in routines?.first { $0.id == id && $0.member == member } }
            let name = "「\(current?.title ?? change.title ?? "")」"
            do {
                switch change.action {
                case .add:
                    var item = Routine()
                    item.member = member
                    try fill(&item, with: change)
                    item.pin(to: .current)
                    item.settle(now)
                    try item.validate()
                    routines = (routines ?? []) + [item]
                    notes.append("新建了\(name)：\(item.rhythm) \(item.timeLabel)，结果直接发在对话里。")
                case .update:
                    guard var item = current, let i = routines?.firstIndex(where: { $0.id == item.id }) else { throw ClientError("不是 TA 负责的任务") }
                    try fill(&item, with: change)
                    item.settle(now)
                    try item.validate()
                    routines?[i] = item
                    notes.append("修改了\(name)：现在是\(item.rhythm) \(item.timeLabel)\(item.paused ? "，仍在暂停" : "")。")
                case .pause, .resume, .stop, .delete:
                    guard let item = current else { throw ClientError("不是 TA 负责的任务") }
                    let action: RoutineCommand.Action = switch change.action {
                    case .pause: .pause
                    case .resume: .resume
                    case .stop: .stopOnce
                    default: .delete
                    }
                    if action == .stopOnce, item.run == nil { throw ClientError("这一次没有在做") }
                    if action != .resume, let run = item.run { halted.append(run) }
                    controlRoutines([item.id], action, now: now)
                    notes.append("\(action.verb)\(name)。")
                }
            } catch {
                notes.append("没能处理\(name)：\(error.localizedDescription)")
            }
        }
        return (notes, halted)
    }

    private func fill(_ item: inout Routine, with change: MemberRoutines.Change) throws {
        if let title = change.title { item.title = title }
        if let task = change.task { item.task = task }
        if let time = change.time {
            guard let at = MemberRoutines.minutes(time) else { throw ClientError("时间不对") }
            item.at = at
        }
        if let days = change.days { item.days = days.count == 7 ? [] : Array(Set(days)).sorted() }
        if let web = change.web { item.web = web }
    }

    package mutating func ignoreRoutineNotice(_ id: UUID) {
        guard let i = routineNotices?.firstIndex(where: { $0.id == id }) else { return }
        routineNotices?[i].handled = true
    }
}

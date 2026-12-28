import Foundation
import MyteamCore

extension Archive {
    /// A minute check updates interrupted runs and claims all due occurrences
    /// in one snapshot. An idle clock never queues a write.
    package mutating func tickRoutines(at now: Date) -> [Run]? {
        guard live, var book = business, let list = book.routines, !list.isEmpty else { return nil }
        var changed = false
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
        item.settle(now)
        var book = business ?? Business()
        var list = book.routines ?? []
        if let i = list.firstIndex(where: { $0.id == item.id }) {
            // It may have run while the form was open.
            let current = list[i]
            (item.run, item.file, item.problem, item.day) = (current.run, current.file, current.problem, current.day ?? item.day)
            item.cause = current.cause
            item.fileDay = current.fileDay
            (item.began, item.offset, item.since, item.tries, item.retry) = (current.began, current.offset, current.since, current.tries, current.retry)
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

    package mutating func ignoreRoutineNotice(_ id: UUID) {
        guard let i = routineNotices?.firstIndex(where: { $0.id == id }) else { return }
        routineNotices?[i].handled = true
    }
}

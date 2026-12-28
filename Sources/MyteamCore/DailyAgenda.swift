import Foundation

/// A calendar view of existing work. Reading an agenda never creates or starts a task.
public struct DailyAgenda {
    public struct Task: Identifiable {
        public let id: UUID
        public let assignment: Assignment
        public let record: RunRecord?
    }

    public let routines: [Routine]
    public let tasks: [Task]
    public let latestAttempts: [UUID: Task]
    public let pendingDecisions: [UUID: UUID]
    public let todos: [Todo]
    public var count: Int { routines.count + tasks.count + todos.count }

    public init(day: Date, business: Business, workspace: Workspace, now: Date = Date(), calendar: Calendar = .current) {
        let weekday = calendar.component(.weekday, from: day)
        let key = Routine.day(day, calendar: calendar)
        var dispatched = Set<UUID>()
        func visibleRoutines() -> [Routine] {
            (business.routines ?? []).filter {
                dispatched.contains($0.id) || (!$0.paused && ($0.days.isEmpty || $0.days.contains(weekday)))
            }.sorted { $0.at < $1.at }
        }
        todos = business.userTodos.filter { $0.done == nil && $0.isDue(on: day, calendar: calendar) }.sorted(by: Todo.earlier)

        // A dispatch carries the original run IDs. Alternate engine attempts have
        // separate audit records, and daily runs already have their own routine row.
        var records: [UUID: RunRecord] = [:]
        var pending: [UUID: UUID] = [:]
        let open = workspace.openDecisions
        let openIDs = Set(open.map(\.id))
        latestAttempts = workspace.routineHistory(business.routines ?? [], on: key, in: business).compactMapValues(\.first)
        guard let interval = calendar.dateInterval(of: .day, for: day) else {
            routines = visibleRoutines()
            pendingDecisions = [:]
            tasks = []
            return
        }
        for record in workspace.runs {
            let date = record.started ?? record.finished
            if date >= interval.start && date < interval.end { records[record.id] = record }
        }
        let today = calendar.isDate(day, inSameDayAs: now)
        var active: [Task] = []
        var history: [Task] = []
        let questions = Set((business.resultFeedback ?? []).compactMap(\.questionRun))
        let routineRuns = Set(latestAttempts.values.map(\.id))
        for event in workspace.events.reversed() {
            if let run = event.run, !open.isEmpty, records[run] != nil || routineRuns.contains(run) {
                if let ids = event.decisionIDs {
                    pending[run] = ids.first(where: openIDs.contains)
                } else if case .report(let role, let text, _) = event.kind, text.contains("**等你决定：** ") {
                    // Legacy reports only have the inline notice. Require the same project and exact question.
                    pending[run] = open.first { item in
                        guard item.employeeID == role.id, item.project == event.routing?.directory else { return false }
                        let notice = HireRequest(question: item.question)?.notice ?? CapabilityRequest(question: item.question)?.notice ?? item.question
                        return text.components(separatedBy: "**等你决定：** ").dropFirst().contains { $0.trimmingCharacters(in: .whitespacesAndNewlines) == notice }
                    }?.id
                }
            }
            if let stamp = event.routineOccurrence, stamp.day == key { dispatched.insert(stamp.id) }
            guard let ids = event.runs, case .dispatch(let assignments) = event.kind else { continue }
            for (id, task) in zip(ids, assignments) {
                if questions.contains(id) || (event.automatic == true && task.readOnly == true) { continue }
                if let record = records[id] {
                    history.append(Task(id: id, assignment: task, record: record))
                } else if today, workspace.progress(of: id, by: task.role) != nil {
                    active.append(Task(id: id, assignment: task, record: nil))
                }
            }
        }
        routines = visibleRoutines()
        pendingDecisions = pending
        tasks = active + history
    }
}

public extension Workspace {
    func taskReply(for id: UUID) -> String? {
        guard case let .report(_, text, file)? = events.last(where: { $0.run == id })?.kind else { return nil }
        return file?.fullReply(for: text) ?? text
    }
}

/// One line of 今日简报: where each of the day's daily tasks stands.
public struct BriefLine: Identifiable, Equatable, Sendable {
    public enum State: Equatable, Sendable { case done, running, queued, retrying(Date), failed(StopCause?), upcoming, starting }
    public let routine: Routine
    public let state: State
    /// The run whose result to open, when there is one.
    public let run: UUID?
    public var id: UUID { routine.id }

    public var label: String {
        switch state {
        case .done: "已完成"
        case .running: "运行中"
        case .queued: "排队中"
        case .retrying(let at): "\(at.formatted(date: .omitted, time: .shortened)) 自动重试"
        case .failed(let cause): "未完成：" + (cause?.what ?? routine.problem ?? "没有生成结果")
        case .upcoming: "\(routine.time) 开始"
        case .starting: "即将开始"
        }
    }
}

public extension DailyAgenda {
    /// Reads only what the agenda already holds; never touches files.
    func brief(day: Date, workspace: Workspace, now: Date = Date(), calendar: Calendar = .current) -> [BriefLine] {
        let key = Routine.day(day, calendar: calendar)
        return routines.map { routine in
            let task = latestAttempts[routine.id]
            let state: BriefLine.State
            if let task, task.record == nil, let progress = workspace.progress(of: task.id, by: task.assignment.role) {
                state = progress == .queued ? .queued : .running
            } else if routine.day == key, routine.problem != nil {
                state = routine.retry.map { .retrying($0) } ?? .failed(routine.cause)
            } else if task?.record?.outcome == .completed || routine.reportFile(on: day) != nil {
                state = .done
            } else if let record = task?.record, record.outcome == .stopped {
                state = .failed(record.reason)
            } else {
                let minute = calendar.component(.hour, from: now) * 60 + calendar.component(.minute, from: now)
                state = calendar.isDate(day, inSameDayAs: now) && minute >= routine.at ? .starting : .upcoming
            }
            return BriefLine(routine: routine, state: state, run: task?.id)
        }
    }
}

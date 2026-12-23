import MyteamRoutines
import Foundation
import MyteamCore

extension DemoStore {
    var routineForm: Routine? {
        get { routineSession.form }
        set { routineSession.form = newValue }
    }
    var routineText: String? {
        get { routineSession.sourceText }
        set { routineSession.sourceText = newValue }
    }
    var reportEntries: [Workspace.ReportEntry] { routineSession.reports(in: workspace, business: business) }
    var routines: [Routine] { business.routines ?? [] }
    var routineNotices: [RoutineNotice] { (business.routineNotices ?? []).filter { !$0.handled } }

    func keepTime() async { await routineSession.keepTime(tick: tick) }

    func tick(_ now: Date = Date()) {
        guard plan == nil else { return }
        radarTick(now)
        guard !routines.isEmpty else { return }
        commitRuns { $0.tickRoutines(at: now) }
    }

    func perform(_ routine: Routine, now: Date = Date()) {
        guard routine.run == nil else { return }
        commitRuns { $0.beginRoutine(routine.id, now: now) }
    }

    func ignoreRoutineNotice(_ notice: RoutineNotice) { edit { $0.ignoreRoutineNotice(notice.id) } }
    func toggleRoutine(_ id: UUID) { edit { $0.toggleRoutine(id) } }
    func removeRoutine(_ id: UUID) { edit { $0.routines?.removeAll { $0.id == id } } }

    func editRoutine(_ notice: RoutineNotice) {
        routineForm = routines.first { $0.id == notice.routine }
    }

    func retryRoutine(_ notice: RoutineNotice) {
        commitRuns { try $0.retryRoutine(notice) }
    }

    func askAboutResult(_ run: UUID, question: String) throws {
        guard live, !locked, plan == nil else { throw ClientError("当前无法派发，请稍后再试。") }
        guard let record = workspace.runs.last(where: { $0.id == run }),
              let role = workspace.employees.first(where: { $0.id == record.employeeID }),
              let state = workspace.roles[role], !state.isCached else { throw ClientError("原负责人不在岗。") }
        guard status[state.engine] == "已登录" else { throw ClientError("请先登录 \(state.engine.rawValue)。") }
        _ = try context(for: state)
        try dispatchRuns { try $0.askAboutResult(run, question: question) }
    }

    /// Fills the form from one sentence, whoever it is addressed to.
    func routineForm(_ text: String) -> Routine? {
        let words = question(text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard live, attachments.isEmpty, text != asTask else { return nil }
        return routineSession.makeForm(words, recipient: groupFilter, team: workspace)
    }

    /// The user says it is a one-time task after all.
    func routineAsTask() {
        guard let text = routineText else { return }
        (routineForm, routineText) = (nil, nil)
        asTask = text
        send()
    }

    func saveRoutine(_ routine: Routine) throws {
        guard canEditTeam else { throw ClientError("当前无法编辑经营记录。") }
        let source = routineForm?.id == routine.id ? routineText : nil
        try commit { try $0.saveRoutine(routine, source: source) }
        if source != nil { routineText = nil }
    }
}

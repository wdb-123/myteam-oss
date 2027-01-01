import MyteamRoutines
import Foundation
import MyteamCore

extension AppStore {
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
        for plugin in plugins { plugin.tick(self, now: now) }
        guard !routines.isEmpty else { return }
        commitRuns { $0.tickRoutines(at: now) }
    }

    func perform(_ routine: Routine, now: Date = Date()) {
        guard routine.run == nil else { return }
        commitRuns { $0.beginRoutine(routine.id, now: now) }
    }

    func ignoreRoutineNotice(_ notice: RoutineNotice) { edit { $0.ignoreRoutineNotice(notice.id) } }
    func toggleRoutine(_ id: UUID) { controlRoutines([id], routines.first { $0.id == id }?.paused == true ? .resume : .pause) }
    func removeRoutine(_ id: UUID) { controlRoutines([id], .delete) }

    /// Pause, resume, delete or stop the occurrence in progress. A running or queued run is stopped too.
    func controlRoutines(_ ids: [UUID], _ action: RoutineCommand.Action) {
        let halting = action == .resume ? [] : routines.filter { ids.contains($0.id) && $0.run != nil }
        do { try updateBusiness { $0.controlRoutines(ids, action) } }
        catch { warning = error.localizedDescription; return }
        for item in halting {
            if let run = item.run, let role = workspace.employees.first(where: { $0.id == item.member }) { stop(run, by: role) }
        }
    }

    /// What a member asked for with myteam_routines, applied once its reply is in. Only its own tasks change.
    func applyMemberRoutines(_ changes: [MemberRoutines.Change], from run: Run) {
        guard live, let role = workspace.employees.first(where: { $0.id == run.assignment.role.id }) else { return }
        var outcome: (notes: [String], halted: [UUID]) = ([], [])
        do { try updateBusiness { outcome = $0.applyMemberRoutines(changes, member: role.id) } }
        catch { warning = "\(role.shortName) 想修改定时任务，但没有保存：\(error.localizedDescription)"; return }
        for id in outcome.halted where id != run.id { stop(id, by: role) }
        guard !outcome.notes.isEmpty else { return }
        let note = "\(role.title)修改了定时任务：\n" + outcome.notes.map { "- " + $0 }.joined(separator: "\n") + "\n可在员工卡片的定时任务里查看或改回。"
        do { try commit { $0.projects.recordRoutineNote(note) } } catch { warning = error.localizedDescription }
    }

    /// "暂停财报简报的定时任务" in the chat. Members' own chats only see their tasks.
    func routineCommand(_ text: String) -> RoutineCommand? {
        guard live, canEditTeam else { return nil }
        let member = groupFilter.flatMap { $0 == workspace.secretary ? nil : $0 }
        let list = member.map { role in routines.filter { $0.member == role.id } } ?? routines
        return RoutineCommand.read(text, routines: list, team: member.map { [$0] } ?? workspace.employees)
    }

    func apply(_ command: RoutineCommand, said text: String) {
        switch command {
        case .clarify(let reason):
            if personalOnly { secretaryHint = reason; focusSecretary += 1 } else { warning = reason }
        case .apply(let action, let ids):
            let names = routines.filter { ids.contains($0.id) }.map { "「\($0.title)」" }.joined(separator: "、")
            controlRoutines(ids, action)
            let next: String = switch action {
            case .stopOnce: "定时安排不变，下次照常执行。"
            case .pause: "之后不会再自动执行。要恢复，对我说「恢复\(names)」，或在员工卡片的定时任务里点 ⋯ → 继续。"
            case .resume: "会按原来的时间继续执行。"
            case .delete: "已经存好的结果文件都还在。"
            }
            let note = "\(action.verb)\(names)。\(next)"
            do { try commit { $0.projects.recordRoutineCommand(text, note: note) } } catch { warning = error.localizedDescription }
            draft = ""
            if personalOnly { secretaryHint = note; focusSecretary += 1 }
        }
    }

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

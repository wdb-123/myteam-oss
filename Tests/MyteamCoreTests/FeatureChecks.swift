import Foundation
import MyteamChat
import MyteamCore
import MyteamEmployees
import MyteamExecution

/// Exercise the modules without SwiftUI, a database or an installed CLI.
@MainActor func checkFeatureBoundaries() async throws {
    let chat = ChatSession()
    let directory = EmployeeDirectory()
    var state = Archive()
    state.live = true
    var form = EmployeeForm()
    form.name = "小雨"
    form.unit = .marketing
    form.job = "市场"
    form.words = "海报"
    form.directory = FileManager.default.currentDirectoryPath
    let member = try directory.save(form, decision: nil, in: &state).role
    chat.select(member, live: true)
    let choice = ModelChoice(engine: .codex)
    chat.chooseModel(choice, in: state.projects)
    chat.edit("演示草稿", live: false, personal: false) {}
    chat.edit("@小雨 做海报", live: true, personal: false) {}
    chat.write(to: &state)
    var edit = EmployeeForm(role: member, state: state.projects.roles[member]!)
    edit.name = "小雪"
    let (renamed, reset) = try directory.save(edit, decision: nil, in: &state)
    chat.apply(state)
    expect(!reset && chat.model(in: state.projects) == choice, "rename keeps the model")
    expect(chat.recipient(in: state.projects)?.title == "小雪", "recipient uses a stable employee ID")
    expect(chat.draft(live: true) == "@小雪 做海报" && chat.draft(live: false) == "演示草稿", "rename updates only the live mention")
    expect(directory.roster(in: state.projects).contains(renamed), "roster tracks active employees")
    let normalized = try ChatInput.message("＠小雪", recipient: nil, active: state.projects.active,
                                           hasReferences: false, hasAttachments: true)
    expect(normalized == "＠小雪 请分析所附资料。", "bare attachment mention")
    guard case .dispatch(let tasks) = state.projects.plan("做海报", to: renamed) else { fatalError("missing route") }
    let plan = Plan(text: "做海报", assignments: tasks)
    chat.plan = plan
    chat.leftOut = [renamed.id: [0]]
    expect(!chat.select(nil, live: true), "a pending confirmation pins the recipient")
    expect(plan.matches(state.projects, selected: renamed, attachments: [], references: []), "valid confirmation")
    chat.plan = nil
    expect(chat.leftOut.isEmpty, "exclusions stay with their confirmation")
    let first = try state.submitChat("做海报", to: renamed)[0]
    chat.apply(state)
    expect(chat.draft(live: true).isEmpty && chat.draft(live: false) == "演示草稿", "sending clears only the active draft")
    state.projectDraft = "第二条"
    let queued = try state.submitChat("第二条", to: renamed)
    expect(queued.isEmpty && state.projectDraft.isEmpty, "a queued dispatch consumes its draft")
    state.projectDraft = "保留这条"
    _ = try state.submitChat("保留这条", to: .xdec)
    expect(state.projectDraft == "保留这条", "a previous dispatch cannot consume a rejected draft")
    let stopped = RunResult.failure(message: "", cancelled: true, stopNote: "", engine: nil, files: nil)
    let next = stopped.apply(to: &state, run: first, started: Date()).next
    // Words sent while the member worked wait as a 补充 bundle and go out after the stop.
    expect(next?.assignment.followups?.map(\.text) == ["第二条"] && next?.assignment.instruction.contains("第二条") == true, "single cancellation advances the member queue")
    _ = stopped.apply(to: &state, run: first, started: Date())
    expect(state.projects.roles[renamed]?.current?.id == next?.id, "a late stop leaves the next run intact")
    chat.resetModels(for: renamed)
    expect(chat.model(in: state.projects) == nil, "changing engines can clear the old model")

    let coordinator = RunCoordinator(runner: SimulatedRunner())
    let a = UUID(), b = UUID()
    var visited: [UUID] = []
    coordinator.enqueueSecretary(a) { id in visited.append(id) }
    coordinator.enqueueSecretary(a) { _ in fatalError("duplicate briefing") }
    coordinator.enqueueSecretary(b) { id in visited.append(id) }
    expect(coordinator.secretaryQueue == [a, b], "secretary queue deduplicates jobs")
    while let job = coordinator.secretaryJob { await job.value }
    expect(visited == [a, b] && coordinator.secretaryQueue.isEmpty, "queued jobs run once and in order")
    try await coordinator.takeSlot(.secretary)
    let blocked = Task { try await coordinator.takeSlot(.secretary) }
    let deadline = ContinuousClock.now + .seconds(2)
    while !coordinator.waiting.contains(.secretary) && .now < deadline { await Task.yield() }
    expect(coordinator.waiting.contains(.secretary), "secretary work waits for the existing job")
    blocked.cancel()
    do { try await blocked.value; fatalError("cancelled waiter acquired a slot") } catch is CancellationError {}
    expect(coordinator.waiting.isEmpty, "cancelled waiter leaves the queue")
    coordinator.releaseSecretarySlot()
}

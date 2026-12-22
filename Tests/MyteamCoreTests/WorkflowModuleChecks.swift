import Foundation
import MyteamCore
import MyteamFixtures
import MyteamOperations
import MyteamProjects
import MyteamRoutines

@MainActor func checkWorkflowModules() throws {
    try checkOperatingRecords()
    try checkProjectProgress()
    try checkRoutineSchedule()
}

@MainActor private func checkOperatingRecords() throws {
    var state = Archive()
    state.live = true
    let calendar = Calendar(identifier: .gregorian)
    let today = calendar.date(from: DateComponents(year: 2028, month: 2, day: 28, hour: 12))!
    let tomorrow = calendar.date(byAdding: .day, value: 1, to: today)!
    let next = calendar.date(byAdding: .day, value: 2, to: today)!
    expect(OperatingRecords.daysLeft(on: today) == 1, "leap-year operating month")
    state.record(.skipped, for: "focus", on: today)
    state.record(.declined, for: "proposal", on: today)
    let records = OperatingRecords(state)
    expect(records.contains(.skipped, for: "focus", on: today) &&
           !records.contains(.skipped, for: "focus", on: tomorrow), "daily choices expire overnight")
    expect(records.contains(.declined, for: "proposal", on: tomorrow) &&
           !records.contains(.declined, for: "proposal", on: next), "monthly choices survive a day")
    var month = OperatingMonth()
    month.target = 500
    try state.saveMonth(month, key: "2028-02")
    month.target = -1
    do { try state.saveMonth(month, key: "2028-02"); fatalError("invalid target accepted") }
    catch is ClientError {}
    expect(OperatingRecords(state).month("2028-02").target == 500, "failed validation preserves the original month")
    var customer = Customer()
    customer.name = "示例客户"
    try state.saveCustomer(customer)
    customer.need = "核对报价"
    try state.saveCustomer(customer)
    expect(state.customers == [customer], "customer changes retain identity")
    state.removeCustomer(customer.id)
    expect(state.customers?.isEmpty == true, "remove customer")
    do { try state.updateBusiness { $0.products.append(Product()) }; fatalError("invalid product accepted") }
    catch is ClientError {}
    expect(state.business == nil, "rejected business edit does not publish partial data")
}

@MainActor private func checkProjectProgress() throws {
    var state = Archive()
    state.live = true
    let sample = try DemoFixtures.operations(summary: "合成回复", in: &state.projects)
    let preview = try DemoFixtures.project(running: false, in: &state.projects)
    state.business = sample.book
    try state.updateBusiness { try $0.addInitiative(preview.project, fileID: nil) }
    let session = ProjectSession()
    let source = UUID(), file = UUID()
    session.prepare("测试项目", owner: nil, source: source, message: "原始需求", fileID: file)
    expect(session.fromChat && session.projectSource == source && session.projectFileID == file, "editor source attached")
    session.newProject = nil
    expect(!session.fromChat && session.message == nil && session.projectFileID == nil, "editor origin cleared")
    let id = preview.project.id
    let started = state.decideProject(id) { $0.approve() }
    expect(started?.isEmpty == false && state.business?.products.count == sample.book.products.count + 1,
           "approval registers the product and starts the next steps")
    let count = state.projects.events.count
    _ = state.decideProject(id) { $0.approve() }
    expect(state.projects.events.count == count && state.business?.products.count == sample.book.products.count + 1,
           "repeated approval does not duplicate products or work")
    expect(state.advanceProject(UUID()) == nil, "an unknown project does not schedule work")
    let live = state.projects.events.map(\.id)
    _ = DemoFixtures.example("查一下昨晚训练有没有掉点，再跑一遍回归测试。", in: &state.demo)
    expect(state.projects.events.map(\.id) == live && state.demo.roles[.xdec]?.current != nil, "example runs stay in the demo team")
}

@MainActor private func checkRoutineSchedule() throws {
    var state = Archive()
    state.live = true
    var form = newMember("财务")
    form.directory = FileManager.default.currentDirectoryPath
    let member = try state.projects.upsert(form)
    let now = Date(), tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: now)!
    func makeRoutine(_ name: String) -> Routine {
        var item = Routine()
        item.title = name
        item.task = "准备" + name
        item.at = 0
        item.member = member.id
        item.folder = form.directory!
        return item
    }
    var first = makeRoutine("日报")
    let second = makeRoutine("对账")
    state.projectDraft = "保留新草稿"
    try state.saveRoutine(first, source: "原始需求", now: now)
    expect(state.projectDraft == "保留新草稿" && state.projects.events.count == 2, "routine records the source without consuming a new draft")
    try state.saveRoutine(second, source: nil, now: now)
    expect(state.tickRoutines(at: now) == nil, "saving after the scheduled time does not run immediately")
    let started = state.tickRoutines(at: tomorrow)
    expect(started?.count == 1 && state.projects.roles[member]?.pending.count == 1, "same-minute work queues per member")
    expect(state.tickRoutines(at: tomorrow) == nil && state.beginRoutine(first.id, now: tomorrow) == nil,
           "timer and manual action cannot duplicate an in-flight run")
    first.title = "更新日报"
    try state.saveRoutine(first, source: nil, now: tomorrow)
    expect(state.business?.routines?.first?.run == started?.first?.id && state.business?.routines?.first?.day == Routine.day(tomorrow),
           "an older editor preserves the current run and day")
    var broken = makeRoutine("无负责人")
    broken.member = "missing"
    try state.saveRoutine(broken, source: nil, now: now)
    let failed = state.tickRoutines(at: tomorrow)
    expect(failed?.isEmpty == true && state.business?.routineNotices?.count == 1, "failed dispatch persists a notice without starting a process")
}

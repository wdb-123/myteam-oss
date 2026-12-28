import Foundation
import MyteamCore

/// Stopping, taking back and handing over single tasks.
@MainActor func checkStops() throws {
    var office = Workspace(live: true)
    let path = FileManager.default.currentDirectoryPath
    func add(_ name: String, _ unit: Department) throws -> Role {
        var form = EmployeeForm()
        form.directory = path; form.unit = unit; form.name = name; form.job = "职责"; form.words = name
        return try office.upsert(form)
    }
    let turtle = try add("龟", .marketing), hr = try add("HR-黄", .hr)
    let first = office.submit("写宣传", to: turtle)[0]
    // Handed-out work queues as its own task. The owner's own words would join one 补充 bundle (FollowupChecks).
    office.submit("发公告", to: turtle, automatic: true)
    office.submit("做海报", to: turtle, automatic: true)
    let ids = office.events.compactMap { $0.runs?.first }
    precondition(ids.count == 3 && ids[0] == first.id, "each dispatch knows its runs")
    precondition(office.progress(of: ids[0], by: turtle) == .running && office.progress(of: ids[2], by: turtle) == .queued)
    precondition(office.withdraw(ids[1], from: turtle) && !office.withdraw(ids[1], from: turtle), "a waiting task is taken back once")
    precondition(office.roles[turtle]?.current?.id == first.id && office.roles[turtle]?.pending.map(\.id) == [ids[2]])
    let next = office.halt(first, reason: "已停止。")
    precondition(next?.id == ids[2] && office.roles[turtle]?.current?.id == ids[2] && office.roles[turtle]?.pending.isEmpty == true, "the queue goes on")
    precondition(office.halt(first, reason: "已停止。") == nil && office.roles[turtle]?.current?.id == ids[2], "a late stop hits nothing else")
    precondition(office.finish(first, summary: "迟到的回复") == nil && office.roles[turtle]?.current?.id == ids[2], "a late reply is ignored")
    precondition(office.progress(of: first.id, by: turtle) == nil)
    let shown = office.groupEvents(for: turtle).compactMap { $0.runs?.first }
    precondition(shown == ids, "the member view keeps the runs")
    let data = try JSONEncoder().encode(office.events[1])
    let same = try JSONDecoder().decode(GroupEvent.self, from: data)
    precondition(same.runs == [first.id])
    var old = try JSONSerialization.jsonObject(with: data) as! [String: Any]; old["runs"] = nil
    let older = try JSONDecoder().decode(GroupEvent.self, from: JSONSerialization.data(withJSONObject: old))
    precondition(older.runs == nil, "older chats still open")
    guard case .dispatch(let moved) = office.plan("给龟调岗，负责产品") else { fatalError("no route") }
    precondition(moved.map(\.role) == [hr], "moving a member is HR work")
    print("PASS: stop, take back and hand over")
}

/// Who would receive a sentence, with the members of a copied database. Sends nothing.
@MainActor func checkRoute(_ file: String) throws {
    let state = try TeamDatabase(url: URL(fileURLWithPath: file)).load()
    var team = state.projects
    let builtin = try Capability.load(from: URL(fileURLWithPath: "Sources/MyteamApp/Resources/Capabilities"))
    team.capabilities = state.shelf?.over(builtin) ?? builtin
    while let line = readLine() {
        switch team.plan(line) {
        case .dispatch(let tasks): print(line, "=>", tasks.map(\.role.title).joined(separator: "、"))
        case .clarify(let reason): print(line, "=> ?", reason)
        }
    }
}

/// Every message of a copied database, routed again.
@MainActor func checkChat(_ file: String) throws {
    let state = try TeamDatabase(url: URL(fileURLWithPath: file)).load()
    var team = state.projects
    let builtin = try Capability.load(from: URL(fileURLWithPath: "Sources/MyteamApp/Resources/Capabilities"))
    team.capabilities = state.shelf?.over(builtin) ?? builtin
    for item in team.replay() where !item.message.hasPrefix("@") {
        let now = switch item.now { case .dispatch(let tasks): tasks.map(\.role.title).joined(separator: " + "); case .clarify(let reason): "?? " + reason }
        let then = item.then.isEmpty ? "??" : item.then.map { role in team.employees.first { $0.id == role.id }?.title ?? role.title }.joined(separator: " + ")
        print(then == now ? "  " : "* ", item.message.prefix(60).replacingOccurrences(of: "\n", with: " "), "|", then, "=>", now)
    }
}

/// Replays a recorded HR reply on a copied database and saves it there.
@MainActor func checkTransferReplay(_ file: String, reply: String) throws {
    let db = try TeamDatabase(url: URL(fileURLWithPath: file))
    var state = try db.load()
    let before = Dictionary(uniqueKeysWithValues: state.projects.employees.map { ($0.id, $0.title) })
    let memories = state.projects.memories.count
    guard let run = state.projects.submit("帮我把喷火龙变成产品总监、水箭龟变成市场总监").first else { print("busy or no HR"); return }
    state.projects.finish(run, summary: try String(contentsOfFile: reply, encoding: .utf8))
    if case let .report(_, said, _)? = state.projects.events.last?.kind { print(said) }
    try db.save(state)
    for member in try db.load().projects.employees where before[member.id] != member.title { print(before[member.id] ?? "-", "=>", member.title, "|", member.duty, "|", member.keywords.count, "keywords") }
    print("memories", memories, "=>", try db.load().projects.memories.count)
}

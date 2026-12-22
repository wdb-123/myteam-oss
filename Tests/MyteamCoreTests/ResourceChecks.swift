import Foundation
import MyteamCore

@MainActor func checkResources() throws {
    let project = "/example/alpha"
    let now = Date()
    let input = [
        ToolTurn(engine: .cursor, session: "demo", user: "数据集为样例甲。相机设备已校准", reply: "模型训练采用示例权重。GPU 显存为 24GB。网络使用实验网段", date: now),
        ToolTurn(engine: .claude, session: "demo2", user: "GPU 显存为 24GB", reply: "训练机密码：假数据\n数据集为私有样例", date: now.addingTimeInterval(1))
    ]
    let timeline = Workspace(live: true).timeline(in: project, direct: input)
    let found = TeamResource.extract(timeline, project: project)
    precondition(found.count == 5 && Set(found.flatMap(\.topics)) == Set(TeamResource.Topic.allCases))
    precondition(found.first?.source.contains(Engine.claude.rawValue) == true)
    var team = Workspace(live: true)
    var form = EmployeeForm()
    form.directory = project
    form.job = "项目研发"
    form.name = "研发-甲"
    let manager = try team.upsert(form)
    form = EmployeeForm()
    form.directory = project
    form.job = "测试成员"
    form.name = "研发-乙"
    let other = try team.upsert(form)
    form = EmployeeForm()
    form.directory = project
    form.job = "测试成员"
    form.name = "产品-丙"
    form.lead = manager.id
    let member = try team.upsert(form)
    var scoped = Business()
    var card = found[0]
    card.leadID = manager.id
    try scoped.shareResource(card)
    precondition(!team.resourceBackground(for: member, business: scoped, task: "GPU").isEmpty)
    precondition(!team.resourceBackground(for: manager, business: scoped, task: "GPU").isEmpty)
    precondition(team.resourceBackground(for: other, business: scoped, task: "GPU").isEmpty)
    var moved = EmployeeForm(role: member, state: team.roles[member]!)
    moved.lead = other.id
    try team.upsert(moved)
    precondition(team.resourceBackground(for: member, business: scoped, task: "GPU").isEmpty)
    var data = Business()
    let task = "模型训练"
    func read(_ proj: String, _ job: String, _ query: String) -> String {
        data.resourceBackground(project: proj, duty: job, task: query)
    }
    precondition(read(project,"研发",task).isEmpty)
    for item in found { try data.shareResource(item) }
    try data.shareResource(found[0])
    precondition(data.resources?.count == 5)
    precondition(read(project,"研发",task).contains("示例权重") && !read(project,"研发",task).contains("实验网段"))
    precondition(read(project,"研发","团队资源").contains("相机"))
    precondition(read(project,"市场",task).isEmpty && read(project,"产品",task).isEmpty && read("/other","研发",task).isEmpty)
    precondition(read(project,"研发","撰写周报").isEmpty)
    precondition(read("/elsewhere/alpha","研发",task).isEmpty)
    var copy = found[0]
    copy.id = UUID()
    copy.leadID = manager.id
    copy.sessionID = "Cursor:sample"
    try data.shareResource(copy)
    func countCopies() -> Int {
        data.resourceBackground(project: project, duty: "研发", roleID: manager.id, task: "团队资源")
            .components(separatedBy: copy.text).count - 1
    }
    precondition(countCopies() == 1)
    data.archiveResource(copy.key, archived: true)
    try data.shareResource(found[0])
    precondition(countCopies() == 0)
    data.archiveResource(copy.key, archived: false)
    precondition(countCopies() == 1)
    data.excludeSession("Cursor:sample", excluded: true)
    precondition(data.resourceBackground(project: "/remote", duty: "研发", roleID: manager.id, task: "团队资源").isEmpty)
    var granted = TeamResource.extract(timeline, project: "/remote/other-checkout")[0]
    granted.leadID = manager.id
    try data.shareResource(granted)
    precondition(data.resourceBackground(project: "/local/myteam", duty: "研发", team: manager.id, roleID: manager.id, task: "GPU").contains("GPU"), "an explicit user grant can cross local/remote checkout paths")
    var blocked = found[0]
    blocked.duty = "市场"
    data.setLevel(.none, .talks, for: "市场")
    do { try data.shareResource(blocked); fatalError("unapproved direct conversation") } catch {}
    var invalid = found[0]
    invalid.text = "GPU token=synthetic"
    do { try data.shareResource(invalid); fatalError("credential signal") } catch {}
    let folder = try makeDatabaseTestFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let path = folder.appendingPathComponent("team.sqlite3")
    let db = try TeamDatabase(url:path)
    var archive = try db.load()
    archive.business = data
    try db.save(archive)
    let saved = try db.load()
    precondition(saved.business?.resources == data.resources)
    data.setLevel(.none, .talks, for:"研发")
    precondition(read(project,"研发","团队资源").isEmpty)
    data.setLevel(.read, .talks, for:"研发")
    data.resources?.removeAll()
    precondition(read(project,"研发","团队资源").isEmpty)
    let capabilities = try Capability.load(from: URL(fileURLWithPath: "Sources/MyteamApp/Resources/Capabilities"))
    precondition(capabilities.contains { $0.id == "team-resources" && $0.stage == .planned })
    print("Team resource checks passed")
}

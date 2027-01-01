import Foundation
import MyteamCore
import MyteamResearch
import MyteamSQLite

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
    // Extracts are shared memories now: stored once, read by the lead's team or by the jobs they were shared with.
    let data = Business()
    var card = found[0]
    card.leadID = manager.id
    precondition(team.share([card]) == 1)
    precondition(!team.resourceBackground(for: member, business: data, task: "GPU").isEmpty)
    precondition(!team.resourceBackground(for: manager, business: data, task: "GPU").isEmpty)
    precondition(team.resourceBackground(for: other, business: data, task: "GPU").isEmpty)
    var moved = EmployeeForm(role: member, state: team.roles[member]!)
    moved.lead = other.id
    try team.upsert(moved)
    precondition(team.resourceBackground(for: member, business: data, task: "GPU").isEmpty)

    var office = Workspace(live: true)
    form = EmployeeForm(); form.directory = project; form.job = "项目研发"; form.name = "研发-丁"
    let dev = try office.upsert(form)
    form = EmployeeForm(); form.directory = project; form.job = "产品"; form.name = "产品-戊"
    let product = try office.upsert(form)
    form = EmployeeForm(); form.directory = "/other"; form.job = "项目研发"; form.name = "研发-己"
    let away = try office.upsert(form)
    var book = Business()
    let task = "模型训练"
    func read(_ role: Role, _ query: String) -> String { office.resourceBackground(for: role, business: book, task: query) }
    precondition(read(dev, task).isEmpty)
    precondition(office.share(found) == 5 && office.share([found[0]]) == 0)
    precondition(office.memories.filter { $0.kind == .reference }.count == 5, "the same extract is stored once")
    precondition(read(dev, task).contains("示例权重") && !read(dev, task).contains("实验网段"))
    precondition(read(dev, "团队资源").contains("相机"))
    precondition(read(product, task).isEmpty && read(away, task).isEmpty)
    precondition(read(dev, "撰写周报").isEmpty)
    var forProduct = found[0]
    forProduct.duty = "产品"
    precondition(read(product, "GPU").isEmpty && office.share([forProduct]) == 0 && !read(product, "GPU").isEmpty, "sharing with another job adds a reader instead of a copy")
    var copy = found[0]
    copy.id = UUID()
    copy.leadID = dev.id
    copy.sessionID = "Cursor:sample"
    precondition(office.share([copy]) == 1)
    func copies() -> Int { read(dev, "团队资源").components(separatedBy: "Cursor:sample").count - 1 }
    precondition(copies() == 1)
    let granted = office.memories.last!
    office.retire(granted)
    precondition(office.share([copy]) == 0 && copies() == 0, "an archived extract stays archived")
    office.retire(granted, false)
    precondition(copies() == 1)
    book.excludeSession("Cursor:sample", excluded: true)
    precondition(copies() == 0)
    book.excludeSession("Cursor:sample", excluded: false)
    var remote = TeamResource.extract(timeline, project: "/remote/other-checkout")[0]
    remote.leadID = dev.id
    remote.text = "GPU 远程机显存为 48GB"
    precondition(office.share([remote]) == 1 && read(dev, "GPU").contains("48GB"), "an explicit user grant can cross local/remote checkout paths")
    var invalid = found[0]
    invalid.text = "GPU token=synthetic"
    precondition(office.share([invalid]) == 0, "credential signal")
    book.setLevel(.none, .talks, for: "研发")
    precondition(read(dev, "团队资源").isEmpty, "extracts from tool conversations follow the job's permission to read them")
    book.setLevel(.read, .talks, for: "研发")

    let folder = try makeDatabaseTestFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let path = folder.appendingPathComponent("team.sqlite3")
    let db = try TeamDatabase(url: path)
    var archive = try db.load()
    archive.projects = office
    archive.business = book
    try db.save(archive)
    let saved = try db.load()
    // Times are stored as seconds, so they come back within a millisecond.
    func same(_ a: [ProjectMemory], _ b: [ProjectMemory]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { x, y in
            (x.seq, x.project, x.kind, x.text, x.employeeID) == (y.seq, y.project, y.kind, y.text, y.employeeID)
                && (x.readers, x.retired, x.pending) == (y.readers, y.retired, y.pending) && x.detail == y.detail
                && abs(x.created.timeIntervalSince(y.created)) < 0.001
        }
    }
    precondition(same(saved.projects.memories, office.memories), "extracts survive a reopen with their readers and sources")
    let capabilities = try Capability.load(from: URL(fileURLWithPath: "Sources/MyteamApp/Resources/Capabilities"))
    precondition(capabilities.contains { $0.id == "team-resources" && $0.stage == .planned })
    let filler = String(repeating:"x", count:2250)
    let studyPages = (1...17).map { i in
        (number:i, text:filler + (i == 8 ? "\nTable 4: Results\nunique evidence" : "") + filler)
    }
    for mode in PaperStudy.allCases {
        let id = "paper-" + mode.rawValue
        let result = mode.evidence(mode == .guide ? [studyPages[7]] : studyPages,total:17)
        precondition(result.contains("unique evidence") && result.contains("[PDF 第 8 页]"))
        precondition(result.contains("[PDF 第 17 页]") == (mode != .guide))
        precondition(result.count < (mode == .triage ? 27000 : 55000))
        precondition(mode.evidence([],total:1).contains("无可提取"))

        precondition(capabilities.contains { $0.id == id && $0.stage == .ready && !$0.guide.isEmpty })
    }
    precondition(capabilities.contains { $0.id == "paper-translate" && $0.stage == .ready && !$0.guide.isEmpty })
    precondition(ModelCatalog.lightTranslationModel(["default","opus","haiku"], for:.claude) == "haiku")
    precondition(ModelCatalog.lightTranslationModel(["gpt-5","gpt-5.4-mini"], for:.codex) == "gpt-5.4-mini")
    precondition(ModelCatalog.lightTranslationModel(["auto","gemini-3-flash"], for:.cursor) == "gemini-3-flash")
    precondition(ModelCatalog.lightTranslationModel(["auto","default","opus","gpt-5-mini-high","haiku"], for:.codex) == nil)
    try checkMemoryMigration(found)
    print("Team resource checks passed")
}

/// A workbench from before schema 4 keeps knowledge and extracts in the business record. Opening it moves
/// both into shared memory once: knowledge keeps its approval, and one extract shared with two jobs becomes one row.
@MainActor func checkMemoryMigration(_ found: [TeamResource]) throws {
    let folder = try makeDatabaseTestFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let path = folder.appendingPathComponent("team.sqlite3")
    var office = Workspace(live: true)
    var form = EmployeeForm(); form.directory = found[0].project; form.job = "项目研发"; form.name = "研发-甲"
    let dev = try office.upsert(form)
    do {
        let db = try TeamDatabase(url: path)
        var archive = try db.load()
        archive.projects = office
        archive.business = Business()
        try db.save(archive)
    }
    struct Old: Encodable { let knowledge: [Knowledge]; let resources: [TeamResource] }
    var market = found[0]; market.duty = "市场"; market.id = UUID()
    var archived = found[1]; archived.archived = true
    var granted = found[0]; granted.leadID = dev.id; granted.id = UUID()
    let old = Old(knowledge: [Knowledge(.rules, "发布前审批"), Knowledge(.company, "建议：周五不上线", author: "研发-甲", approved: false)],
                  resources: [found[0], market, granted, archived])
    let raw = try SQLiteConnection(url: path, failure: { ClientError($0) })
    let json = String(decoding: try JSONEncoder().encode(old), as: UTF8.self)
    try raw.sql("UPDATE business_records SET data=json_set(data,'$.knowledge',json_extract(?1,'$.knowledge'),'$.resources',json_extract(?1,'$.resources')) WHERE id=1", [json])
    // The schema 3 memory table: a writer and a run were required.
    try raw.sql("DROP TABLE project_memories")
    try raw.sql("""
        CREATE TABLE project_memories(seq INTEGER PRIMARY KEY, project TEXT NOT NULL, kind TEXT NOT NULL, body TEXT NOT NULL,
          employee_id TEXT NOT NULL REFERENCES employees(id), employee TEXT NOT NULL, tool TEXT NOT NULL, thread TEXT,
          run_id TEXT NOT NULL REFERENCES agent_runs(id), created REAL NOT NULL, hidden INTEGER NOT NULL CHECK(hidden IN (0,1)))
        """)
    try raw.sql("PRAGMA user_version=3")
    let moved = try TeamDatabase(url: path).load()
    let memories = moved.projects.memories
    precondition(memories.count == 4, "two knowledge items and two distinct extracts")
    let rule = memories.first { $0.text == "发布前审批" }!
    precondition(rule.isCompany && rule.inUse && rule.detail.topic == Knowledge.Topic.rules.rawValue)
    precondition(memories.first { $0.text == "建议：周五不上线" }!.pending, "an unapproved suggestion stays waiting")
    let shared = memories.first { $0.text == found[0].text }!
    precondition(shared.kind == .reference && Set(shared.readers) == ["研发", "市场"] && shared.employeeID == dev.id,
                 "one row for the lead's team and both jobs, instead of one copy per grant")
    precondition(memories.first { $0.text == found[1].text }!.retired, "archived extracts stay archived")
    precondition(moved.projects.companyMemories(for: dev.duty).map(\.text) == ["发布前审批"])
    var left = ""
    try raw.sql("SELECT coalesce(json_type(data,'$.knowledge'),'')||coalesce(json_type(data,'$.resources'),'') FROM business_records WHERE id=1") { left = $0[0] ?? "" }
    precondition(left.isEmpty, "the old lists are removed in the same step")
    let again = try TeamDatabase(url: path).load().projects.memories
    precondition(again == memories, "a second open changes nothing")
}

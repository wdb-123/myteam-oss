import Foundation
import MyteamCore

@MainActor func checkLocalProjects(_ modules: [Capability]) throws {
    let root = try makeDatabaseTestFolder()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: root) }
    let home = root.resolvingSymlinksInPath().appendingPathComponent("home")
    func marker(_ path: String, _ text: String = "") throws {
        let file = home.appendingPathComponent(path)
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }
    try marker("Desktop/Orbit-1.1.0/.git/HEAD")
    try marker("Desktop/Orbit-1.1.0/center/package.json", #"{"name":"orbit-center"}"#)
    try marker("Desktop/Orbit-1.1.0/node_modules/error/package.json")
    try marker("Desktop/Orbit-1.1.0/.hidden/package.json")
    try marker("Documents/Orbit/Cargo.toml")
    try marker("Documents/蓝莓/硬件物料清单.docx")
    try marker("Documents/蓝莓/密码物料表.xlsx")
    try marker("Documents/其他/普通记录.docx")
    try marker("Documents/孤岛/文件")
    try marker("Library/Private/package.json")
    try marker("../out/pyproject.toml")
    try fm.createSymbolicLink(at: home.appendingPathComponent("Desktop/外部"), withDestinationURL: root.appendingPathComponent("out"))
    let extra = home.appendingPathComponent("Desktop")
    let scan = try LocalProjectIndex.scan(home: home, extra: [extra, extra], working: [home.appendingPathComponent("Documents/孤岛").path])
    expect(scan.items.count == 5 && scan.items.filter { $0.key == "orbit" }.count == 2, "separate same names and skip duplicate roots, secrets, dependencies and links")
    expect(scan.items.filter { $0.matches("orbit center") }.count == 1, "identify independent nested product by package name")
    expect(scan.items.filter { $0.matches("硬件物料") }.first?.materials == ["硬件物料清单.docx"], "document-only projects without exposing password filenames")
    let parent = extra.appendingPathComponent("Orbit-1.1.0")
    expect(scan.preferredDirectory(in: [parent])?.id == parent.standardizedFileURL.path, "selected root wins over nested projects")
    expect(scan.preferredDirectory(in: [extra])?.id.hasPrefix(extra.standardizedFileURL.path + "/") == true, "reveal a child of a newly added folder")
    let similar = extra.appendingPathComponent("Orbit")
    expect(scan.preferredDirectory(in: [similar]) == nil, "a shared name prefix is not a subdirectory")
    expect(scan.preferredDirectory(in: [similar, parent])?.id == parent.standardizedFileURL.path, "skip empty roots in a multi-folder selection")
    let copies = scan.items.filter { $0.key == "orbit" }
    var book = Business()
    let id = try book.collectProject("Orbit", summary: "已有目标", keys: ["orbit"])
    let first = try book.collectLocalProject(copies[0], as: "Orbit")
    let repeatID = try book.collectLocalProject(copies[0], as: "Orbit")
    let second = try book.collectLocalProject(copies[1], as: "另一产品")
    let saved = try JSONDecoder().decode(Business.self, from: JSONEncoder().encode(book))
    expect(id == first && id == repeatID && second != first && saved.localFile(for: copies[0])?.summary == "已有目标", "user can merge or split matching folders without changing project brief")
    expect(saved.projectFiles?.first?.localFolders == [copies[0].id] && saved.initiatives == nil && saved.products.isEmpty, "only local bookmark, no accounting or dispatch")
    var team = Workspace(live: true)
    team.capabilities = modules
    let methods = (Role.allCases + [.secretary]).map { team.capabilities(for: Assignment(role: $0, instruction: "帮我找出全部本地的项目！")) }
    expect(methods.allSatisfy { $0.map(\.id) == ["local-projects"] }, "all staff and secretary have local inventory")
    let skill = modules.first { $0.localProjects }!
    expect(skill.localProjectQuery("/projects Orbit Center") == "Orbit Center" && skill.localProjectQuery("本机有哪些项目？") == "", "filtered command and direct request")
    expect(skill.localProjectQuery("帮我找一下本地的 X-Robot 项目") == "X-Robot" && skill.localProjectQuery("查找本地项目：蓝莓") == "蓝莓", "find named projects without a model")
    expect(skill.localProjectQuery("不要扫描本地项目") == nil && skill.localProjectQuery("给本地项目写测试") == nil && skill.localProjectQuery("/projects-other") == nil, "exclude ordinary, negative and unrelated commands")
    expect(!team.capabilities(for: Assignment(role: .robot, instruction: "查找本地项目"), projectWork: .build).contains(where: \.localProjects), "project scope never expands")
    expect(skill.localProjectQuery("最近在做的项目有哪些？") == "近期在做" &&
           skill.localProjectQuery("列出正在做的项目和最新版本") == "近期在做", "secretary recent projects shortcut")
    try marker("Desktop/OrbitHand/v1.9_样机/README_设计说明.md")
    try marker("Desktop/OrbitHand/v1.10_样机/hand.blend")
    try marker("Desktop/OrbitHand/v2.0-beta/hand.blend")
    try marker("Desktop/SafetyDesk/package.json", #"{"name":"safety-desk","version":"2.1.0"}"#)
    try marker("Desktop/SafetyDesk/v14_transfer/project.py")
    try marker("Desktop/DeltaBot/DeltaBot_V1设计.md")
    try marker("Desktop/DeltaBot/密码_V3设计.md")
    try marker("Desktop/InactiveBot/Cargo.toml")
    try marker("Desktop/InactiveBot/Support/Info.plist", "{ CFBundleShortVersionString = \"0.26.8\"; }")
    try marker("Desktop/HintBot/README.md", "# HintBot")
    try marker("Desktop/HintBot/src/Main.swift")
    var records = Business()
    try records.collectProject("光学项目", summary: "", keys: ["光学"])
    records.projectFiles?[0].localFolders = [extra.appendingPathComponent("SafetyDesk/v14_transfer").path]
    records.secretaryTurns = [SecretaryTurn("优化 OrbitHand 原型", model: ModelChoice(engine: .codex))]
    let db = try TeamDatabase(url: root.appendingPathComponent("local.sqlite3"))
    var archive = try db.load()
    _ = archive.projects.submit("测试 OrbitHand 导出")
    for engine in Engine.allCases {
        let session = try JSONDecoder().decode(ToolSession.self, from: JSONSerialization.data(withJSONObject: [
            "engine": engine.rawValue, "session":"shared", "title":"无关", "folder":"/tmp/work",
            "remote":false, "changed":1, "exchanges":5, "topics":[], "secret":false, "glimpse":[], "stamp":"r5 test"
        ]))
        try db.keep(session, [
            SavedTurn(key:"same", user:"修复 OrbitHand 模块", reply:"v99 已上线", date:Date()),
            SavedTurn(key:"hint", user:"继续做回归测试", reply:"HintBot 已测试", date:Date()),
            SavedTurn(key:"skip", user:"先不做 InactiveBot 测试", reply:"开发 InactiveBot", date:Date()),
            SavedTurn(key:"private", user:"修复 InactiveBot 密码 1234", reply:"", date:Date()),
            SavedTurn(key:"old", user:"测试 InactiveBot", reply:"", date:Date(timeIntervalSince1970:1))
        ])
    }
    let sessions = try db.catalog()
    var report = try LocalProjectIndex.scan(home: home, sessions: sessions, business: records)
    try report.crossCheck(database: db, catalog: sessions, events: archive.projects.events, business: records)
    func item(_ name: String) -> LocalProject? { report.items.first { $0.name == name } }
    let hand = item("OrbitHand")
    expect(hand?.active == true && hand?.signals.count == Engine.allCases.count + 2 &&
           hand?.version?.label == "v1.10", "join every tool and both workbench paths, numeric stable version only")
    expect(item("InactiveBot")?.version?.label == "0.26.8" && item("InactiveBot")?.active == false && item("InactiveBot")?.signals.count == Engine.allCases.count,
           "expired, sensitive, negative and answer-only requests cannot activate a project")
    expect(item("HintBot")?.active == true && item("HintBot")?.signals.first?.byReply == true,
           "a follow-up can use a unique existing local name in the answer")
    expect(item("SafetyDesk")?.version?.label == "2.1.0" && item("光学项目")?.version?.label == "v14",
           "a separately filed version stays with its own project")
    expect(item("DeltaBot")?.version?.label == "V1" && item("DeltaBot")?.version?.isDocument == true,
           "do not mislabel design documents as releases")
}

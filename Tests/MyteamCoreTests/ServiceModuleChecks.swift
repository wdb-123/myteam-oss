import Foundation
import MyteamCore
import MyteamConversations
import MyteamMigration
import MyteamSkills
import MyteamSettings
import MyteamDevices

@MainActor func checkServiceModules() async throws {
    let folder = try makeDatabaseTestFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    try checkSettings()
    try await checkCatalogAndDevices(in: folder)
    try await checkAutoMemory(in: folder)
    try await checkStagedTransfer(in: folder)
    print("PASS: isolated settings, session edits, device keys and staged migration")
}

@MainActor private func checkSettings() throws {
    let suite = "myteam-check-\(UUID())"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let target = UUID()
    let args = ["Myteam", "--link-thread", target.uuidString]
    let local = AppSettings(defaults: defaults, arguments: args)
    expect(local.linkedThread == target && local.requestsHistory, "launch targets a local session")
    local.classic = true
    defaults.set(true, forKey: "classicChatCollapsed")
    local.trust(["/one"])
    local.secretaryModel = ModelChoice(engine: .codex)
    local.saveNote(CursorNote(percent: 72, recorded: Date()), for: "test-note")
    let preview = AppSettings(defaults: nil, arguments: args)
    expect(preview.linkedThread == nil, "no local session binding in preview")
    preview.trust(["/two"])
    preview.classic = false
    preview.secretaryModel = nil
    preview.saveNote(nil, for: "test-note")
    expect(preview.trustedProjects.isEmpty && preview.note(for: "test-note") == nil, "preview is isolated")
    let reopened = AppSettings(defaults: defaults)
    expect(defaults.bool(forKey: "classicChatCollapsed"), "leave legacy preference intact for the archived version")
    expect(reopened.classic && reopened.trustedProjects == ["/one"], "local settings persist")
    expect(reopened.secretaryModel?.engine == .codex && reopened.note(for: "test-note")?.percent == 72, "account preferences persist")
    reopened.saveNote(nil, for: "test-note")
    expect(local.note(for: "test-note") == nil, "removing a usage note persists")
    let sources = SkillSources(useKeychain: false)
    do { try sources.save("test-only", for: .github); fatalError("preview wrote a key") } catch {}
    expect(sources.keyedSources.isEmpty, "no keychain in preview")
}

@MainActor private func checkCatalogAndDevices(in folder: URL) async throws {
    let db = try TeamDatabase(url: folder.appendingPathComponent("catalog.sqlite3"))
    var team = try db.load()
    var form = EmployeeForm()
    (form.name, form.job, form.directory) = ("测试员工", "整理资料", folder.path)
    let owner = try team.projects.upsert(form)
    try db.save(team)
    let session = try JSONDecoder().decode(ToolSession.self, from: Data(#"{"engine":"Codex","session":"sample","title":"测试","folder":"/one","remote":false,"changed":0,"exchanges":1,"topics":[],"secret":false,"glimpse":[],"stamp":"r5 1"}"#.utf8))
    try db.keep(session, [SavedTurn(key: "1", user: "样本", reply: "收到", date: nil)])
    let index = ConversationCatalog(database: db, includeLocalHistory: false)
    try index.load()
    try await index.sync(atMostEvery: 0) { fatalError("preview attempted a local scan") }
    try index.apply(.selection([session.id], true))
    do { try index.apply(.owner(session.id, "missing")); fatalError("unknown employee") } catch {}
    expect(index.catalog.first?.owner == nil, "failed edit leaves the owner unchanged")
    try index.apply(.owner(session.id, owner.id))
    try index.apply(.project(session.id, "/two"))
    let refreshed = try await index.refresh()
    guard let entry = index.catalog.first else { fatalError("lost session") }
    expect(refreshed && entry.chosen && entry.owner == owner.id && entry.project == "/two", "session edits survive refresh")
    expect(index.savedTurns(of: entry).first?.user == "样本" && !index.catalogBusy, "saved turns stay available")

    let devices = DeviceStore()
    let source = Credential.Source(talk: nil, title: "测试", date: nil)
    let fake = Finding(.password, "fixture-only-42", host: "gpu.example", port: "2222", user: "tester", source: source)
    try devices.example(db, project: folder, hosts: [], findings: [fake])
    let request = DeviceRequest(question: "设备检查 tester@GPU.example:2222 系统负载")!
    let row = devices.items[0]
    let login = try await devices.password(for: request, selected: row)
    expect(login == fake.value && !request.arguments.joined().contains(login), "one matching password, absent from argv")
    devices.change(row) { $0.state = .old }
    let stale = try? await devices.password(for: request, selected: row)
    expect(stale == nil, "stale approval after revocation")
    let sample = await devices.code()
    expect(sample != nil, "sample key available")
    let other = try TeamDatabase(url: folder.appendingPathComponent("other.sqlite3"))
    await devices.refreshPreview(other, project: nil)
    let isolated = await devices.code()
    expect(isolated == nil && !devices.started && devices.items.isEmpty, "previous vault key discarded")
}

@MainActor private func checkStagedTransfer(in folder: URL) async throws {
    let file = folder.appendingPathComponent("team.sqlite3")
    let pending = Migration.pending(for: file)
    let package = folder.appendingPathComponent("test.myteam")
    do {
        let (db, initial) = try TeamTransfer.open(file)
        var archive = initial
        archive.projectDraft = "packed"
        try db.save(archive)
        let transfer = TeamTransfer(database: db, includeLocalHistory: false)
        _ = try await transfer.pack(to: package, workspace: archive.projects, business: Business()) { _ in [] }
        archive.projectDraft = "current"
        try db.save(archive)
        _ = try await transfer.restore(package, into: folder)
        _ = try await transfer.restore(package, into: folder)
        let original = try Data(contentsOf: pending)
        let invalid = folder.appendingPathComponent("broken.myteam")
        try Data("broken".utf8).write(to: invalid)
        do { _ = try await transfer.restore(invalid, into: folder); fatalError("accepted invalid package") } catch {}
        let preserved = try Data(contentsOf: pending)
        let current = try db.load()
        expect(preserved == original && current.projectDraft == "current", "bad import preserves pending and open teams")
        expect(transfer.restored && transfer.moving == nil, "transfer released after failure")
    }
    let (_, restored) = try TeamTransfer.open(file)
    expect(restored.projectDraft == "packed" && !FileManager.default.fileExists(atPath: pending.path), "adopt only on next open")
}

@MainActor private func checkAutoMemory(in folder: URL) async throws {
    let path = "/work/team/my-app"
    let name = "00000000-aaaa-4444-bbbb-111111111111"
    let id = "Codex:" + name
    let home = folder.appendingPathComponent("sync-home")
    let file = home.appendingPathComponent(".codex/sessions/rollout-" + name + ".jsonl")
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    let content = """
    {"type":"session_meta","payload":{"cwd":"/work/team/my-app","source":"vscode"}}
    {"timestamp":"2026-12-01T10:00:00.000Z","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"text","text":"检查开发进度，密码都是：example908"}]}}
    {"type":"response_item","payload":{"type":"message","role":"assistant","phase":"commentary","content":[{"type":"text","text":"这是一段比最终答案长的过程说明，还在准备测试，不能作为交付"}]}}
    {"type":"response_item","payload":{"type":"message","role":"assistant","phase":"final_answer","content":[{"type":"text","text":"已交付 0.26.25 (155)\(String(repeating: "测试", count: 220))提交 8d195b7"}]}}
    """ + "\n"
    try Data(content.utf8).write(to: file)
    let url = folder.appendingPathComponent("auto.sqlite3")
    let db = try TeamDatabase(url: url)
    var team = try db.load()
    team.business = Business()
    try db.save(team)
    let scanner = SessionCatalog(home: home)
    let sample = scanner.scan().sessions[0]
    let oldJSON = String(decoding: try JSONEncoder().encode(sample), as: UTF8.self).replacingOccurrences(of: "r5 ", with: "r4 ")
    let old = try JSONDecoder().decode(ToolSession.self, from: Data(oldJSON.utf8))
    try db.keep(old, [SavedTurn(key: "1796119200000", user: "密码都是：example908", reply: String(repeating: "进行中", count: 220), date: nil)])
    try db.choose([id], true)
    try db.assign(id, project: "手工归类")
    let index = ConversationCatalog(database: db, includeLocalHistory: true, scanner: scanner)
    try await index.sync(atMostEvery: 0) { false }
    precondition(index.catalogChecked == nil)
    async let first: Void = index.sync(atMostEvery: 0) { true }
    async let dispatch: Void = index.sync(atMostEvery: 5) { true }
    _ = try await (first, dispatch)
    guard let entry = index.catalog.first else { fatalError("missing startup index") }
    precondition(index.catalogChecked != nil && !index.catalogBusy && entry.chosen && entry.project == "手工归类")
    let turns = try db.savedTurns(of: id)
    precondition(turns.count == 1 && turns[0].reply.hasPrefix("已交付 0.26.25 (155)") && !turns[0].user.contains("example908"))
    func recall(_ engine: Engine, query: String = "") throws -> String {
        let server = MemoryInterface(engine: engine, database: url)
        let message = try JSONSerialization.data(withJSONObject: ["method":"tools/call","id":1,"params":["name":"myteam_recall","arguments":["project":path,"query":query]] as [String:Any]])
        return server.answer(String(decoding: message, as: UTF8.self))!
    }
    for engine in Engine.allCases {
        let answer = try recall(engine)
        precondition(answer.contains("0.26.25") && !answer.contains("example908") && !answer.contains("过程说明"))
        let matching = try recall(engine, query: "8D195B7")
        precondition(!answer.contains("8d195b7") && matching.contains("提交 8d195b7") && !matching.contains("0.26.25"))
    }
    team.business?.excludeSession(id, excluded: true)
    try db.save(team)
    let hidden = try recall(.cursor)
    precondition(!hidden.contains("0.26.25"))
    print("PASS: startup sync, concurrent dispatch, repaired answer, redaction, cross-tool recall, exclusion")
}

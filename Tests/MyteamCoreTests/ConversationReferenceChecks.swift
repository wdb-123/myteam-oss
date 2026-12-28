import Foundation
import MyteamCore
import SQLite3

@MainActor func checkConversationReferences(program: URL? = nil, cli: URL? = nil) async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("myteam-reference-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("test.sqlite3"), db = try TeamDatabase(url: file)
    var archive = try db.load()
    func session(_ engine: Engine, _ id: String) throws -> ToolSession {
        try JSONDecoder().decode(ToolSession.self, from: JSONSerialization.data(withJSONObject: [
            "engine": engine.rawValue, "session": id, "title": "相同标题", "folder": "/test/project", "remote": false,
            "changed": 1, "exchanges": 100, "topics": [], "secret": false, "glimpse": [], "stamp": "r5 test"
        ]))
    }
    let a = try session(.codex, "a"), b = try session(.cursor, "b"), c = try session(.claude, "c")
    let long = String(repeating: "长", count: 9_000)
    try db.keep(a, (0..<100).map { SavedTurn(key: "a\($0)", user: "问题 \($0)", reply: $0 == 99 ? long : "A-only GPU \($0)", date: nil) })
    try db.keep(b, (0..<1500).map { SavedTurn(key: "b\($0)", user: "B-only GPU", reply: "不相关", date: nil) })
    try db.keep(c, [SavedTurn(key: "c1", user: "C-only", reply: "Claude 原问答", date: nil)])
    let catalog = try db.catalog()
    let reference = ConversationReference(catalog.first { $0.id == a.id }!)
    var cageMeter = MemoryUsage()
    let selectedCage = try CageMemory.background(
        for: Assignment(role: .xdec, instruction: "请接着做", references: [reference]),
        directory: "/test/project", database: file, recall: nil, discover: false, meter: &cageMeter)
    precondition(selectedCage.contains("A-only GPU 98") && !selectedCage.contains("B-only") &&
                 !selectedCage.contains(long) && cageMeter.pages == 1, "Only bounded turns from the selected session")
    precondition(reference.id == a.id && reference.title == catalog.first { $0.id == b.id }!.session.title)
    archive.projectReferences = [reference]
    try db.save(archive)
    archive = try db.load()
    precondition(archive.projectReferences == [reference])
    // Selection is attached by exact ID, even when titles are identical and
    // the employee uses a different engine from the source conversation.
    for engine in Engine.allCases {
        var form = EmployeeForm(); form.name = "员工-\(engine.rawValue)"; form.job = "研发"; form.directory = root.path; form.engine = engine
        let role = try archive.projects.upsert(form)
        let runs = archive.projects.submit("请查参考对话的 GPU", to: role, references: [reference])
        precondition(runs.first?.assignment.references == [reference])
        let queued = archive.projects.submit("再次查资料", to: role, references: [reference])
        precondition(queued.isEmpty && archive.projects.roles[role]?.pending.first?.assignment.references == [reference])
        let interface = MemoryInterface(engine: engine, database: file, quiet: true, references: [a.id, c.id], history: ToolHistory(home: root))
        func call(_ method: String, _ params: [String: Any] = [:]) throws -> [String: Any] {
            let request = try JSONSerialization.data(withJSONObject: ["id": 1, "method": method, "params": params])
            let response = interface.answer(String(decoding: request, as: UTF8.self))!
            let answer = try JSONSerialization.jsonObject(with: Data(response.utf8)) as! [String: Any]
            return answer["result"] as! [String: Any]
        }
        let tools = try call("tools/list")["tools"] as! [[String: Any]]
        precondition(tools.count == 1 && tools[0]["name"] as? String == "myteam_conversation")
        func result(_ arguments: [String: Any], tool: String = "myteam_conversation") throws -> (Bool, String) {
            let reply = try call("tools/call", ["name": tool, "arguments": arguments])
            return (reply["isError"] as! Bool, (reply["content"] as! [[String: Any]])[0]["text"] as! String)
        }
        let selected = try result(["session": a.id, "query": "GPU", "limit": 2])
        precondition(!selected.0 && selected.1.contains("A-only GPU") && !selected.1.contains("B-only") && !selected.1.contains("C-only"))
        let alternate = try result(["session": c.id]); precondition(!alternate.0 && alternate.1.contains("Claude 原问答"))
        let denied = try result(["session": b.id]); precondition(denied.0)
        let entireProject = try result(["project": "/test/project"]); precondition(entireProject.0)
        let write = try result(["session": a.id], tool: "myteam_remember"); precondition(write.0)
    }
    try db.save(archive)
    let reopened = try db.load()
    precondition(reopened.projectReferences == [reference])
    let recorded = reopened.projects.events.compactMap { event -> [Assignment]? in
        if case .dispatch(let assignments) = event.kind { return assignments }; return nil
    }.flatMap { $0 }
    precondition(recorded.count == 6 && recorded.allSatisfy { $0.references == [reference] })
    let first = try ReferencedConversationPage.read(database: file, session: a.id, limit: 2)
    precondition(first.turns.map(\.turn) == [99, 98] && first.nextBefore == 98 && first.turns[0].reply.count == 4000)
    let next = try ReferencedConversationPage.read(database: file, session: a.id, before: first.nextBefore, limit: 2)
    precondition(next.turns.map(\.turn) == [97, 96])
    let part = try ReferencedConversationPage.read(database: file, session: a.id, turn: 99, offset: first.turns[0].nextOffset!)
    let last = try ReferencedConversationPage.read(database: file, session: a.id, turn: 99, offset: part.turns[0].nextOffset!)
    precondition(first.turns[0].reply + part.turns[0].reply + last.turns[0].reply == long && last.turns[0].nextOffset == nil)
    var sqlite: OpaquePointer?, stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt); sqlite3_close(sqlite) }
    precondition(sqlite3_open_v2(file.path, &sqlite, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
    precondition(sqlite3_prepare_v2(sqlite, "EXPLAIN QUERY PLAN SELECT seq FROM tool_turns WHERE session=? AND seq<? ORDER BY seq DESC LIMIT 6", -1, &stmt, nil) == SQLITE_OK)
    precondition(sqlite3_step(stmt) == SQLITE_ROW)
    let plan = String(cString: sqlite3_column_text(stmt, 3))
    precondition(plan.contains("SEARCH") && plan.contains("session=?") && plan.contains("seq<?"))
    print("Reference checks: exact ID, persistent draft + queued task, three engines, scoped MCP, keyword and long-turn pagination, indexed SQLite range: OK")
    if let program, let cli {
        let home = root.resolvingSymlinksInPath()
        let cursor = home.appendingPathComponent(".cursor")
        try FileManager.default.createDirectory(at: cursor, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["mcpServers": ["myteam": ["command": program.path, "args": ["--tool", "cursor"]]]]).write(to: cursor.appendingPathComponent("mcp.json"))
        try JSONSerialization.data(withJSONObject: ["permissions": ["allow": ["Mcp(myteam:*)"]]]).write(to: cursor.appendingPathComponent("cli-config.json"))
        var form = EmployeeForm()
        form.name = "研发-检索"; form.job = "研发"; form.directory = home.path
        archive = reopened
        let reader = try archive.projects.upsert(form)
        try archive.projects.add("发版前必须跑 check.sh --all", kind: .convention, project: home.path, readers: [])
        try archive.projects.add("市场渠道预算只给市场看", kind: .decision, project: home.path, readers: ["市场推广"])
        try db.save(archive)
        var local = try JSONSerialization.jsonObject(with: JSONEncoder().encode(a)) as! [String: Any]
        local["session"] = "local"
        local["folder"] = "/other/workspace"
        local["title"] = "GPU 验收报告"
        local["glimpse"] = ["算力分配", "复测数据"]
        let entry = try JSONDecoder().decode(ToolSession.self, from: JSONSerialization.data(withJSONObject: local))
        try db.keep(entry, [SavedTurn(key: "evidence", user: "GPU 验收", reply: "A-only GPU", date: nil)])
        for engine in Engine.localCases {
            let task = Assignment(role: .xdec, instruction: "reference-transport-probe", references: [reference])
            let reply = try await AgentClient(engine: engine, executable: cli, trusted: true, memoryProgram: program, memoryHome: home)
                .run(task, directory: home.path, thread: nil, referenceDatabase: file)
            precondition(reply.text == "reference-transport-ok")
            precondition(reply.memoryUsage.pages == 1 && reply.memoryUsage.errors == 1 && reply.memoryUsage.suggested == nil)
            let auto = Assignment(role: reader, instruction: "reference-transport-probe discovery-check GPU 验收报告 复测数据 历史")
            let discovered = try await AgentClient(engine: engine, executable: cli, trusted: true, memoryProgram: program, memoryHome: home)
                .run(auto, directory: home.path, thread: nil, referenceDatabase: file, discoverConversations: true)
            precondition(discovered.text == "reference-transport-ok")
            let metrics = discovered.memoryUsage
            precondition(metrics.suggested == true && metrics.hits == 1 && metrics.searches == 1 && metrics.pages == 1 && metrics.errors == 1)
            let fresh = Assignment(role: reader, instruction: "reference-transport-probe demand-check GPU")
            let onDemand = try await AgentClient(engine: engine, executable: cli, trusted: true, memoryProgram: program, memoryHome: home)
                .run(fresh, directory: home.path, thread: nil, referenceDatabase: file, discoverConversations: true)
            precondition(onDemand.memoryUsage.characters == 0 && onDemand.memoryUsage.suggested == nil)
            precondition(onDemand.memoryUsage.searches == 1 && onDemand.memoryUsage.hits == 1 && onDemand.memoryUsage.pages == 1)
            // Read-only work searches the same way.
            var fields = try JSONSerialization.jsonObject(with: JSONEncoder().encode(fresh)) as! [String: Any]
            fields["readOnly"] = true
            let reading = try JSONDecoder().decode(Assignment.self, from: JSONSerialization.data(withJSONObject: fields))
            let readOnly = try await AgentClient(engine: engine, executable: cli, trusted: true, memoryProgram: program, memoryHome: home)
                .run(reading, directory: home.path, thread: nil, referenceDatabase: file, discoverConversations: true)
            precondition(readOnly.memoryUsage.searches == 1 && readOnly.memoryUsage.hits == 1, "read-only discovery")
            // A member looks shared memory up and suggests one, through the same transport.
            let lookup = Assignment(role: reader, instruction: "reference-transport-probe recall-check 检查上线流程")
            let recall = archive.projects.recall(for: lookup, business: archive.business ?? Business())
            let recalled = try await AgentClient(engine: engine, executable: cli, trusted: true, memoryProgram: program, memoryHome: home)
                .run(lookup, directory: home.path, thread: nil, referenceDatabase: file, recall: recall)
            precondition(recalled.text == "reference-transport-ok" && recalled.proposals.map(\.text) == ["构建缓存目录改为 .build/cache"])
            print("\(engine.rawValue) explicit + discovery + read-only + member recall MCP transport: OK")
        }
    }
}

/// Deterministic local stand-in for each CLI. It launches the newly built
/// memory server with the exact transport configuration generated by AgentClient.
func checkReferenceTransport(_ args: [String], prompt: String) throws {
    if prompt.contains("recall-check") { return try checkRecallTransport(args, prompt: prompt) }
    let demand = prompt.contains("demand-check")
    let discovery = prompt.contains("discovery-check") || demand
    precondition(!prompt.contains("A-only GPU") && !prompt.contains("B-only GPU"))
    if demand {
        precondition(!prompt.contains("相关会话说明") && !prompt.contains("Codex:local") && !prompt.contains("复测数据"))
    } else if discovery {
        precondition(prompt.contains("【相关会话说明") && prompt.contains("Codex:local") && prompt.contains("workspace") && prompt.contains("复测数据") && !prompt.contains("Codex:a"))
    } else { precondition(prompt.contains("【参考对话引用】") && prompt.contains("Codex:a")) }
    let command: String, serverArgs: [String]
    if args[1] == "exec" {
        func config(_ key: String) -> Data { Data(args.first { $0.hasPrefix(key + "=") }!.dropFirst(key.count + 1).utf8) }
        command = try JSONDecoder().decode(String.self, from: config("mcp_servers.myteam.command"))
        serverArgs = try JSONDecoder().decode([String].self, from: config("mcp_servers.myteam.args"))
    } else {
        let file: URL
        if let i = args.firstIndex(of: "--mcp-config") {
            file = URL(fileURLWithPath: args[i+1]); precondition(args.contains("mcp__myteam__myteam_conversation"))
        } else {
            file = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".cursor/mcp.json")
        }
        let config = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
        let server = (config["mcpServers"] as! [String: Any])["myteam"] as! [String: Any]
        command = server["command"] as! String; serverArgs = server["args"] as! [String]
    }
    let server = Process(), input = Pipe(), output = Pipe()
    server.executableURL = URL(fileURLWithPath: command); server.arguments = serverArgs
    if serverArgs.contains("--references") {
        var env = ProcessInfo.processInfo.environment
        env.removeValue(forKey: MemoryUsage.variable)
        server.environment = env
    }
    server.standardInput = input; server.standardOutput = output
    try server.run()
    var requests = [
        #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#,
        #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"myteam_conversation","arguments":{"session":"Codex:a","query":"GPU","limit":1}}}"#,
        #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"myteam_conversation","arguments":{"session":"Cursor:b"}}}"#
    ]
    if discovery {
        requests[1] = requests[1].replacingOccurrences(of: "Codex:a", with: "Codex:local")
        requests.append(#"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"myteam_conversation","arguments":{"query":"复测数据"}}}"#)
    }
    if demand { requests.insert(requests.removeLast(), at: 1) }
    try input.fileHandleForWriting.write(contentsOf: Data((requests.joined(separator: "\n") + "\n").utf8))
    try input.fileHandleForWriting.close()
    let responses = output.fileHandleForReading.readDataToEndOfFile()
    server.waitUntilExit(); precondition(server.terminationStatus == 0)
    var replies = try String(decoding: responses, as: UTF8.self).split(separator: "\n").map {
        (try JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any])["result"] as! [String: Any]
    }
    if demand { replies.append(replies.remove(at: 1)) }
    precondition(replies.count == (discovery ? 4 : 3) && (replies[0]["tools"] as! [[String: Any]]).count == 1)
    precondition(replies[1]["isError"] as? Bool == false && replies[2]["isError"] as? Bool == true)
    if discovery {
        let notes = (replies[3]["content"] as! [[String:Any]])[0]["text"] as! String
        precondition(notes.contains("Codex:local") && !notes.contains("A-only GPU"))
    }
    let found = (replies[1]["content"] as! [[String: Any]])[0]["text"] as! String
    precondition(found.contains("A-only GPU") && !found.contains("B-only"))
    let thread = "ad258ad6-0e91-4155-92b8-c0daa7463cb6"
    if args[1] == "exec" {
        try "reference-transport-ok".write(toFile: args[args.firstIndex(of: "--output-last-message")!+1], atomically: true, encoding: .utf8)
        print("{\"type\":\"thread.started\",\"thread_id\":\"\(thread)\"}")
    } else {
        print("{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":false,\"session_id\":\"\(thread)\",\"result\":\"reference-transport-ok\"}")
    }
}

@MainActor func checkDiscovery() async throws {
    let root = try makeDatabaseTestFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appendingPathComponent("team.sqlite3")
    let db = try TeamDatabase(url: url)
    var archive = try db.load()
    archive.business = Business()
    var form = EmployeeForm()
    form.name = "研发-甲"; form.job = "研发"; form.directory = "/test/project"
    let member = try archive.projects.upsert(form)
    form = EmployeeForm()
    form.name = "研发-乙"; form.job = "研发"; form.directory = "/test/project"
    let other = try archive.projects.upsert(form)
    form = EmployeeForm()
    form.name = "市场-丙"; form.job = "市场推广"; form.directory = "/test/project"; form.unit = .marketing
    let marketer = try archive.projects.upsert(form)
    try db.save(archive)
    func add(_ id: String, folder: String = "/test/project", remote: Bool = false, secret: Bool = false) throws {
        let item = try JSONDecoder().decode(ToolSession.self, from: JSONSerialization.data(withJSONObject: [
            "engine": Engine.cursor.rawValue, "session": id, "title": "询价报告导出", "folder": folder, "remote": remote,
            "changed": 2, "exchanges": 1, "topics": [], "secret": secret, "glimpse": ["复核供应商异常", "确认验收结果"], "stamp": "r5 fixture"
        ]))
        try db.keep(item, [SavedTurn(key: id, user: "询价报告导出", reply: "历史样本标识 historicalkeyword 原始依据 \(id) v0.26.25 构建 155" + (id == "other" ? " 旭创 XC-MWRIST-01" : " XC-MWRIST-02"), date: nil)])
    }
    try add("allowed")
    try add("other", folder: "/other/testbench")
    try db.assign("Cursor:other", project: "Xuchuang")
    do {
        let activity = DailyBrief.ProjectActivity(try db.catalog())
        var book = Business()
        try book.collectProject("另一份档案", summary: "等待确认", keys: [])
        let project = try book.collectProject("Xuchuang", summary: "核对项目目标", keys: [])
        func next(_ book: Business) -> DailyBrief.Focus? {
            DailyBrief(month: OperatingMonth(), active: [], withoutBackup: [], customers: [],
                       business: book, activity: activity).focuses.first
        }
        precondition(next(book)?.action == .preview(project) && next(book)?.why.contains("询价报告导出") == true)
        try book.setGuide("改为核对导出范围", for: "Cursor:other")
        precondition(next(book)?.why.contains("核对导出范围") == true)
        book.excludeSession("Cursor:other", excluded: true)
        precondition(next(book)?.action != .preview(project))
        book.excludeSession("Cursor:other", excluded: false)
        book.setLevel(.none, .talks, for: Role.secretary.duty)
        precondition(next(book)?.action != .preview(project))
    }
    try add("agenda", folder: "/tmp/myteam-agenda-\(UUID())")
    try add("private", secret: true)
    try add("server", remote: true)
    try add("owned")
    try db.assign("Cursor:owned", owner: other.id)
    let grant = ConversationScope(employee: member.id, duty: member.duty, directory: "/test/project")
    var local = grant
    for q in ["好的！", "继续", "可以的", " OK ", "继续吧。"] {
        let job = Assignment(role: member, instruction: q)
        precondition(job.memoryDemand == .continuation && local.hint(for: job, database: url).isEmpty)
    }
    let ordinary = Assignment(role: member, instruction: "优化询价报告导出")
    precondition(ordinary.memoryDemand == .onRequest && local.hint(for: ordinary, database: url).isEmpty)
    for task in ["搜索谷歌竞品", "优化聊天对话框", "修复进度条", "查一下 GPU 服务器的显卡状态"] {
        precondition(MemoryDemand(task) == .onRequest)
    }
    let missed = Assignment(role: member, instruction: "查仿真仪器最新进度")
    precondition(!local.hint(for: missed, database: url).contains("Cursor:") && local.initial.isEmpty)
    var ledger = Business()
    var product = Product(); product.name = "夹具"
    ledger.products = [product]
    var company: [ProjectMemory] = []
    func brief(_ q: String) throws -> String {
        try Governance.background(for: member, task: q, business: ledger, customers: [], month: OperatingMonth(), company: company, relevantOnly: true)
    }
    let empty = try brief("好的")
    let catalog = try brief("查产品报价")
    precondition(empty.isEmpty && catalog.contains("夹具"))
    var rules = Workspace(live: true)
    try rules.add("发布前审批", kind: .convention, project: ProjectMemory.company, readers: [], topic: .rules)
    company = rules.companyMemories(for: member.duty)
    let followUp = try brief("继续")
    precondition(followUp.contains("发布前审批") && !followUp.contains("夹具"))
    var usage = MemoryUsage()
    usage.characters = 230; usage.suggested = true; usage.searches = 2; usage.hits = 1; usage.pages = 1
    let work = archive.projects.submit("测试记录", to: member)[0]
    ledger.trackMemory(work, usage: usage, tokens: TokenUsage(input: 200, cached: 150, output: 40))
    ledger.trackMemory(work, usage: usage, tokens: nil)
    let copy = try JSONDecoder().decode(Business.self, from: JSONEncoder().encode(ledger))
    let report = copy.memoryReport(members: [member]).joined()
    precondition(copy.memoryRuns?.count == 1 && report.contains("240 token") && report.contains("1/2") && report.contains("230 字"))
    precondition(copy.memoryReport(members: [member], duty: "销售").isEmpty)
    archive.projects.stop(work, reason: "验证完毕")
    let server = MemoryInterface(engine: .codex, database: url, quiet: true, references: [try grant.token])
    func read(_ input: [String:Any], denied: Bool = false) throws -> String {
        let req = try JSONSerialization.data(withJSONObject: ["id": 1, "method": "tools/call",
            "params": ["name":"myteam_conversation","arguments":input] as [String:Any]])
        let raw = server.answer(String(decoding: req, as: UTF8.self))!
        let reply = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as! [String:Any]
        let result = reply["result"] as! [String:Any]
        precondition(result["isError"] as? Bool == denied, "Unexpected discovery result: \(raw)")
        return (result["content"] as! [[String:Any]])[0]["text"] as! String
    }
    let page = ["session":"Cursor:allowed"]
    _ = try read(page, denied: true)
    let guide = try read(["query":"供应商"])
    precondition(guide.contains("Cursor:allowed") && guide.contains("验收结果") && !guide.contains("原始依据"))
    precondition(guide.contains("Cursor:other") && guide.contains("Xuchuang"))
    let otherPage = ["session":"Cursor:other"]
    let across = try read(otherPage)
    precondition(across.contains("原始依据 other"))
    let flagged = try db.catalog().first { $0.id == "Cursor:private" }!
    precondition(guide.contains(flagged.id) && !archive.business!.canDiscover(flagged, role: marketer))
    let restricted = ["session":flagged.id]
    let verified = try read(restricted)
    precondition(verified.contains("原始依据 private"))
    let marketing = ConversationScope(employee: marketer.id, duty: marketer.duty, directory: "/test/project")
    let otherServer = MemoryInterface(engine: .codex, database: url, quiet: true, references: [try marketing.token])
    let result = otherServer.answer(#"{"id":1,"method":"tools/call","params":{"name":"myteam_conversation","arguments":{"query":"供应商"}}}"#)!
    precondition(result.contains("Cursor:allowed") && !result.contains(flagged.id))
    archive.business?.excludeSession(flagged.id, excluded: true)
    try db.save(archive)
    _ = try read(restricted, denied: true)
    archive.business?.excludeSession(flagged.id, excluded: false)
    try db.save(archive)
    for id in ["owned","agenda","server"] {
        precondition(!guide.contains("Cursor:" + id))
        _ = try read(["session":"Cursor:" + id], denied: true)
    }
    let byProject = try read(["query":"xuchuang"])
    precondition(byProject.contains("Cursor:other") && !byProject.contains("Cursor:allowed"))
    let lookup = "查一下旭创项目的最新对话"
    precondition(SearchQuery.asks(lookup) && (SearchQuery(lookup)?.score("旭创") ?? 0) > 0)
    let typo = try read(["query":"xuhcuang"])
    precondition(typo.contains("Cursor:other") && typo.contains("近似命中 · xuchuang"))
    for query in ["旭创", lookup, "旭创最新进展", "XC-MWRIST-01"] {
        let hit = try read(["query":query])
        precondition(hit.contains("Cursor:other") && !hit.contains("Cursor:allowed"), query)
    }
    try db.assign("Cursor:other", owner: other.id)
    _ = try read(otherPage, denied: true)
    try db.assign("Cursor:other", owner: nil)
    archive.business?.excludeSession("Cursor:other", excluded: true)
    try db.save(archive)
    _ = try read(otherPage, denied: true)
    archive.business?.excludeSession("Cursor:other", excluded: false)
    for duty in DataSet.duties + ["运维","成员"] {
        precondition(archive.business?.level(.talks, for: duty) == .read)
    }
    try archive.business?.setGuide("验收结论见铝合金报价单", for: "Cursor:allowed")
    do {
        try archive.business?.setGuide("密码 123456", for: "Cursor:allowed")
        fatalError("unsafe guide")
    } catch {}
    try db.save(archive)
    let manual = try read(["query":"铝合金"])
    precondition(manual.contains("人工说明") && manual.contains("报价单"))
    try archive.business?.setGuide("", for: "Cursor:allowed")
    try db.save(archive)
    let cleared = try read(["query":"铝合金"])
    precondition(!cleared.contains("报价单"))
    let seen = local.hint(for: Assignment(role: member, instruction: "查样本标识最新进度"), database: url)
    precondition(local.initial.count == 1 && seen.contains("原文命中") && !seen.contains("原始依据"))
    let deep = try read(["query":"historicalkeyword"])
    precondition(deep.contains("原文命中") && !deep.contains("原始依据"))
    for term in ["0.26.25", "155"] {
        let version = try read(["query":term])
        precondition(version.contains("Cursor:allowed") && version.contains("Cursor:private"))
    }
    func cageHistory() throws -> String {
        var meter = MemoryUsage()
        return try CageMemory.background(for: Assignment(role: member, instruction: "查样本标识最新进度"),
            directory: "/test/project", database: url, recall: nil, discover: true, meter: &meter)
    }
    let history = try cageHistory()
    precondition(history.contains("原始依据 allowed") && !history.contains("原始依据 other") && !history.contains("原始依据 private"), history)
    let proof = try read(page)
    precondition(proof.contains("原始依据 allowed"))
    try db.assign("Cursor:allowed", owner: other.id)
    let afterReassignment = try cageHistory()
    precondition(!afterReassignment.contains("原始依据 allowed"))
    _ = try read(page, denied: true)
    try db.assign("Cursor:allowed", owner: nil)
    archive.business?.excludeSession("Cursor:allowed", excluded: true)
    try db.save(archive)
    _ = try read(page, denied: true)
    archive.business?.excludeSession("Cursor:allowed", excluded: false)
    try db.save(archive)
    _ = try read(page)
    archive.business?.setLevel(.none, .talks, for: member.duty)
    try db.save(archive)
    _ = try read(page, denied: true)
    _ = try read(["query":"供应商"], denied: true)
    let start = Calendar.current.startOfDay(for: Date())
    let end = Calendar.current.date(byAdding: .day, value: 1, to: start)!
    let review = SecretaryTurn("是说我今天用agent 做了什么事情", model: ModelChoice(engine: .codex), now: start.addingTimeInterval(10))
    precondition(review.needsHistory)
    precondition(!SecretaryTurn("继续", model: review.response.model).needsHistory)
    precondition(!SecretaryTurn("今天下午三点开会", model: review.response.model).needsHistory)
    let items = try db.catalog()
    let chosen = items.first { $0.id == "Cursor:other" }!
    let explicit = SecretaryTurn("核对一下", model: review.response.model, references: [ConversationReference(chosen)])
    let lookupResult = try await SecretaryHistory.load(explicit, database: url, workspace: archive.projects, allowed: true)
    precondition(lookupResult.content.contains("原始依据 other") && !lookupResult.content.contains("原始依据 allowed"))
    let keyword = SecretaryTurn("查一下旭创项目的最新对话", model: review.response.model)
    let search = try await SecretaryHistory.load(keyword, database: url, workspace: archive.projects, allowed: true)
    precondition(search.content.contains("原始依据 other") && !search.content.contains("原始依据 private"))
    for entry in items {
        try db.keep(entry.session, [
            SavedTurn(key: "old", user: "旧轮次", reply: "旧回复", date: start.addingTimeInterval(-1)),
            SavedTurn(key: "today", user: "日内问答", reply: "日内结果", date: start),
            SavedTurn(key: "future", user: "跨天问答", reply: "次日回复", date: end)
        ])
    }
    let digest = try await SecretaryHistory.load(review, database: url, workspace: archive.projects, allowed: true)
    precondition(Set(digest.sessions ?? []) == ["Cursor:allowed", "Cursor:other"])
    precondition(digest.content.contains("日内结果") && !["旧回复", "次日回复", "原始依据"].contains(where: digest.content.contains))
    let denied = try await SecretaryHistory.load(review, database: url, workspace: archive.projects, allowed: false)
    precondition(denied.sessions == nil && !denied.content.contains("日内结果"))
    let secretary = ConversationScope(employee: Role.secretary.id, duty: Role.secretary.duty, directory: "")
    let reader = MemoryInterface(engine: .codex, database: url, quiet: true, references: [try secretary.token])
    let request = #"{"id":1,"method":"tools/call","params":{"name":"myteam_conversation","arguments":{"query":"供应商"}}}"#
    let raw = reader.answer(request)!
    precondition(raw.contains("Cursor:other") && !raw.contains("Cursor:private"))
    let readPage = #"{"id":2,"method":"tools/call","params":{"name":"myteam_conversation","arguments":{"session":"Cursor:other"}}}"#
    precondition(reader.answer(readPage)!.contains("次日回复"))
    archive.business?.setLevel(.none, .talks, for: Role.secretary.duty)
    try db.save(archive)
    precondition(!reader.answer(readPage)!.contains("次日回复") && !reader.answer(request)!.contains("Cursor:other"))
    print("PASS: secretary date boundaries, undated turns, owner, private, remote, manual and keyword history")
    print("Discovery checks: keyword, source, global project access, per-page authorization, owner, secret, remote, revocation OK")
}

/// The fake CLI's side of a member lookup: the interface it starts offers recall and propose, nothing else.
func checkRecallTransport(_ args: [String], prompt: String) throws {
    precondition(prompt.contains("【共享记忆检索】") && !prompt.contains("市场渠道预算"))
    let command: String, serverArgs: [String]
    if args[1] == "exec" {
        func config(_ key: String) -> Data { Data(args.first { $0.hasPrefix(key + "=") }!.dropFirst(key.count + 1).utf8) }
        command = try JSONDecoder().decode(String.self, from: config("mcp_servers.myteam.command"))
        serverArgs = try JSONDecoder().decode([String].self, from: config("mcp_servers.myteam.args"))
        precondition(serverArgs.contains("--recall") && !serverArgs.contains("--references"))
    } else {
        let file = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".cursor/mcp.json")
        let config = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
        let server = (config["mcpServers"] as! [String: Any])["myteam"] as! [String: Any]
        command = server["command"] as! String; serverArgs = server["args"] as! [String]
        precondition(ProcessInfo.processInfo.environment[MemberRecall.variable] != nil)
    }
    let server = Process(), input = Pipe(), output = Pipe()
    server.executableURL = URL(fileURLWithPath: command); server.arguments = serverArgs
    server.standardInput = input; server.standardOutput = output
    try server.run()
    let requests = [
        #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#,
        #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"myteam_recall","arguments":{"query":"上线"}}}"#,
        #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"myteam_propose","arguments":{"kind":"决策","text":"构建缓存目录改为 .build/cache"}}}"#,
        #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"myteam_remember","arguments":{"project":"/","kind":"决策","text":"直接写入"}}}"#
    ]
    try input.fileHandleForWriting.write(contentsOf: Data((requests.joined(separator: "\n") + "\n").utf8))
    try input.fileHandleForWriting.close()
    let responses = output.fileHandleForReading.readDataToEndOfFile()
    server.waitUntilExit(); precondition(server.terminationStatus == 0)
    let replies = try String(decoding: responses, as: UTF8.self).split(separator: "\n").map {
        (try JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any])["result"] as! [String: Any]
    }
    let names = (replies[0]["tools"] as! [[String: Any]]).compactMap { $0["name"] as? String }
    precondition(names == ["myteam_recall", "myteam_propose"], "\(names)")
    let found = (replies[1]["content"] as! [[String: Any]])[0]["text"] as! String
    precondition(found.contains("check.sh --all") && !found.contains("市场渠道预算"), found)
    precondition(replies[2]["isError"] as? Bool == false && replies[3]["isError"] as? Bool == true)
    let thread = "ad258ad6-0e91-4155-92b8-c0daa7463cb6"
    if args[1] == "exec" {
        try "reference-transport-ok".write(toFile: args[args.firstIndex(of: "--output-last-message")!+1], atomically: true, encoding: .utf8)
        print("{\"type\":\"thread.started\",\"thread_id\":\"\(thread)\"}")
    } else {
        print("{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":false,\"session_id\":\"\(thread)\",\"result\":\"reference-transport-ok\"}")
    }
}

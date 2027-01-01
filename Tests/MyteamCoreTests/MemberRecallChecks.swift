import Foundation
import MyteamCore

/// A member looks shared memory up on its own: only what its job may read, read-only work included, greetings never.
@MainActor func checkMemberRecall() throws {
    let root = try makeDatabaseTestFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let phone = root.appendingPathComponent("phone.json"), mac = root.appendingPathComponent("mac.json")
    let active = InstallationMemory.inspect(phone: phone, mac: mac) { args in
        if args.first == "list" {
            return Data(#"{"result":{"devices":[{"identifier":"12345678-1234-1234-1234-123456789ABC","hardwareProperties":{"deviceType":"iPhone"},"connectionProperties":{"pairingState":"paired","transportType":"wired"}}]}}"#.utf8)
        }
        return Data(#"{"result":{"apps":[{"name":"Myteam","bundleIdentifier":"sale.myteam.phone.dev","version":"2.3.4","bundleVersion":"123"},{"name":"Myteam","bundleIdentifier":"sale.myteam.phonefake","version":"1.0","bundleVersion":"1"}]}}"#.utf8)
    }
    precondition(active.contains("2.3.4（123）") && !active.contains("phone.dev"), active)
    let offline = InstallationMemory.inspect(phone: phone, mac: mac) { _ in throw CocoaError(.fileReadUnknown) }
    precondition(offline.contains("当前实装未知") && offline.contains("历史核验 2.3.4"), offline)
    precondition(InstallationMemory.history(["query":"iPhone"], mac: mac, phone: phone).contains("2.3.4"))
    precondition(InstallationMemory.history(["query":"财报"], mac: mac, phone: phone).isEmpty)

    var team = Workspace(live: true)
    var form = EmployeeForm()
    form.name = "研发-查"; form.job = "研发"; form.directory = "/test/recall"
    let dev = try team.upsert(form)
    form = EmployeeForm()
    form.name = "市场-查"; form.job = "市场推广"; form.directory = "/test/recall"; form.unit = .marketing
    let marketer = try team.upsert(form)
    form = EmployeeForm()
    form.name = "研发-别处"; form.job = "研发"; form.directory = "/test/elsewhere"
    _ = try team.upsert(form)
    let business = Business()

    try team.add("发版前必须跑 check.sh --all", kind: .convention, project: "/test/recall", readers: [])
    // Pushed once, then read: the member's conversation will not be given it again.
    let first = team.submit("整理构建脚本", to: dev)[0]
    let brief = team.memoryBrief(for: dev)
    precondition(brief?.items.contains { $0.text.contains("check.sh --all") } == true, "pushed with the first task")
    team.finish(first, summary: "已整理。", memory: brief)
    precondition(team.memoryBrief(for: dev)?.items.contains { $0.text.contains("check.sh --all") } != true, "not pushed twice")

    try team.add("市场渠道预算只给市场看", kind: .decision, project: "/test/recall", readers: [marketer.duty])
    let old = try team.add("旧的上线窗口是周五", kind: .decision, project: "/test/recall", readers: [])
    team.retire(old)
    try team.add("别处项目的上线流程", kind: .convention, project: "/test/elsewhere", readers: [])
    try team.add("公司统一用人民币报价", kind: .convention, project: ProjectMemory.company, readers: [], topic: .rules)
    try team.add("销售提成按季度结算", kind: .convention, project: ProjectMemory.company, readers: ["销售"], topic: .rules)

    // A suggestion made through the interface waits for the user.
    let task = Assignment(role: dev, instruction: "检查一下上线流程")
    precondition(task.looksUp)
    let recall = try team.recall(for: task, business: business).unwrap("ordinary work can look up")
    let snapshot = root.appendingPathComponent("recall.json"), proposals = root.appendingPathComponent("proposals")
    try JSONEncoder().encode(recall).write(to: snapshot)
    try Data().write(to: proposals)
    let server = MemoryInterface(engine: .codex, database: root.appendingPathComponent("missing.sqlite3"), quiet: true,
                                 recall: snapshot, proposals: proposals)
    func call(_ name: String, _ arguments: [String: Any]) throws -> (error: Bool, text: String) {
        let request = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": "tools/call",
                                                                  "params": ["name": name, "arguments": arguments] as [String: Any]])
        let raw = server.answer(String(decoding: request, as: UTF8.self))!
        let result = (try JSONSerialization.jsonObject(with: Data(raw.utf8)) as! [String: Any])["result"] as! [String: Any]
        return (result["isError"] as! Bool, (result["content"] as! [[String: Any]])[0]["text"] as! String)
    }
    let listed = server.answer(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#)!
    precondition(listed.contains("myteam_recall") && listed.contains("myteam_propose") && !listed.contains("myteam_remember"), listed)
    let denied = ["市场渠道预算", "旧的上线窗口", "别处项目", "销售提成"]
    var cageMeter = MemoryUsage()
    for instruction in ["检查一下上线流程", "继续"] {
        let excerpt = try CageMemory.background(for: Assignment(role: dev, instruction: instruction),
            directory: "/test/recall", database: root.appendingPathComponent("missing.sqlite3"),
            recall: recall, discover: false, meter: &cageMeter)
        precondition(excerpt.contains("check.sh --all") && !denied.contains(where: excerpt.contains), excerpt)
    }
    var roundTrip = team
    let throughCage = roundTrip.submit("继续", to: dev)[0]
    roundTrip.finish(throughCage, summary: "已验证。\n```myteam-memory\n进度：构建标记 Lime-435 已核对\n```",
                     on: .claude, thread: UUID())
    for engine in [Engine.codex, .cursor] {
        let updates = roundTrip.memoryBrief(for: dev, on: engine)
        precondition(updates?.items.contains { $0.text.contains("Lime-435") } == true, "Cage writes back for the next tool")
    }
    // 上线 is written as 发版 in the memory: found through the built-in synonyms.
    let found = try call("myteam_recall", ["query": "上线"])
    precondition(!found.error && found.text.contains("check.sh --all") && !denied.contains(where: found.text.contains), found.text)
    let everything = try call("myteam_recall", [:])
    precondition(everything.text.contains("check.sh --all") && everything.text.contains("人民币报价") && !denied.contains(where: everything.text.contains), everything.text)
    let missed = try call("myteam_recall", ["query": "销售提成"])
    precondition(!missed.error && !missed.text.contains("按季度结算"), missed.text)
    let direct = try call("myteam_remember", ["project": "/test/recall", "kind": "决策", "text": "直接写入"])
    precondition(direct.error, "no direct writes")
    let talks = try call("myteam_conversation", ["query": "上线"])
    precondition(talks.error, "no conversations without a scope")
    let folder = try call("myteam_recall", ["query": "上线", "project": "/test/elsewhere"])
    precondition(folder.error, "no other folders")

    let proposed = try call("myteam_propose", ["kind": "决策", "text": "构建缓存目录改为 .build/cache"])
    precondition(!proposed.error && proposed.text.contains("待批准"), proposed.text)
    let secret = try call("myteam_propose", ["kind": "决策", "text": "api_key=sk-123456789012345678901234"])
    precondition(secret.error, "no secrets")
    for i in 0..<6 { _ = try call("myteam_propose", ["kind": "进度", "text": "第 \(i) 步完成"]) }
    let held = MemberProposal.read(proposals)
    precondition(held.count == MemberRecall.proposalLimit && held[0].text == "构建缓存目录改为 .build/cache", "\(held)")
    let second = team.submit("检查一下上线流程", to: dev)[0]
    team.finish(second, summary: "已检查。", proposals: held)
    let waiting = team.memories.filter { $0.pending && $0.project == "/test/recall" }
    precondition(waiting.count == MemberRecall.proposalLimit && waiting.allSatisfy { !$0.inUse && $0.employeeID == dev.id }, "pending until approved")
    let again = try team.recall(for: task, business: business).unwrap("still looks up")
    try JSONEncoder().encode(again).write(to: snapshot)
    let later = MemoryInterface(engine: .codex, database: root, quiet: true, recall: snapshot)
    let reread = later.answer(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"myteam_recall","arguments":{"query":"构建缓存"}}}"#)!
    precondition(!reread.contains(".build/cache") && !later.answer(#"{"jsonrpc":"2.0","id":3,"method":"tools/list"}"#)!.contains("myteam_propose"), reread)
    try team.approve(waiting[0])
    precondition(team.recall(for: task, business: business)?.isEmpty == false)

    // Read-only work and reviews look things up; greetings never do.
    var fields = try JSONSerialization.jsonObject(with: JSONEncoder().encode(task)) as! [String: Any]
    fields["readOnly"] = true
    let reading = try JSONDecoder().decode(Assignment.self, from: JSONSerialization.data(withJSONObject: fields))
    precondition(reading.looksUp && team.recall(for: reading, business: business) != nil, "read-only work looks up")
    for greeting in ["大家好！", "@研发-查 谢谢", "辛苦了"] {
        let hello = Assignment(role: dev, instruction: greeting)
        precondition(hello.isSmallTalk && !hello.looksUp && team.recall(for: hello, business: business) == nil, greeting)
    }
    // The other job sees its own decision and not the developer's pending suggestions.
    let theirs = try team.recall(for: Assignment(role: marketer, instruction: "渠道预算"), business: business).unwrap("marketer")
    let encoded = String(decoding: try JSONEncoder().encode(theirs), as: UTF8.self)
    precondition(encoded.contains("市场渠道预算") && !encoded.contains(".build/cache"), encoded)
    print("Member recall checks: visible unpushed memory, pending/archived/other job/other folder denied, synonyms, pending proposals, read-only, greetings OK")
}

private extension Optional {
    func unwrap(_ what: String) throws -> Wrapped {
        guard let self else { throw ClientError(what) }
        return self
    }
}


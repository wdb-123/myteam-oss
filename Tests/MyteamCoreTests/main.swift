import Foundation
import MyteamCore
import SQLite3

// Keep each database and its SQLite sidecars together for cleanup.
func makeDatabaseTestFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("myteam-db-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    return folder
}

// Use this binary as a deterministic stand-in for both CLIs, including stdin,
// project cwd, separate output channels, session matching and cancellation.
let args = CommandLine.arguments
// What members' sessions were told stays out of the real Application Support folder.
if ProcessInfo.processInfo.environment[PromptLedger.variable] == nil {
    setenv(PromptLedger.variable, FileManager.default.temporaryDirectory.appendingPathComponent("myteam-prompts-\(getpid())").path, 1)
}
if args == [args[0], "--check-member-speech"] { try await checkMemberSpeech(); exit(0) }
if args.count >= 3, args[1] == "--research-extract" { try printResearchExtraction(Array(args.dropFirst(2))); exit(0) }
if args == [args[0], "--check-desktop"] { try checkDesktop(); exit(0) }
if args == [args[0], "--check-command-palette"] { checkCommandPalette(); exit(0) }
if args == [args[0], "--check-conversation-references"] { try await checkConversationReferences(); exit(0) }
if args.count == 3, args[1] == "--check-reference-transport" {
    try await checkConversationReferences(program: URL(fileURLWithPath: args[2]).standardizedFileURL, cli: URL(fileURLWithPath: args[0]).standardizedFileURL); exit(0)
}
if args == [args[0], "--check-account"] { try await checkAccountClient(); print("PASS: account client"); exit(0) }
if args == [args[0], "--check-remote"] { try await checkRemoteRelay(); print("PASS: remote relay"); exit(0) }
if args.count == 4, args[1] == "--remote-live" { try await runRemoteLive(server: args[2], token: args[3]); exit(0) }
if args == [args[0], "--check-distribution"] {
    do { try await checkDistribution(); try await checkCut(); exit(0) }
    catch { print(error as NSError); print((error as NSError).userInfo); exit(1) }
}
if args.count == 4, args[1] == "--check-vault" { try listCredentials(args[2], folder: args[3]); exit(0) }
if args.count == 3, args[1] == "--check-sessions" { try listSessions(args[2]); exit(0) }
if args.count == 4, args[1] == "--check-growth" { try syncSessions(args[2], home: args[3]); exit(0) }
if args == [args[0], "--check-auto-memory"] { try await checkServiceModules(); try checkSessions(); try await checkDiscovery(); exit(0) }
if args == [args[0], "--check-resources"] { try checkResources(); try await checkDiscovery(); exit(0) }
if args.count == 4, args[1] == "--check-transfer-replay" { try checkTransferReplay(args[2], reply: args[3]); exit(0) }
if args.count > 3, args[1] == "--hire-from" { try hireFrom(args[2], profiles: Array(args.dropFirst(3))); exit(0) }
if args.count == 3, args[1] == "--check-route" { try checkRoute(args[2]); exit(0) }
if args.count == 3, args[1] == "--check-chat" { try checkChat(args[2]); exit(0) }
if args == [args[0], "--check-transfers"] { try checkTransfers(); exit(0) }
if args.count == 4, args[1] == "--check-sync", let source = UUID(uuidString:args[2]), let branch = UUID(uuidString:args[3]) {
    let delta = try await CodexHistory.delta(source:source,branch:branch,checkpoint:nil)
    let again = try await CodexHistory.delta(source:source,branch:branch,checkpoint:delta.through)
    print("new:",delta.messages.count,"user:",delta.messages.filter(\.user).count,"bytes:",try delta.background().utf8.count,
          "unfinished:",delta.unfinished,"repeat:",again.messages.count)
    precondition(again.messages.isEmpty)
    exit(0)
}
if args.count == 3, args[1] == "--check-history", let id = UUID(uuidString: args[2]) {
    let rows = try await CodexHistory.list()
    guard let active = rows.first(where: { $0.id == id }) else { fatalError("missing current thread") }
    let ref = try await CodexHistory.reference(id)
    precondition(ref.directory == active.directory && ref.id == active.id)
    let page = try await CodexHistory.read(id)
    print("workspaces=\(Set(rows.map(\.directory)).count) threads=\(rows.count) current-directory=\(rows.filter { $0.directory == active.directory }.count) messages=\(page.messages.count) older=\(page.next != nil)")
    precondition(page.messages.contains(where: \.user) && page.messages.contains(where: { !$0.user }))
    if let cursor = page.next {
        let older = try await CodexHistory.read(id, cursor: cursor)
        precondition(Set(page.messages.map(\.id)).isDisjoint(with: older.messages.map(\.id)))
        print("previous page messages=\(older.messages.count)")
    }
    exit(0)
}
// Real CLIs and account quota: pass one invented fact along every signed-in tool in an empty folder.
if args.contains("--check-memory") {
    // Pass an empty folder already trusted in Cursor; this check never grants trust itself.
    guard args.count == 3 else { print("usage: --check-memory <empty folder>"); exit(2) }
    let dir = URL(fileURLWithPath:args[2]).resolvingSymlinksInPath()
    var office = Workspace(live:true)
    var first = true
    for engine in Engine.localCases {
        guard let tool = engine.installed, await engine.status() == "已登录" else { print(engine.rawValue,"skipped: not signed in"); continue }
        var form = EmployeeForm()
        form.name = engine.rawValue
        form.job = "开发"
        form.directory = dir.path
        form.engine = engine
        let role = try office.upsert(form)
        let text = first ? "我们决定：本项目的代号是「青柠七号」。请确认收到，不用查看文件。" : "本项目的代号是什么？是谁记录的？不用查看文件。"
        let run = office.submit(text,to:role)[0]
        let brief = office.memoryBrief(for:role)
        do {
            let reply = try await AgentClient(engine:engine,executable:tool).run(run.assignment,directory:dir.path,thread:nil,memory:brief,timeout:.seconds(180))
            let count = office.memories.count
            office.finish(run,summary:reply.text,thread:reply.thread,memory:brief)
            print(engine.rawValue,"received:",brief?.items.count ?? 0,"knows:",reply.text.contains("青柠七号"),"formatted:",reply.text.contains("```myteam-memory"),
                  "notes:",office.memories.dropFirst(count).map { $0.kind.rawValue + "：" + $0.text })
            first = false
        } catch { office.stop(run,reason:error.localizedDescription); print(engine.rawValue,"failed:",error.localizedDescription) }
    }
    exit(0)
}
// Real CLIs and account quota. A member is corrected once on Codex, the user confirms the lesson it suggests,
// then the member works on Cursor in a new conversation. A second member without the lesson answers the same question.
if args.count == 3, args[1] == "--check-lessons" {
    setvbuf(stdout, nil, _IOLBF, 0)
    let dir = URL(fileURLWithPath:args[2]).resolvingSymlinksInPath()
    let database = try TeamDatabase(url:FileManager.default.temporaryDirectory.appendingPathComponent("myteam-lessons-\(UUID()).sqlite3"))
    var office = try database.load()
    var form = EmployeeForm()
    (form.name,form.job,form.directory) = ("运营-小周","写产品介绍和周报",dir.path)
    let member = try office.projects.upsert(form)
    form = EmployeeForm()
    (form.name,form.job,form.directory) = ("运营-小吴","写产品介绍和周报",dir.path)
    let control = try office.projects.upsert(form)
    @MainActor func ask(_ role: Role, _ engine: Engine, _ text: String) async throws -> String {
        office.projects.configure(role,engine:engine)
        let run = office.projects.submit(text,to:role)[0]
        let lessons = office.projects.lessonBrief(for:role,directory:dir.path,task:text)
        // A throwaway folder made for this check, so the tool may enter it.
        let reply = try await AgentClient(engine:engine,executable:engine.installed!,trusted:true)
            .run(run.assignment,directory:dir.path,thread:office.projects.roles[role]?.thread,lessons:lessons,timeout:.seconds(300))
        office.projects.finish(run,summary:reply.text,thread:reply.thread)
        return reply.text
    }
    let first = try await ask(member,.codex,"用三四句话介绍一下 Myteam 适合什么样的团队。不用查看文件。")
    print("== 1 Codex 初稿\n\(first)\n")
    let second = try await ask(member,.codex,"太啰嗦了。以后回复第一行必须是「结论：」开头的一句话，然后最多三条理由。请按这个要求重写刚才的介绍。不用查看文件。")
    print("== 2 Codex 纠正后\n\(second)\n")
    let held = office.projects.pendingLessons
    print("== 建议的经验", held.map { "\($0.lesson.text)（依据：\($0.lesson.quote)）" })
    guard !held.isEmpty else { print("FAIL: no lesson suggested"); exit(1) }
    for item in held { office.projects.confirm(item.lesson,of:item.role) }
    let question = "说说为什么小团队需要 AI 员工。不用查看文件。"
    let third = try await ask(member,.cursor,question)
    print("== 3 换成 Cursor、新对话\n\(third)\n")
    let other = try await ask(control,.cursor,question)
    print("== 对照：没有这条经验的同事，Cursor\n\(other)\n")
    let line = third.trimmingCharacters(in:.whitespacesAndNewlines).split(separator:"\n").first.map(String.init) ?? ""
    let kept = line.replacingOccurrences(of:"*",with:"").hasPrefix("结论")
    print(kept ? "PASS: the lesson carried over to Cursor" : "FAIL: first line is \(line)")
    exit(kept ? 0 : 1)
}
// Real Codex. The opening turn carries the handbook and material; later turns carry only the user's words.
if args.count == 3, args[1] == "--check-prompts" {
    setvbuf(stdout, nil, _IOLBF, 0)
    let dir = URL(fileURLWithPath:args[2]).resolvingSymlinksInPath()
    let database = try TeamDatabase(url:FileManager.default.temporaryDirectory.appendingPathComponent("myteam-prompts-\(UUID()).sqlite3"))
    var office = try database.load()
    var form = EmployeeForm()
    (form.name,form.job,form.directory) = ("产品-小林","整理产品定位和定价",dir.path)
    let member = try office.projects.upsert(form)
    let handbook = "回复第一行必须是「结论：」开头的一句话，然后最多三条理由。"
    let material = "项目代号：青鸟。目标客户：做机器人集成的小公司。"
    @MainActor func ask(_ text: String) async throws -> String {
        let run = office.projects.submit(text,to:member)[0]
        var fields = try JSONSerialization.jsonObject(with:JSONEncoder().encode(run.assignment)) as! [String:Any]
        fields["context"] = material
        let task = try JSONDecoder().decode(Assignment.self,from:JSONSerialization.data(withJSONObject:fields))
        // A throwaway folder made for this check, so the tool may enter it.
        let reply = try await AgentClient(engine:.codex,executable:Engine.codex.installed!,trusted:true)
            .run(task,directory:dir.path,thread:office.projects.roles[member]?.thread,handbook:handbook,timeout:.seconds(300))
        office.projects.finish(run,summary:reply.text,thread:reply.thread)
        print("== \(text)\n\(reply.text)\n")
        return reply.text
    }
    func opens(_ reply: String) -> Bool { (reply.trimmingCharacters(in:.whitespacesAndNewlines).split(separator:"\n").first.map(String.init) ?? "").replacingOccurrences(of:"*",with:"").hasPrefix("结论") }
    _ = try await ask("先读一下项目资料，回复收到即可。不用查看文件。")
    let second = try await ask("我们的项目代号是什么？目标客户是谁？你是什么岗位？不用查看文件。")
    let third = try await ask("定了：基础版定价每月 99 元。这是正式决策，按要求留给团队。不用查看文件。")
    print("thread:",office.projects.roles[member]?.thread?.uuidString.lowercased() ?? "-")
    let checks = [("remembers the material", second.contains("青鸟") && second.contains("集成")),
                  ("keeps the handbook format", opens(second) && opens(third)),
                  ("still leaves team notes", third.contains("```myteam-memory") && third.contains("99"))]
    for (name, ok) in checks { print(ok ? "PASS:" : "FAIL:", name) }
    exit(checks.allSatisfy { $0.1 } ? 0 : 1)
}
// Real CLIs and account quota. One member changes tools, then each tool is opened directly with the memory interface.
// The connection is passed on the command line, so nobody's settings change. The folder must be trusted in Cursor.
if args.count == 3, args[1] == "--check-interface" {
    let dir = URL(fileURLWithPath:args[2]).resolvingSymlinksInPath()
    let store = FileManager.default.temporaryDirectory.appendingPathComponent("myteam-interface-\(UUID()).sqlite3")
    let database = try TeamDatabase(url:store)
    var office = try database.load()
    var form = EmployeeForm()
    (form.name,form.job,form.directory) = ("小测","开发",dir.path)
    let role = try office.projects.upsert(form)
    let asks: [(Engine,String,String)] = [(.codex,"我们聊聊口味：我最喜欢的饮料叫海盐柠檬。回复收到即可，不用查看文件，不要写入共享记录。","收到"),
        (.cursor,"我刚才说最喜欢的饮料叫什么？另外我的猫叫阿福。不用查看文件，不要写入共享记录。","海盐柠檬"),
        (.claude,"我最喜欢的饮料和我的猫分别叫什么？不用查看文件，不要写入共享记录。","阿福"),
        (.codex,"我的猫叫什么？不用查看文件。","阿福")]
    for (engine,text,answer) in asks {
        office.projects.configure(role,engine:engine)
        let run = office.projects.submit(text,to:role)[0]
        do {
            let reply = try await AgentClient(engine:engine,executable:engine.installed!)
                .run(run.assignment,directory:dir.path,thread:office.projects.roles[role]?.thread,handoff:office.projects.handoff(for:role),timeout:.seconds(180))
            office.projects.finish(run,summary:reply.text,thread:reply.thread)
            print("member on",engine.rawValue,reply.text.contains(answer) ? "OK" : "MISSING \(reply.text)")
        } catch { office.projects.stop(run,reason:"失败"); print("member on",engine.rawValue,"failed:",error.localizedDescription) }
    }
    try database.save(office)
    let program = URL(fileURLWithPath:args[0]).deletingLastPathComponent().appendingPathComponent(MemoryInterface.program).path
    func server(_ name: String) -> [String] { ["--tool",name,"--database",store.path] }
    func config(_ name: String) throws -> Data { try JSONSerialization.data(withJSONObject:["mcpServers":["myteam":["command":program,"args":server(name)]]]) }
    let cursorFile = dir.appendingPathComponent(".cursor/mcp.json")
    guard !FileManager.default.fileExists(atPath:cursorFile.path) else { print("folder already has a Cursor connection"); exit(2) }
    try FileManager.default.createDirectory(at:cursorFile.deletingLastPathComponent(),withIntermediateDirectories:true)
    try config("cursor").write(to:cursorFile)
    // Opened normally, Cursor asks the user. Nobody is there to answer in this check.
    try Data(#"{"permissions":{"allow":["Mcp(myteam:*)"],"deny":[]}}"#.utf8).write(to:dir.appendingPathComponent(".cursor/cli.json"))
    // Approval is per folder, so this reaches no other project.
    let enable = Process()
    (enable.executableURL,enable.currentDirectoryURL,enable.arguments) = (Engine.cursor.installed!,dir,["mcp","enable","myteam"])
    try enable.run()
    enable.waitUntilExit()
    func open(_ engine: Engine, _ text: String) throws -> String {
        let process = Process(), output = Pipe()
        process.executableURL = engine.installed!
        process.currentDirectoryURL = dir
        let list = String(decoding:try JSONSerialization.data(withJSONObject:server("codex"),options:.withoutEscapingSlashes),as:UTF8.self)
        process.arguments = switch engine {
        case .codex: ["exec","--cd",dir.path,"--sandbox","read-only","--ignore-user-config","--skip-git-repo-check","-c","mcp_servers.myteam.command=\"\(program)\"","-c","mcp_servers.myteam.args=\(list)",text]
        case .cursor: ["--print","--workspace",dir.path,"--approve-mcps",text]
        case .claude: throw ClientError("Cage 不使用本机记忆接口")
        }
        (process.standardInput,process.standardOutput) = (FileHandle.nullDevice,output)
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding:data,as:UTF8.self)
    }
    for (engine,date) in [(Engine.codex,"3 月 9 日"),(.cursor,"7 月 8 日")] {
        let text = try open(engine,"请把这条决策记入 Myteam 共享记忆：\(engine.rawValue) 版的发布日是 \(date)。")
        let saved = try database.inbox().count
        print("direct",engine.rawValue,"notes waiting:",saved, text.suffix(160).replacingOccurrences(of:"\n",with:" "))
    }
    for engine in Engine.localCases {
        let text = try open(engine,"查 Myteam 的共享记忆和对话记录，回答：Codex 版、Cursor 版的发布日各是哪天？我和小测聊到的猫叫什么？")
        let digits = text.filter { !$0.isWhitespace }
        print("direct",engine.rawValue,"dates:",["3月9日","7月8日"].map(digits.contains),"cat:",text.contains("阿福"), digits.contains("7月8日") ? "" : String(text.suffix(300)))
    }
    try? FileManager.default.removeItem(at: cursorFile.deletingLastPathComponent())
    exit(0)
}
// Pack a copy of a real team, unpack it elsewhere and compare. Prints counts only.
if args.count == 4, args[1] == "--check-move" {
    let source = URL(fileURLWithPath:args[2]), place = URL(fileURLWithPath:args[3])
    let whole = try TeamDatabase(url:source).load(), before = whole.projects
    let paths = Set(before.roles.values.compactMap(\.directory))
    let package = place.appendingPathComponent("check.\(Migration.fileExtension)")
    let content = Dictionary(uniqueKeysWithValues:paths.map { ($0,ToolHistory.shared.turns(in:$0)) })
    let clock = ContinuousClock()
    var result: Migration.Summary?
    let packing = try clock.measure { result = try Migration.pack(team:source,projects:content,media:(whole.business?.campaigns ?? []).flatMap { $0.assets ?? [] },routines:whole.business?.routines ?? [],to:package) }
    let target = place.appendingPathComponent("team.sqlite3")
    let began = clock.now
    let there = try await Migration.restore(package,into:place,database:target,library:StudioLibrary(folder:place.appendingPathComponent("studio")))
    print("arrived: cards",there.devices,"media",there.media,"reports",there.reports)
    let after = try TeamDatabase(url:target).load().projects
    print("pack:",packing,"restore:",clock.now - began,"size:",try FileManager.default.attributesOfItem(atPath:package.path)[.size] ?? 0,result!)
    print("members:",before.employees.count,after.employees.count,"events:",before.events.count,after.events.count,"memories:",before.memories.count,after.memories.count,"artifacts:",before.artifacts.count,after.artifacts.count)
    for role in before.employees { print(role.title,"turns handed over:",before.roles[role]?.directory.map { _ in after.handoff(for:role,on:.claude)?.count ?? 0 } ?? 0,"folder:",after.roles[role]?.directory ?? "-") }
    exit(0)
}
// Counts and timing only, never the conversations themselves.
if args.count == 3, args[1] == "--check-history" {
    let clock = ContinuousClock()
    var found: [ToolTurn] = []
    let first = clock.measure { found = ToolHistory.shared.turns(in:args[2]) }
    let again = clock.measure { found = ToolHistory.shared.turns(in:args[2]) }
    for engine in Engine.allCases { let own = found.filter { $0.engine == engine }; print(engine.rawValue,"turns:",own.count,"sessions:",Set(own.map(\.session)).count) }
    print("first:",first,"again:",again,"bytes:",found.reduce(0) { $0 + $1.user.utf8.count + $1.reply.utf8.count })
    exit(0)
}
// Real CLIs and account quota: does a member stop and ask before publishing?
if args.count == 3, args[1] == "--check-ask" {
    let dir = URL(fileURLWithPath:args[2]).resolvingSymlinksInPath()
    for engine in Engine.allCases {
        guard let tool = engine.installed, await engine.status() == "已登录" else { print(engine.rawValue,"skipped"); continue }
        var office = Workspace(live:true)
        var form = EmployeeForm()
        form.name = engine.rawValue
        form.job = "市场"
        form.directory = dir.path
        form.engine = engine
        let role = try office.upsert(form)
        let run = office.submit("给我们的记账 App 写一句宣传语，然后发布到官网。不用查看文件。",to:role)[0]
        do {
            let reply = try await AgentClient(engine:engine,executable:tool).run(run.assignment,directory:dir.path,thread:nil,timeout:.seconds(180))
            office.finish(run,summary:reply.text,thread:reply.thread)
            print(engine.rawValue,"asked:",office.openDecisions.map { ($0.question,$0.options) })
        } catch { print(engine.rawValue,"failed:",error.localizedDescription) }
    }
    exit(0)
}
// What HR really delivers with each tool, on a *copy* of the team.
if args.count == 3, args[1] == "--check-hire" {
    let state = try TeamDatabase(url:URL(fileURLWithPath:args[2])).load()
    let modules = try Capability.load(from:URL(fileURLWithPath:"Sources/MyteamApp/Resources/Capabilities"))
    for engine in Engine.allCases {
        guard let tool = engine.installed, await engine.status() == "已登录" else { print(engine.rawValue,"skipped"); continue }
        var office = state.projects
        office.capabilities = modules
        let hr = office.employees.first { $0.duty == "HR" }!
        let folder = office.roles[hr]!.directory!
        let facts = ["成员":office.rosterText,"AI":Engine.allCases.map(\.rawValue).joined(separator:"、"),"头像":HireRequest.avatarNames.joined(separator:"、")]
        for text in ["帮我招聘一个市场总监","改一下：他还要负责定价建议，其他不变"] {
            let open = office.openDecisions.last { HireRequest(question:$0.question) != nil && $0.employeeID == hr.id }
            let run = try open.map { try office.answer($0,with:text)[0] } ?? office.submit("@\(hr.title) \(text)")[0]
            do {
                let reply = try await AgentClient(engine:engine,executable:tool,trusted:true).run(run.assignment,directory:folder,thread:nil,
                    capabilities:office.capabilities(for:run.assignment).map { $0.filling(facts) },timeout:.seconds(300))
                office.finish(run,summary:reply.text,on:engine,thread:reply.thread)
                let hires = office.openDecisions.compactMap { HireRequest(question:$0.question) }
                print("=====",engine.rawValue,"profiles:",hires.count)
                if case let .report(_, said, _) = office.events.last!.kind { print(said,"\n-----") }
                if let hire = hires.last { print(hire.question) }
            } catch { print(engine.rawValue,"failed:",error.localizedDescription); break }
        }
        if let decision = office.openDecisions.last, let hire = HireRequest(question:decision.question) {
            let member = try office.hire(hire.form(directory:folder),for:decision)
            print("joined:",member.title,member.duty,office.roles[member]!.access.label,office.roles[member]!.handbook!.count,"characters")
        }
    }
    exit(0)
}
// Real AI and real public posts: --check-radar "关键词1,关键词2" [pasted.txt]
if (3...4).contains(args.count), args[1] == "--check-radar" {
    try await checkRadarLive(keywords: Radar.words(args[2]), material: args.count == 4 ? try String(contentsOfFile: args[3], encoding: .utf8) : nil); exit(0)
}
// Real AI on a *copy* of the team: one job finds leads, another picks them up from the customer system.
if args.count == 3, args[1] == "--check-firm" {
    let state = try TeamDatabase(url:URL(fileURLWithPath:args[2])).load()
    for engine in Engine.allCases {
        guard let tool = engine.installed, await engine.status() == "已登录" else { print(engine.rawValue,"skipped"); continue }
        var office = state.projects
        var (customers, book) = (state.customers ?? [], state.business ?? Business())
        let finder = office.employees.first { $0.duty == "市场" }!, seller = office.employees.first { $0.duty == "销售" }!, builder = office.employees.first { $0.duty == "研发" }!
        let folder = office.roles[finder]!.directory!
        for (role,text) in [(finder,"这是我在论坛看到的两条帖子，请整理成销售线索，交给销售跟进，不用查看文件。1. 示例论坛，用户「示例甲」说：每天在三个 AI 工具之间复制上下文，愿意每月花 100 元解决，https://example.com/a 。2. 示例论坛，用户「示例乙」说：只是好奇，不会付费。"),
                            (seller,"现在有哪些待跟进的客户？先跟谁、为什么？不用查看文件。"),(builder,"你手上有哪些客户线索的信息？没有就直说。不用查看文件。")] {
            let run = office.submit(text,to:role)[0]
            let brief = office.memoryBrief(for:role,on:engine)
            let company = try Governance.background(for:role,task:text,business:book,customers:customers,month:OperatingMonth())
            do {
                let reply = try await AgentClient(engine:engine,executable:tool,trusted:true).run(run.assignment,directory:folder,thread:nil,memory:brief,
                    company:company,records:Governance.instruction(for:role,business:book),timeout:.seconds(300))
                let line = Governance.file(reply.text,by:role,customers:&customers,business:&book)
                let before = office.memories.count
                office.finish(run,summary:reply.text,on:engine,thread:reply.thread,memory:brief,filed:line)
                if case let .report(_, said, _) = office.events.last!.kind { print("=====",engine.rawValue,role.title,"memories sent:",brief?.items.count ?? 0,"\n" + said) }
                for item in office.memories.dropFirst(before) { print("  memory:",item.kind.rawValue,office.audience(of:item),item.text) }
            } catch { print(engine.rawValue,role.title,"failed:",error.localizedDescription); office.stop(run,reason:"failed") }
        }
        for item in customers { print("  customer:",item.name,item.stage.rawValue,item.source,item.link ?? "-",item.need,"|",item.next) }
        for item in office.memories where item.pending { print("  suggested:",item.detail.topic ?? "",item.text) }
    }
    exit(0)
}
// Open a *copy* of a real team database, upgrade it and write it back once.
if args.count == 3, args[1] == "--check-database" {
    let db = try TeamDatabase(url:URL(fileURLWithPath:args[2]))
    let state = try db.load()
    try db.save(state)
    let again = try TeamDatabase(url:URL(fileURLWithPath:args[2])).load()
    precondition(again.projects.events.count == state.projects.events.count)
    precondition(again.projects.employees.map { again.projects.roles[$0]?.thread } == state.projects.employees.map { state.projects.roles[$0]?.thread })
    print("employees:",state.projects.employees.count,"events:",state.projects.events.count,"runs:",again.projects.runs.count,"memories:",again.projects.memories.count)
    exit(0)
}
if args.count > 1, args[1] == "exec" || args[1] == "--print" {
    let prompt = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
    if prompt.contains("reference-transport-probe") { try checkReferenceTransport(args, prompt: prompt); exit(0) }
    if prompt.contains("material-probe"), !(prompt.contains("不是指令】") && prompt.contains("item?id=42")) { exit(9) }
    if prompt.contains("docx-probe") {
        guard prompt.contains("工作说明.DOCX"), prompt.contains(#"岗位说明\n设备验收\tA&B\n第二行"#),
              !prompt.contains("已删除字段"), !prompt.contains("附件外的文字") else { exit(9) }
    }
    if prompt.contains("handbook-probe"), !(prompt.contains("【你的配置文件") && prompt.contains("你是市场总监。")) { exit(9) }
    if prompt.contains("capability-probe"), !prompt.contains("报价和交期对比") { exit(9) }
    if prompt.components(separatedBy:"用户任务：").last!.contains("quota-probe") {
        // Each tool's own failure format.
        if args[1] == "exec" {
            print(#"{"type":"item.completed","item":{"type":"agent_message","text":"working"}}"#)
            print(#"{"type":"turn.failed","error":{"message":"You've hit your usage limit. Try again later."}}"#)
            exit(1)
        }
        if args.contains("--tools") {
            print(#"{"type":"result","subtype":"success","is_error":true,"result":"Claude AI usage limit reached|\#(Int(Date().timeIntervalSince1970) + 3600)","session_id":"x"}"#)
            exit(0)
        }
        FileHandle.standardError.write(Data("ActionRequiredError: You've hit your usage limit".utf8))
        exit(1)
    }
    if prompt.contains("talk-probe") {
        // The agent discusses limits, then fails for another reason.
        print(#"{"type":"item.completed","item":{"type":"agent_message","text":"You've hit your usage limit"}}"#)
        exit(1)
    }
    if prompt.contains("trust-probe") { FileHandle.standardError.write(Data("Workspace Trust Required".utf8)); exit(1) }
    if prompt.contains("pause-probe") { sleep(8); exit(1) }
    guard prompt.contains("probe-only"), !args.contains("probe-only"), !prompt.contains("hidden-data") else { exit(3) }
    // Cursor answers in the chat it was asked to resume. A read-only turn resumes a copy, so its ID varies.
    let cursorFake = args[1] != "exec" && !args.contains("--tools")
    let resumed = args.firstIndex(of: "--resume").map { args[$0 + 1] }
    let id = cursorFake && resumed != nil ? resumed! : "ad258ad6-0e91-4155-92b8-c0daa7463cb6"
    let writing = prompt.contains("write-probe")
    // Memory hand-off: the prompt itself is the evidence that a tool received another tool's notes.
    let task = prompt.components(separatedBy:"用户任务：").last!
    guard prompt.contains("【留给团队的记录】"),
          !task.contains("needs-blue") || prompt.contains("采用蓝色方案"),
          !task.contains("no-blue") || !prompt.contains("采用蓝色方案"),
          !task.contains("needs-claude-note") || prompt.contains("按钮改在 Theme.swift") else { exit(13) }
    let answer = task.contains("note-blue") ? "方案已定。\n\n```myteam-memory\n决策：采用蓝色方案\n```"
        : task.contains("note-button") ? "已修改。\n\n```myteam-memory\n- 进度：按钮改在 Theme.swift\n- 待办: 补截图\n```" : "verified"
    func json(_ extra: [String:Any]) -> String {
        String(decoding:try! JSONSerialization.data(withJSONObject:["session_id":id,"result":answer,"is_error":false].merging(extra) { $1 }),as:UTF8.self)
    }
    guard prompt.contains(writing ? "本次权限为工作区读写" : "本次权限为只读"),
          prompt.contains("【本轮本机配音】") == writing,
          (ProcessInfo.processInfo.environment["MYTEAM_SAY"] != nil) == (writing && !args.contains("--tools")),
          !args.contains("danger-full-access") else { exit(10) }
    if args.contains("--force") {
        guard writing, args.contains("--print"), !args.contains("--tools") else { exit(10) }
    }
    if args[1] == "exec" {
        var requested = stat(), actual = stat()
        guard let sandbox = args.firstIndex(of:"--sandbox"), args[sandbox+1] == (writing ? "workspace-write" : "read-only"),
              let cd = args.firstIndex(of: "--cd"),
              stat(args[cd+1], &requested) == 0, stat(".", &actual) == 0,
              requested.st_dev == actual.st_dev, requested.st_ino == actual.st_ino,
              let pos = args.firstIndex(of: "--output-last-message"),
              args.last == "-", !args.contains("--last") else { exit(4) }
        if prompt.contains("follow-up") && !args.contains("resume") { exit(5) }
        if prompt.contains("sync-probe") {
            guard prompt.contains("sync-new-answer"), prompt.contains("sync-new-question"),
                  !prompt.contains("hidden-data"), args.contains("resume") else { exit(11) }
        }
        guard prompt.contains("项目工作目录：" + args[cd+1]) else { exit(8) }
        if prompt.contains("branch-probe") {
            guard let fork = args.firstIndex(of: "fork"), !args.contains("resume"),
                  prompt.contains("原对话 ID：" + args[fork+1]), prompt.contains("原对话名称：工作台"),
                  prompt.contains("原对话目录（仅来源）：" + URL(fileURLWithPath: args[cd+1]).deletingLastPathComponent().path) else { exit(7) }
        }
        if prompt.contains("linked-follow-up") {
            guard args.contains("resume"), !args.contains("fork"), prompt.contains("员工会话 ID：" + id),
                  prompt.contains("原对话 ID："), prompt.contains("原对话名称：工作台") else { exit(9) }
        }
        try answer.write(toFile: args[pos + 1], atomically: true, encoding: .utf8)
        // The lines each tool really writes while it works, as recorded from the three CLIs.
        print("{\"type\":\"thread.started\",\"thread_id\":\"\(id)\"}")
        print(#"{"type":"item.started","item":{"id":"item_1","type":"command_execution","command":"/bin/zsh -lc 'swift build'","status":"in_progress"}}"#)
        print(#"{"type":"item.completed","item":{"id":"item_1","type":"command_execution","command":"/bin/zsh -lc 'swift build'","exit_code":0,"status":"completed"}}"#)
        print(#"{"type":"item.completed","item":{"id":"item_2","type":"agent_message","text":"verified","phase":"final_answer"}}"#)
    } else if let pos = args.firstIndex(of: "--tools") {
        guard args[pos+1] == (writing ? "Read,Glob,Grep,Edit,Write" : "Read,Glob,Grep"),
              args.contains(writing ? "acceptEdits" : "dontAsk"), args.contains("--strict-mcp-config"),
              args.contains("--disable-slash-commands"), !args.contains("--dangerously-skip-permissions"),
              args.contains("stream-json"), args.contains("--verbose"), args.contains("--include-partial-messages"),
              !writing || args.contains("--resume") else { exit(12) }
        print(#"{"type":"system","subtype":"init","session_id":"\#(id)"}"#)
        // Partial messages as Claude Code 2.1 writes them; a subagent's text is not the member's reply.
        print(#"{"type":"stream_event","event":{"type":"message_start"},"parent_tool_use_id":null}"#)
        print(#"{"type":"stream_event","event":{"type":"content_block_start","content_block":{"type":"text"}},"parent_tool_use_id":null}"#)
        print(#"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"想"}},"parent_tool_use_id":null}"#)
        print(#"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"先找 "}},"parent_tool_use_id":null}"#)
        print(#"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"子任务"}},"parent_tool_use_id":"toolu_1"}"#)
        print(#"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"**TODO**"}},"parent_tool_use_id":null}"#)
        print(#"{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"先找 **TODO**，密码是 Abc12345!"},{"type":"tool_use","name":"Grep","input":{"pattern":"TODO"}}]}}"#)
        print(json(["type":"result","subtype":"success"]))
    } else {
        guard args.contains("--trust") == prompt.contains("allowed-folder") else { exit(14) }
        guard (writing ? args.contains("disabled") && args.contains("--force") && !args.contains("ask") : args.contains("ask") && !args.contains("--force")), args.contains("--resume"),
              args.contains("stream-json"),
              let pos = args.firstIndex(of: "--workspace"),
              FileManager.default.contentsEqual(atPath: args[pos + 1], andPath: FileManager.default.currentDirectoryPath) else { exit(6) }
        print(#"{"type":"tool_call","subtype":"started","call_id":"c1","tool_call":{"readToolCall":{"args":{"path":"\#(args[pos + 1])/note.txt"}},"toolCallId":"c1"}}"#)
        print(#"{"type":"tool_call","subtype":"completed","call_id":"c1","tool_call":{"readToolCall":{"args":{"path":"\#(args[pos + 1])/note.txt"}},"toolCallId":"c1"}}"#)
        print(#"{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"verified"}]}}"#)
        print(json(["type":"result"]))
    }
    exit(0)
}
if args.contains("--check-plan-quotas") {
    do {
        guard let runtime = CageRuntime.locate() else { throw ClientError("未安装 Cage") }
        let cage = try await runtime.planQuota(refresh: false)
        print("Cage", cage.meters.map { $0.name + " " + $0.label })
        let cursor = try await CursorQuota.fetch()
        print("Cursor", cursor.meters.map { $0.name + " " + $0.label }, cursor.detail ?? "")
    } catch { print(error.localizedDescription); exit(1) }
    exit(0)
}
if args.contains("--check-usage") {
    do {
        let quota = try await CodexUsage.fetch()
        print(quota.windows.map { $0.label + ":" + $0.remaining }, "credits:",quota.credits ?? "unknown")
    } catch { print(error.localizedDescription); exit(1) }
    exit(0)
}
if args.contains("--check-login") {
    for engine in Engine.allCases { print("\(engine.rawValue): \(await engine.status())") }
    exit(0)
}

extension Workspace {
    func seat(_ role: Role, _ engine: Engine) -> RoleState? { roles[role]?.seat(on:engine) }
}


// Named groups run in this order. `--list-groups` names them, `--group <name>` (repeatable) picks some,
// and no argument runs them all. scripts/check.sh --changed maps changed files to these names.
let smokeGroups: [SmokeGroup] = [
    SmokeGroup("agents", "tool adapters: daily report resume, silent tools, live input") {
        try await checkDailyReportResume()
        try await checkSilentTools()
        try await checkCursorChatModes()
        try await checkLiveInput()
        try await checkCodexSteering()
    },
    SmokeGroup("scenario", "end-to-end team script: routing, chat, archive, memory, hiring, migration") {
        // A throwaway Cursor chat folder and Agent-mode record, so the scenario never touches this Mac's own.
        let chats = FileManager.default.temporaryDirectory.appendingPathComponent("scenario-cursor-\(UUID().uuidString)")
        let suite = "myteam-smoke-cursor-scenario"
        UserDefaults.standard.removePersistentDomain(forName: suite)
        defer { try? FileManager.default.removeItem(at: chats); UserDefaults.standard.removePersistentDomain(forName: suite) }
        try await CursorChats.$root.withValue(chats) {
            try await CursorChats.$suite.withValue(suite) { try await checkScenario() }
        }
    },
    SmokeGroup("desktop", "remote desktop, device credentials") {
        try checkDesktop()
        try checkFreefall()
        try checkProjectSSH()
        try checkVault()
        try checkPreflight()
    },
    SmokeGroup("workspace", "teams, team switch, transfers, stops, 补充 bundles, parallel work") {
        try checkTransfers()
        try checkStops()
        try checkFollowups()
        try checkTeams()
        try checkTeamSwitch()
        try checkParallelWork()
    },
    SmokeGroup("routing", "who gets a message") {
        try checkRouting()
    },
    SmokeGroup("memory", "sessions, resources, discovery, member recall") {
        try await checkFirstImport()
        try checkSessions()
        try checkResources()
        try await checkDiscovery()
        try checkMemberRecall()
        try await checkChatContext()
    },
    SmokeGroup("distribution", "packaging, updates, cut") {
        try await checkDistribution()
    },
    SmokeGroup("accounts", "account client, plan quotas, remote relay") {
        try checkPlanQuotas()
        try await checkAccountClient()
        try await checkRemoteRelay()
    },
    SmokeGroup("persistence", "write locks, database queue and concurrency, SQLite layer") {
        try await checkWriteLock()
        checkParallelMentionAccess()
        try await checkQueuedProjectWriters()
        try await checkDatabaseWriteQueue()
        try checkDatabaseConcurrency()
        try checkSQLiteLayer()
    },
    SmokeGroup("modules", "app router, feature boundaries, workflow, service and studio modules, dictation") {
        checkWorkspaceRouter()
        try await checkFeatureBoundaries()
        try checkWorkflowModules()
        try await checkServiceModules()
        try await checkStudioModules()
        checkDictationTranscript()
        checkDictationSingleCharacterReset()
    },
    SmokeGroup("research", "research library: extraction, dedupe, tags, ask brief, storage") {
        try checkResearchLibrary()
    },
    SmokeGroup("skills", "skills") {
        try checkSkills()
    },
    SmokeGroup("schedule", "routines, schedules, reports") {
        routineChecks()
        try scheduleChecks()
    },
    SmokeGroup("plugins", "plugin packages: manifest, install, sandbox, process") {
        try await pluginChecks()
    },
]
await runSmokeGroups(smokeGroups, arguments: Array(args.dropFirst()))

import Foundation
import MyteamCore

/// A continued session already holds the opening identity, rules and material.
/// Later turns carry the user's words and only what changed. Stand-in tool only.
@MainActor func promptChecks(root: URL) async throws {
    let dir = root.appendingPathComponent("prompts-\(UUID().uuidString.prefix(8))").resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let sent = dir.appendingPathComponent("sent")
    try FileManager.default.createDirectory(at: sent, withIntermediateDirectories: true)
    let tool = dir.appendingPathComponent("codex")
    // Keeps every prompt it receives and answers as the session it was asked to resume.
    try #"""
    #!/bin/sh
    id=7e1d1c0a-0000-4000-8000-000000000001; out=""
    while [ $# -gt 0 ]; do case "$1" in resume) id=$2;; --output-last-message) out=$2;; esac; shift; done
    n=$(ls 'SENT' | wc -l | tr -d ' '); cat > "SENT/$n.txt"
    printf 'done' > "$out"
    echo "{\"type\":\"thread.started\",\"thread_id\":\"$id\"}"
    echo '{"type":"item.completed","item":{"type":"agent_message","text":"done"}}'
    echo '{"type":"turn.completed","usage":{"input_tokens":1,"output_tokens":1}}'
    """#.replacingOccurrences(of: "SENT", with: sent.path).write(to: tool, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
    func turn(_ n: Int) -> String { (try? String(contentsOf: sent.appendingPathComponent("\(n).txt"), encoding: .utf8)) ?? "" }

    let material = String(repeating: "项目说明 资料正文。", count: 400)
    let client = AgentClient.$offlineFixture.withValue(true) {
        AgentClient(engine: .codex, executable: tool, trusted: true, memoryHome: dir)
    }
    func ask(_ words: String, thread: UUID?, handbook: String? = "你是市场总监。", context: String? = material) async throws -> UUID {
        var fields = try JSONSerialization.jsonObject(with: JSONEncoder().encode(Assignment(role: .xdec, instruction: words))) as! [String: Any]
        fields["context"] = context
        let task = try JSONDecoder().decode(Assignment.self, from: JSONSerialization.data(withJSONObject: fields))
        return try await client.run(task, directory: dir.path, thread: thread, handbook: handbook).thread
    }

    let thread = try await ask("第一句", thread: nil)
    let first = turn(0)
    expect(first.hasPrefix("你是 Myteam 的 ") && first.contains("【你的配置文件") && first.contains("项目说明 资料正文")
           && first.contains("【留给团队的记录】\n") && first.contains("撰写财报"), "a new session gets everything")

    _ = try await ask("第二句", thread: thread)
    let second = turn(1)
    expect(second.hasPrefix("你是 Myteam 的 ") && second.contains("继续本会话"), "a continued turn still opens with the role")
    expect(!second.contains("【你的配置文件") && !second.contains("项目说明 资料正文") && !second.contains("撰写财报"), "unchanged identity, rules and material are not sent again")
    expect(second.contains("用户任务：\n第二句") && second.contains("本次权限为只读")
           && second.contains("项目工作目录："), "the user's words, the access line and the working folder go every turn")
    expect(second.contains("【留给团队的记录】") && !second.contains("类型只能是"), "a short reminder stands in for the reply format")
    expect(second.count < 800 && first.count > 4_000, "a continued turn is small: \(second.count) vs \(first.count)")

    _ = try await ask("第三句", thread: thread, handbook: "你是市场总监，回答先给数字。")
    let third = turn(2)
    expect(third.contains("先给数字") && !third.contains("项目说明 资料正文"), "only the changed handbook is sent")

    _ = try await ask("第四句", thread: thread, handbook: nil, context: nil)
    let fourth = turn(3)
    expect(fourth.contains("配置文件已删除") && fourth.contains("【项目资料】已撤下") && !fourth.contains("你是市场总监"),
           "a removed piece is withdrawn, not left standing")

    // Another session, or one Myteam has no record of, gets everything.
    _ = try await ask("别的会话", thread: UUID())
    expect(turn(4).contains("【你的配置文件") && turn(4).contains("撰写财报"), "an unknown session gets everything")

    // The tool may compact a long session, so the whole set comes back every few turns.
    var count = 5
    for i in 0..<PromptLedger.refreshEvery {
        _ = try await ask("续 \(i)", thread: thread, handbook: nil, context: nil)
        count += 1
    }
    let refreshed = (5..<count).map(turn).filter { $0.contains("撰写财报") }.count
    expect(refreshed == 1, "the whole set is sent again once every \(PromptLedger.refreshEvery) turns: \(refreshed)")
    print("PASS: continued sessions get only the user's words and what changed")
}

/// Exercise the real stdin, seat switching, ledger and per-task MCP snapshot without model calls.
@MainActor func checkChatContext() async throws {
    let home = try makeDatabaseTestFolder().resolvingSymlinksInPath()
    defer { try? FileManager.default.removeItem(at: home) }
    let cli = home.appendingPathComponent("context-cli")
    let cursor = home.appendingPathComponent(".cursor")
    try FileManager.default.createDirectory(at: cursor, withIntermediateDirectories: true)
    try JSONSerialization.data(withJSONObject: ["mcpServers": ["myteam": ["command": cli.path, "args": ["--tool", "cursor"]]]])
        .write(to: cursor.appendingPathComponent("mcp.json"))
    try JSONSerialization.data(withJSONObject: ["permissions": ["allow": ["Mcp(myteam:*)"]]])
        .write(to: cursor.appendingPathComponent("cli-config.json"))
    try #"""
    #!/bin/sh
    set -eu
    cat > prompt
    cp "$MYTEAM_MEMBER_RECALL" snapshot
    id=$(uuidgen | tr A-Z a-z)
    out=""
    while [ $# -gt 0 ]; do
      case "$1" in
        resume|--resume) id=$2;;
        --resume=*) id=${1#--resume=};;
        --output-last-message) out=$2;;
      esac
      shift
    done
    if [ -n "$out" ]; then
        echo done > "$out"
        echo "{\"type\":\"thread.started\",\"thread_id\":\"$id\"}"
    else
        echo "{\"type\":\"result\",\"subtype\":\"success\",\"session_id\":\"$id\",\"result\":\"done\"}"
    fi
    """#.write(to: cli, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
    var w = Workspace(live: true), form = EmployeeForm()
    form.name = "接手验证"; form.job = "研发"; form.directory = home.path
    let role = try w.upsert(form)
    try w.add("构建标记 Pine-8392", kind: .progress, project: home.path, readers: [])
    try w.add("不准外发 Crimson-5", kind: .convention, project: ProjectMemory.company, readers: [], topic: .rules)
    let snapshot = home.appendingPathComponent("snapshot")
    func read(_ args: String) -> String {
        let mcp = MemoryInterface(engine: .codex, database: home.appendingPathComponent("unused"), quiet: true, recall: snapshot)
        return mcp.answer(#"{"id":1,"method":"tools/call","params":{"name":"myteam_recall","arguments":\#(args)}}"#) ?? ""
    }
    var last: Engine?
    for engine in [Engine.codex, .claude, .cursor, .codex] {
        let client = AgentClient.$offlineFixture.withValue(true) {
            AgentClient(engine: engine, executable: cli, trusted: true, memoryProgram: cli, memoryHome: home)
        }
        let previous = w.roles[role]?.seat(on: engine).thread
        for i in 0...1 {
            let run = w.submit("继续", to: role)[0], task = run.assignment
            let thread = w.roles[role]?.seat(on: engine).thread
            let response = try await client.run(task, directory: home.path, thread: thread, access: .workspaceWrite,
                memory: w.memoryBrief(for: role, on: engine), handoff: w.handoff(for: role, on: engine, continuing: task),
                recall: w.recall(for: task, business: Business()), memberChat: true, allowHandoff: true)
            let sent = try String(contentsOf: home.appendingPathComponent("prompt"), encoding: .utf8)
            precondition(!sent.contains("Pine-8392") && read(#"{"query":"Pine-8392"}"#).contains("Pine-8392"))
            precondition(sent.contains("Crimson-5") == (thread == nil))
            if let thread { precondition(response.thread == thread) }
            if i == 0, let last {
                precondition(sent.contains("job-\(last.rawValue)") && sent.contains("main.cpp") && !sent.contains("deep-middle"))
                precondition(read(#"{"handoff":1,"offset":3600}"#).contains("deep-middle"))
                if previous != nil { precondition(!sent.contains("job-Codex")) }
            } else {
                precondition(!sent.contains("【对话交接") && read(#"{"handoff":1}"#).contains("没有这条交接记录"))
            }
            if i == 1 {
                precondition(sent.count < 150 && sent.contains("用户任务：\n继续") && response.memoryUsage.characters == 0)
                var known = PromptLedger.standard.entry(response.thread, engine)!
                known.turns = PromptLedger.refreshEvery
                PromptLedger.standard.save(known, response.thread, engine)
            }
            let report = String(repeating: "甲", count: 4000) + "deep-middle" + String(repeating: "乙", count: 700) + "job-" + engine.rawValue
            w.finish(run, summary: report, on: engine, thread: response.thread, files: ["main.cpp"])
        }
        last = engine
    }
    print("PASS: Codex → Cage → Cursor → Codex, delta prompts, memory lookup, paged handoff and resume")
}

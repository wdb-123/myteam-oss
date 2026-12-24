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
    let client = AgentClient(engine: .codex, executable: tool, trusted: true)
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

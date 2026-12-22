import Foundation
import MyteamCore

/// The conversations on this Mac with the team of a copied database. Prints counts and places, no text.
@MainActor func listSessions(_ file: String) throws {
    let url = URL(fileURLWithPath: file), db = try TeamDatabase(url: url), team = try db.load().projects
    var start = Date(), slowest = 0.0, size = 0
    func ms() -> Int { defer { start = Date() }; return Int(Date().timeIntervalSince(start) * 1000) }
    var error: Error?
    func keep(_ session: ToolSession, _ turns: [SavedTurn]) {
        let begin = Date()
        size += turns.reduce(0) { $0 + $1.user.utf8.count + $1.reply.utf8.count }
        do { try db.keep(session, turns) } catch let problem { error = problem }
        slowest = max(slowest, Date().timeIntervalSince(begin))
    }
    let old = try db.catalog().filter { !$0.session.upToDate }
    for entry in old { try db.tidy(entry.id) }
    print("\(old.count) kept earlier, cleaned in \(ms()) ms")
    let first = SessionCatalog().scan(keep: keep)
    if let error { throw error }
    print("united \(try db.unite(first.parts)), missing \(first.missing)")
    print("\(first.sessions.count) conversations, \(size / 1024) KB in \(ms()) ms, slowest save \(Int(slowest * 1000)) ms, unread: \(first.unread)")
    try db.guess(SavedTalks(url).projects(first.sessions))
    print("projects \(ms()) ms")
    var changed = 0
    let again = SessionCatalog().scan(known: try db.catalog().map(\.session), keep: { _, _ in changed += 1 }, saved: SavedTalks(url).turns)
    print("again \(ms()) ms, changed \(changed), same count: \(again.sessions.count == first.sessions.count)")
    let hits = SavedTalks(url).search("服务器 显存")
    print("search \(ms()) ms, \(hits.count) conversations")
    let entries = try db.catalog()
    print("catalog \(ms()) ms, \(entries.map(\.kept).reduce(0, +)) exchanges kept")
    for (name, items) in Dictionary(grouping: entries, by: { $0.filed ?? "—" }).sorted(by: { $0.value.count > $1.value.count }) {
        print(items.count, name, "|", Dictionary(grouping: items, by: { ($0.session.remote ? "远程 " : "") + $0.session.place }).map { "\($0.key) \($0.value.count)" }.sorted().joined(separator: ", "))
    }
    print(Dictionary(grouping: entries, by: { $0.session.fields[0].rawValue }).mapValues(\.count))
    print(Dictionary(grouping: entries, by: { team.suggestedOwner(for: $0.session)?.title ?? "无" }).mapValues(\.count))
}

/// Made-up conversations of all three tools in a folder of their own.
@MainActor func checkSessions() throws {
    checkVisibleText()
    try checkGrowingTalk()
    let fm = FileManager.default, root = fm.temporaryDirectory.appendingPathComponent("myteam-sessions-\(UUID())"), home = root.appendingPathComponent("home")
    defer { try? fm.removeItem(at: root) }
    func line(_ value: [String: Any]) -> String { String(decoding: try! JSONSerialization.data(withJSONObject: value, options: .withoutEscapingSlashes), as: UTF8.self) }
    func put(_ path: String, _ rows: [[String: Any]]) throws {
        let file = home.appendingPathComponent(path)
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((rows.map(line).joined(separator: "\n") + "\n").utf8).write(to: file)
    }
    func codex(_ cwd: String, _ source: Any, _ talk: [(String, String, String?)]) -> [[String: Any]] {
        [["type": "session_meta", "payload": ["cwd": cwd, "source": source]]] + talk.enumerated().map { i, item in
            ["timestamp": "2026-12-01T10:00:\(String(format: "%02d", i)).000Z", "type": "response_item",
             "payload": ["type": "message", "role": item.0, "content": [["type": "text", "text": item.1]]].merging(item.2.map { ["phase": $0] } ?? [:]) { $1 }]
        }
    }
    let a = "11111111-1111-1111-1111-111111111111", talk: [(String, String, String?)] = [
        ("user", "在 alpha-bot 上继续微调模型，权重放哪", nil), ("assistant", "先看看", "commentary"), ("assistant", "放在训练机", "final_answer"),
        ("user", "服务器密码：hunter2secret 记一下\nroot@10.0.0.1 密码 hunter2x!\nvless://hunter2@host:443\npassword is hunter2-3\nPrivateKey = hunter2AAAA=\nssh tester@host.local\nhunter2test\n记一下", nil), ("assistant", "正在连", "commentary")]
    try put(".codex/sessions/2026/12/01/rollout-\(a).jsonl", codex("/work/me/alpha-bot", "vscode", talk))
    for (i, (cwd, source)) in [("/work/me/alpha-bot", "exec" as Any), ("/work/me/alpha-bot", ["subagent": "x"]), ("/private/tmp/try", "vscode"), ("/work/me/alpha-bot/.build/x", "vscode")].enumerated() {
        try put(".codex/sessions/2026/12/01/rollout-2222222\(i)-1111-1111-1111-111111111111.jsonl", codex(cwd, source, talk))
    }
    try put(".codex/archived_sessions/rollout-33333333-1111-1111-1111-111111111111.jsonl", codex("/work/me/alpha-bot", "vscode", talk))
    try put(".codex/sessions/2026/12/01/rollout-44444444-1111-1111-1111-111111111111.jsonl", codex("/work/me/alpha-bot", "vscode", [("user", "你是 Myteam 的 研发。整理", nil), ("assistant", "好", nil)]))
    try put(".claude/projects/-work-alpha-bot/55555555-1111-1111-1111-111111111111.jsonl", [
        ["type": "user", "cwd": "/work/me/Alpha-Bot-v1.2", "timestamp": "2026-12-02T10:00:00.000Z", "message": ["role": "user", "content": "改一下登录页面"]],
        ["type": "assistant", "cwd": "/work/me/Alpha-Bot-v1.2", "timestamp": "2026-12-02T10:00:05.000Z", "message": ["role": "assistant", "content": [["type": "text", "text": "第一段"]]]],
        ["type": "assistant", "cwd": "/work/me/Alpha-Bot-v1.2", "timestamp": "2026-12-02T10:00:06.000Z", "message": ["role": "assistant", "content": [["type": "text", "text": "第二段"]]]]])

    // Cursor keeps its conversations in a database, also those on servers.
    let store = home.appendingPathComponent("Library/Application Support/Cursor/User/globalStorage/state.vscdb")
    try fm.createDirectory(at: store.deletingLastPathComponent(), withIntermediateDirectories: true)
    var rows: [(String, [String: Any])] = []
    func cursor(_ id: String, _ path: String, _ extra: [String: Any] = [:]) {
        rows.append(("composerData:" + id, ["createdAt": 1_764_600_000_000, "lastUpdatedAt": 1_764_700_000_000, "fullConversationHeadersOnly": [["bubbleId": "b1"], ["bubbleId": "b2"], ["bubbleId": "b3"]],
                     "workspaceIdentifier": ["uri": ["scheme": "vscode-remote", "path": path]]].merging(extra) { $1 }))
        rows.append(("bubbleId:\(id):b2", ["type": 2, "text": "已清洗"]))
        rows.append(("bubbleId:\(id):b1", ["type": 1, "text": "把 alpha-bot 的数据集清洗一下"]))
        rows.append(("bubbleId:\(id):b3", ["type": 1, "text": "alpha-bot 的标注也检查"]))
    }
    cursor("c1", "/data/people")
    cursor("c2", "/data/people/alpha-bot", ["subagentInfo": ["x": 1]])
    cursor("c3", "/data/people/alpha-bot")
    cursor("c4", "/data/people/alpha-bot")
    let sql = "CREATE TABLE cursorDiskKV(key TEXT PRIMARY KEY,value TEXT);CREATE TABLE composerHeaders(composerId TEXT,isSubagent INT,isArchived INT,value TEXT);INSERT INTO composerHeaders VALUES('c3',0,1,'{}');"
        + rows.map { "INSERT INTO cursorDiskKV VALUES('\($0.0)','\(line($0.1))');" }.joined()
    let tool = Process(), input = Pipe()
    tool.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
    (tool.arguments, tool.standardInput) = ([store.path], input)
    try tool.run()
    input.fileHandleForWriting.write(Data(sql.utf8))
    try input.fileHandleForWriting.close()
    tool.waitUntilExit()
    // Resolve file-only transcripts from metadata, even when the folder
    // isn't mounted. Ambiguous or remote slugs cannot grant project access.
    let workspace = "Library/Application Support/Cursor/User/workspaceStorage"
    for (key, uri) in [("a","file:///work/Example%20App"), ("b","file:///work/a-b"),
                       ("c","file:///work/a/b"), ("d","vscode-remote://host/work/remote")] {
        try put("\(workspace)/\(key)/workspace.json", [["folder": uri]])
    }
    precondition(SessionCatalog.cursorFolders(in: home) == ["work-Example-App":"/work/Example App"])
    // The archived conversation must not come in through the other place either.
    for id in ["c3", "c9"] {
        try put(".cursor/projects/work-alpha-bot/agent-transcripts/\(id)/\(id).jsonl", [["role": "user", "message": ["content": [["type": "text", "text": "只问一句"]]]], ["role": "assistant", "message": ["content": [["type": "text", "text": "好"]]]]])
    }

    try put(".cursor/projects/tmp-myteam-agenda-\(UUID())/agent-transcripts/private/private.jsonl", [
        ["role": "user", "message": ["content": [["type": "text", "text": "个人安排"]]]],
        ["role": "assistant", "message": ["content": [["type": "text", "text": "会前材料"]]]]
    ])

    // Codex packs older files and continues a conversation in a new one. Its own list has the names.
    let long = "66666666-1111-1111-1111-111111111111", later = "77777777-1111-1111-1111-111111111111", gone = "88888888-1111-1111-1111-111111111111"
    let folder = ".codex/sessions/2026/12/02/"
    try put(folder + "rollout-2026-12-02T10-00-00-\(long)_\(later).jsonl", [["type": "session_meta", "payload": ["cwd": "/work/me/alpha-bot", "source": "vscode"]]] + [
        ["timestamp": "2026-12-02T12:00:00.000Z", "type": "response_item", "payload": ["type": "message", "role": "user", "content": [["type": "text", "text": "同一时刻的另一条"]]]],
        ["timestamp": "2026-12-02T12:00:00.000Z", "type": "response_item", "payload": ["type": "message", "role": "user", "content": [["type": "text", "text": "<in-app-browser-context source=\"ambient-ui-state\">\n# In app browser:\n- one tab\n</in-app-browser-context>\n\n## My request for Codex:\n继续昨天的"]]]],
        ["timestamp": "2026-12-02T12:00:09.000Z", "type": "response_item", "payload": ["type": "message", "role": "assistant", "content": [["type": "text", "text": "接上了"]]]]])
    try packedTalk.write(to: home.appendingPathComponent(folder + "rollout-2026-12-02T09-00-00-\(long).jsonl.zst"))
    func codexList(_ sql: String) throws {
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        tool.arguments = [home.appendingPathComponent(".codex/state_5.sqlite").path, sql]
        try tool.run(); tool.waitUntilExit()
        precondition(tool.terminationStatus == 0)
    }
    try codexList("""
        PRAGMA journal_mode=WAL;
        CREATE TABLE threads(id TEXT,name TEXT,cwd TEXT,archived INT,recency_at INT,source TEXT,first_user_message TEXT);
        INSERT INTO threads VALUES('\(long)','夹爪标定','/work/me/alpha-bot',0,1796212000,'vscode','x'),('\(gone)','丢失的','/work/me/alpha-bot',0,1,'vscode','x'),('33333333-1111-1111-1111-111111111111','归档的','/work/me/alpha-bot',1,1,'vscode','x');
        """)

    let file = root.appendingPathComponent("team.sqlite3"), db = try TeamDatabase(url: file)
    @discardableResult func scan() throws -> Int {
        var saved = 0
        let found = SessionCatalog(home: home).scan(known: try db.catalog().map(\.session)) { saved += 1; try! db.keep($0, $1) }
        precondition(found.unread.isEmpty && found.missing == 1, "one on Codex's list has no file")
        precondition(found.parts == ["Codex:" + later: "Codex:" + long])
        try db.unite(found.parts)
        try db.guess(SavedTalks(file).projects(found.sessions))
        return saved
    }
    // An earlier version took the later file for a conversation of its own.
    let early1 = SavedTurn(key: "1796212800000", user: "同一时刻的另一条", reply: "接上了", date: Date(timeIntervalSince1970: 1_796_212_800)), early2 = SavedTurn(key: "1", user: "只有这里还有", reply: "好", date: Date(timeIntervalSince1970: 1_796_212_900))
    let wrong = try JSONDecoder().decode(ToolSession.self, from: Data(#"{"engine":"Codex","session":"\#(later)","title":"继续昨天的","folder":"/work/me/alpha-bot","remote":false,"changed":0,"exchanges":1,"topics":[],"secret":false,"glimpse":[],"stamp":"r2 1"}"#.utf8))
    try db.keep(wrong, [early1, early2])
    try db.choose([wrong.id], true)
    precondition((try! scan()) == 5 && (try! scan()) == 0, "only the user's own conversations, and only once")
    var list = try db.catalog()
    let joined = list.first { $0.id == "Codex:" + long }!, said = try db.savedTurns(of: joined.id)
    precondition(said.map(\.user) == ["夹爪怎么标定", "同一时刻的另一条", "继续昨天的", "只有这里还有"] && said[0].reply == "先回零再走三个点" && joined.chosen, "packed and later files are one conversation, and nothing kept before is lost")
    precondition(joined.session.title == "夹爪标定" && joined.session.changed == Date(timeIntervalSince1970: 1_796_212_000), "named and ordered as in Codex")
    precondition(ToolHistory(home: home).turns(in: "/work/me/alpha-bot").map(\.user).contains("夹爪怎么标定") && ToolHistory(home: home).turns(in: "/work/me/alpha-bot", saved: SavedTalks(file).turns).map(\.user).contains("只有这里还有"), "other tools find it too")
    try codexList("UPDATE threads SET name='夹爪标定 2',recency_at=1796999000 WHERE id='\(long)'")
    precondition((try! scan()) == 1 && (try! db.catalog())[0].session.title == "夹爪标定 2" && (try! db.savedTurns(of: joined.id)).count == 4, "a new name or new activity moves it to the top without reading it again")
    list.removeAll { $0.id == joined.id }
    precondition(Set(list.map(\.id)) == ["Codex:" + a, "Claude Code:55555555-1111-1111-1111-111111111111", "Cursor:c1", "Cursor:c4"])
    precondition(Set(list.map { $0.filed?.lowercased() }) == ["alpha-bot"], "one project across tools, versions, servers and by what was said")
    let first = list.first { $0.session.engine == .codex }!, turns = try db.savedTurns(of: first.id)
    precondition(first.session.fields.first == .model && first.session.secret && first.kept == 2)
    precondition(turns[0].reply == "放在训练机" && turns[1].reply == "正在连", "the final answer, or what there is")
    precondition(!turns[1].user.contains("hunter2") && turns[1].user.contains("记一下") && !first.session.glimpse.joined().contains("hunter2"))
    precondition(try! db.savedTurns(of: "Claude Code:55555555-1111-1111-1111-111111111111")[0].reply == "第一段\n\n第二段")
    precondition(list.first { $0.id == "Cursor:c1" }!.session.remote && list.first { $0.id == "Cursor:c1" }!.session.fields.first == .data)
    precondition(SavedTalks(file).search("ALPHA-bot 标注") == ["Cursor:c1": 1, "Cursor:c4": 1] && SavedTalks(file).search("hunter2").isEmpty)

    // The tool forgets the start of one conversation and all of the others. Nothing is lost here, and choices stay.
    try db.choose([first.id], true)
    try db.assign(first.id, project: "训练")
    try put(".codex/sessions/2026/12/01/rollout-\(a).jsonl", codex("/work/me/alpha-bot", "vscode", []) + [
        ["timestamp": "2026-12-03T10:00:00.000Z", "type": "response_item", "payload": ["type": "message", "role": "user", "content": [["type": "text", "text": "新的一问"]]]]])
    try fm.removeItem(at: home.appendingPathComponent(".claude"))
    try fm.removeItem(at: store)
    try scan()
    list = try db.catalog()
    let kept = list.first { $0.id == first.id }!
    precondition(list.count == 5 && kept.kept == 3 && kept.chosen && kept.filed == "训练")
    precondition(try! db.savedTurns(of: first.id).map(\.user).last == "新的一问")
    // Saving the team afterwards leaves the kept text alone.
    try db.save(try db.load())
    precondition(try! TeamDatabase(url: file).catalog() == list)
    // Text kept before a kind of password was recognised is cleaned afterwards, also when the tool no longer has it.
    let early = SavedTurn(key: "early", user: "密码 hunter2x!", reply: "好", date: nil)
    try db.keep(first.session, [early])
    precondition(SavedTalks(file).search("hunter2").count == 1)
    try db.tidy(first.id)
    let tidied = try db.savedTurns(of: first.id)
    precondition(SavedTalks(file).search("hunter2").isEmpty && tidied.count == 4 && tidied.last?.reply == "好")
    print("PASS: own conversations of three tools, archived ones left out, nothing lost, passwords hidden")
}
/// Made with the reference encoder: one question, sixty lines of tool output, one answer.
private let packedTalk = Data(base64Encoded: "KLUv/WA9Fe0VAIZndjWAOemIukzQWtoZbvbeIIIXi+I9hboayCcSEVtuanPJNrlkmRUes0G3lFKmlFKmf1HpQCaqA3IAbgBVAFF6j2xy4iAl8ibZpJt4IHQSiYtRhIPSm6CbNClAVQGoOqpO0wCsDrwOipXTyUnyROgkUUyLBoslHfQesEA66R4TyoPZZHwEHB7IFHkenOSBYvIqD+kkVHmkhZPQ8yIVz5RNPtFJIqQXQehgOummipgWAW11F9tdvKvxdyvW7f/L95erb99eLbXt61dzs2a/3LatzQkpgt7DQUykPEiMKgzkpimigEwTKVOkPIZxkMhIPEYZJ0WRdDJSXjbqpJRNRt6LEJZ8MOGyIELHxQaHgwMdGRcXNiRc0jHg4gAno+QCvpRzuztj2s1NtVu1WzN91mrX4nZuipt7Fbd6Pzfzd+5+1Zi51zLzsl7mxl6ZV1uNX7VxLzNe9rXcWKllVq6/68++y8p7V5fiXbbY7iqmu+uNdZf1Aw0WS05cBUpPROSRIgn4QKZsICy5geBChgYHAw0OChUwNFBwsYCRAQLG5SJBlJ4IIwifxryUv3Z7f9b7/srb/f2//Vkt9tfV1p+tXX/FWv2/lTHfVeZtebUvdtX+rb69nXn7vnp7e+4OgIqogWgBYXJUVKksa0AjCTIKpgMSwFAYBEEIRFRIOBEeEVaEEeIHmKkEUL3Ugg+rqFSZAGIgdAERubAITqAFR7iut+NU4D+6jktIhC4gIhcWwSGcVBUp8YgFoe/hdFxCInQBETnCHe3EEK9YiS6giHIPpw/WubYhbQEhV4OIa7VCbBRw0W8h3F7blmBLrj2htpqWAu3xbAmzZNkXZLtjIWqx7REWBvZDvhaTkG8dmAfIQBIQBsAMXgBpQBYyAIwNqUOV/moIm/qHzzZF/6oPaGIe7PhS8ACkE1lex2m+k3UV")!

/// A conversation that grows is read from its last question on, and completely again once the file was rewritten.
@MainActor func checkGrowingTalk() throws {
    let fm = FileManager.default, home = fm.temporaryDirectory.appendingPathComponent("myteam-grow-\(UUID())"), file = home.appendingPathComponent(".codex/sessions/rollout-x-99999999-1111-1111-1111-111111111111.jsonl")
    defer { try? fm.removeItem(at: home) }
    try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    func say(_ second: Int, _ role: String, _ text: String) -> String {
        #"{"timestamp":"2026-12-01T10:00:\#(String(format: "%02d", second)).000Z","type":"response_item","payload":{"type":"message","role":"\#(role)","content":[{"type":"text","text":"\#(text)"}]}}"# + "\n"
    }
    let head = #"{"type":"session_meta","payload":{"cwd":"/work/me/grow","source":"vscode"}}"# + "\n"
    let db = try TeamDatabase(url: home.appendingPathComponent("team.sqlite3")), talks = SavedTalks(home.appendingPathComponent("team.sqlite3"))
    /// The exchanges that were read, and everything that is kept.
    func scan() throws -> (read: [String], kept: [String]) {
        var read: [String] = []
        _ = SessionCatalog(home: home).scan(known: try db.catalog().map(\.session), keep: { read += $1.map(\.user); try! db.keep($0, $1) }, saved: talks.turns)
        return (read, talks.turns(of: "Codex:99999999-1111-1111-1111-111111111111").map { $0.user + ">" + $0.reply })
    }
    var text = head + say(1, "user", "一") + say(2, "assistant", "甲") + say(3, "user", "二") + say(3, "user", "三")
    func write() throws { try Data(text.utf8).write(to: file) }
    try write()
    var result = try scan()
    precondition(result.read == ["一", "二", "三"] && result.kept == ["一>甲", "二>", "三>"])
    // Half a line is there: Codex is still writing.
    text += say(4, "assistant", "丙") + String(say(5, "user", "四").prefix(60))
    try write()
    result = try scan()
    precondition(result.read == ["三"] && result.kept == ["一>甲", "二>", "三>丙"], "the open question only, under the key it had")
    text += String(say(5, "user", "四").dropFirst(60)) + say(6, "assistant", "丁")
    try write()
    result = try scan()
    precondition(result.read == ["三", "四"] && result.kept == ["一>甲", "二>", "三>丙", "四>丁"])
    let entry = try db.catalog()[0]
    precondition(entry.session.exchanges == 4 && entry.session.glimpse == ["一", "三", "四"], "described as a whole")
    text = text.replacingOccurrences(of: "\"一\"", with: "\"一，补充\"") + say(7, "user", "五")
    try write()
    result = try scan()
    precondition(result.read.count == 5 && result.kept.first == "一，补充>甲" && result.kept.count == 5, "rewritten: all of it again, nothing twice")
    func answer(_ phase: String, _ body: String) -> String {
        say(8, "assistant", body).replacingOccurrences(of: #""role":"assistant""#, with: #""role":"assistant","phase":"\#(phase)""#)
    }
    let progress = text + answer("commentary", String(repeating: "正在检查", count: 80))
    text = progress
    try write()
    let mid = try scan()
    precondition(mid.kept.last?.contains("正在检查") == true)
    text += answer("commentary", "已完成第二组验证")
    try write()
    let continued = try scan()
    precondition(continued.kept.last?.hasSuffix("已完成第二组验证") == true && continued.kept.count == 5)
    text += answer("final_answer", "交付 0.26.25")
    try write()
    let delivered = try scan()
    precondition(delivered.kept.last == "五>交付 0.26.25" && delivered.kept.count == 5)
    text = progress + answer("commentary", "重新打开旧的文件")
    try write()
    let retry = try scan()
    precondition(retry.kept == delivered.kept, "interim updates must never replace a final")
}

/// What the tools put around a message is not kept, what the user wrote is.
func checkVisibleText() {
    func same(_ text: String, _ want: String) { precondition(ToolHistory.said(text) == want, ToolHistory.said(text)) }
    let page = "<in-app-browser-context source=\"x\">\n# In app browser:\n- 1 tab\n</in-app-browser-context>\n"
    same(page + "\n## My request:\n看看这个页面", "看看这个页面")
    same(page, "")
    same("<environment_context>\n<cwd>/x</cwd>\n</environment_context>", "")
    same("# Files mentioned by the user:\n\n## a.pdf: /tmp/a.pdf\n\n# In app browser:\n- 1 tab\n\n## My request for Codex:\n翻译它", "翻译它\n\n# Files mentioned by the user:\n\n## a.pdf: /tmp/a.pdf")
    same("<send_user_message_question_reply>\n[{\"question\":\"用哪张卡？\",\"answer\":\"0 号\"}]\n</send_user_message_question_reply>", "用哪张卡？\n回答：0 号")
    same("<div class=\"a\">为什么不居中</div>", "<div class=\"a\">为什么不居中</div>")
    same("<heartbeat>\n<x>1</x>\n</heartbeat>", "")
    same("# 标题\n正文", "# 标题\n正文")
}

/// One round of updating a copied database from the conversations in another home folder. Prints counts only.
@MainActor func syncSessions(_ file: String, home: String) throws {
    let url = URL(fileURLWithPath: file), db = try TeamDatabase(url: url), start = Date()
    var sessions = 0, turns = 0, resumed = 0
    let known = try db.catalog().map(\.session)
    _ = SessionCatalog(home: URL(fileURLWithPath: home)).scan(known: known, keep: { sessions += 1; turns += $1.count; if $1.count < $0.exchanges { resumed += 1 }; try! db.keep($0, $1) },
                                                              saved: SavedTalks(url).turns)
    print("\(sessions) conversations with news, \(resumed) read from their mark, \(turns) exchanges read, \(Int(Date().timeIntervalSince(start) * 1000)) ms, \(try db.catalog().map(\.kept).reduce(0, +)) kept")
}

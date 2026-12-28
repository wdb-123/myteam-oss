import Foundation
import MyteamCore
import MyteamEmployees
import MyteamSettings

/// Use a disposable home under Caches: session discovery deliberately rejects /tmp.
@MainActor func checkFirstImport() async throws {
    let fm = FileManager.default
    let suite = "FirstImport-" + UUID().uuidString
    let home = URL.cachesDirectory.resolvingSymlinksInPath().appendingPathComponent(suite)
    let defaults = UserDefaults(suiteName: suite)!
    defer {
        defaults.removePersistentDomain(forName: suite)
        try? fm.removeItem(at: home)
    }
    let project = home.appendingPathComponent("Desktop/Alpha")
    let path = project.path
    let other = home.appendingPathComponent("Desktop/Other")
    for folder in [project,other] {
        try fm.createDirectory(at: folder.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try Data("print(1)".utf8).write(to: folder.appendingPathComponent("main.py"))
    }
    try Data("Project notes: OrchidNotes".utf8).write(to: project.appendingPathComponent("AGENTS.md"))
    try Data("password: hidden12345".utf8).write(to: project.appendingPathComponent("CLAUDE.md"))
    try Data("UnselectedText".utf8).write(to: other.appendingPathComponent("AGENTS.md"))
    let dbURL = home.appendingPathComponent("team.sqlite3")
    let db = try TeamDatabase(url: dbURL)
    var state = try db.load(starterTeam: true)
    precondition(state.projects.starterRoster && state.projects.memories.isEmpty)
    func put(_ relative: String, _ lines: [[String:Any]]) throws {
        let file = home.appendingPathComponent(relative)
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        var data = Data()
        for row in lines { data.append(try JSONSerialization.data(withJSONObject: row)); data.append(10) }
        try data.write(to: file)
    }
    let turns = [("user","检查工程进度"),("assistant","完成 OrchidCodex")]
    let codex = [["type":"session_meta","payload":["cwd":path,"source":"vscode"]] as [String:Any]] + turns.map { role,text in
        ["type":"response_item","payload":["type":"message","role":role,"content":[["type":"text","text":text]]]]
    }
    try put(".codex/sessions/2026/12/01/rollout-\(UUID().uuidString.lowercased()).jsonl",codex)
    let slug = String(path.unicodeScalars.map { $0.isASCII && CharacterSet.alphanumerics.contains($0) ? Character($0) : "-" })
    try put("Library/Application Support/Cursor/User/workspaceStorage/demo/workspace.json", [["folder":project.absoluteString]])
    let cursor = [("user","检查工程进度"),("assistant","完成 OrchidCursor"),("user","继续检查"),("assistant","继续 OrchidCursor")]
    try put(".cursor/projects/\(slug.dropFirst())/agent-transcripts/check/check.jsonl",cursor.map { role,text in
        ["role":role,"message":["content":[["type":"text","text":text]]]]
    })
    let vm = ".local/share/workbench/claude-accounts/demo/config/projects/\(slug)"
    try put("\(vm)/\(UUID()).jsonl", [
        ["cwd":path,"type":"user","message":["content":"检查工程进度"]],
        ["cwd":path,"type":"assistant","message":["content":[["type":"text","text":"完成 OrchidCage"]]]]])
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(fileURLWithPath:"/usr/bin/python3")
    process.arguments = ["-I","-c",CageHistory.reader,"demo",path]
    process.environment = ["HOME":home.path, "PATH":"/usr/bin:/bin"]
    process.standardOutput = pipe
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    precondition(process.terminationStatus == 0)
    var error: Error?
    let index = SessionCatalog(home: home).scan(keep: { item, turns in
        do { try db.keep(item,turns) } catch let failure { error = failure }
    })
    if let error { throw error }
    let roots = try MacProjectFiles.discovered(home: home)
    let review = FirstImport(roots: roots, sessions: try db.catalog(), excluded: [], guest:[path])
    precondition(roots.contains(path) && roots.contains(other.path), "scan: \(roots)")
    precondition(review.counts[path] == [.codex:1, .cursor:1], "scan: \(index.sessions.map { ($0.engine, $0.folder) })")
    let settings = AppSettings(defaults: defaults)
    precondition(settings.sharedProjects.isEmpty)
    let cli = home.appendingPathComponent("demo-cli")
    let script = #"""
    #!/bin/sh
    test "$1 $2 $3 $4" = "mcp add myteam --" || exit 1
    printf '[mcp_servers.myteam]\ncommand = "%s"\n' "$5" > "$HOME/.codex/config.toml"
    """#
    try Data(script.utf8).write(to: cli)
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
    let setup = ToolSetup(home: home, program: cli)
    let connected = await settings.confirmSetup(share: true, projects: [path], boundProjects: [], setup: setup, installed: { _ in cli })
    precondition(connected && setup.isConnected(.codex) && setup.isConnected(.cursor) && setup.isAllowed(.cursor))
    precondition(AppSettings(defaults: defaults).setupConfirmed)
    let selected = settings.sharedProjects
    precondition(settings.isTrusted(path) && !settings.isTrusted(other.path))
    _ = try CageHistory.save(data, roots: selected, database: db, excluded: [])
    let notes = try FirstImport.notes(database: db, projects: selected, excluded: [])
    let count = state.projects.importNotes(notes, excluded: [])
    expect(count == 4, "imported \(count) notes: \(state.projects.memories.map(\.text))")
    let duplicate = state.projects.importNotes(notes, excluded: [])
    expect(duplicate == 0, "no duplicate import")
    precondition(state.projects.starterRoster)
    let form = FirstImport.candidate(project:path,available:Engine.allCases)
    let cto = try EmployeeDirectory().save(form,decision:nil,in:&state).role
    precondition(cto.title == "CTO-耿鬼" && form.backups.map(\.engine) == [.claude,.cursor] && form.access == .workspaceWrite)
    try db.save(state)
    let team = try TeamDatabase(url:dbURL).load(starterTeam:true).projects
    precondition(!team.starterRoster && team.employees.count == 2 && team.roles[cto]?.directory == path)
    guard let recall = team.recall(for: Assignment(role:cto,instruction:"接手之前的工程"),business:Business()) else { throw ClientError("Missing imported recall") }
    let snapshot = home.appendingPathComponent("recall.json")
    try JSONEncoder().encode(recall).write(to:snapshot)
    let file = project.appendingPathComponent("handoff.txt")
    for (engine, marker) in [(Engine.codex,"OrchidCursor"),(.claude,"OrchidCodex"),(.cursor,"OrchidCage")] {
        let server = MemoryInterface(engine: engine,database: dbURL,quiet:true,history:ToolHistory(home: home),recall:snapshot,projectRoots:selected)
        func call(_ name:String,_ arguments:[String:String]) throws -> String {
            let body = try JSONSerialization.data(withJSONObject:["jsonrpc":"2.0","id":1,"method":"tools/call","params":["name":name,"arguments":arguments] as [String:Any]])
            let raw = server.answer(String(decoding:body,as:UTF8.self))!
            let result = (try JSONSerialization.jsonObject(with:Data(raw.utf8)) as! [String:Any])["result"] as! [String:Any]
            return (result["content"] as! [[String:Any]])[0]["text"] as! String
        }
        let reply = try call("myteam_recall",["query":marker])
        expect(reply.contains(marker), "missing \(marker): \(reply)")
        if engine == .codex {
            _ = try call("myteam_projects",["action":"create","path":file.path,"content":marker])
        } else {
            let handoff = try call("myteam_projects",["action":"read","path":file.path])
            let obj = try JSONSerialization.jsonObject(with:Data(handoff.utf8)) as! [String:Any]
            precondition(obj["content"] as? String == (engine == .claude ? "OrchidCursor" : "OrchidCodex"))
            _ = try call("myteam_projects",["action":"write","path":file.path,"version":obj["version"] as! String,"content":marker])
        }
        let actual = try String(contentsOf:file, encoding:.utf8)
        expect(actual == marker, "verified file from \(engine)")
    }
    expect(!team.memories.contains { $0.text.contains("hidden12345") || $0.text.contains("UnselectedText") }, "sensitive and unselected data omitted")
    let skipped = try FirstImport.notes(database: db, projects: selected, excluded: Set(try db.catalog().map(\.id)))
    expect(skipped.count == 1, "excluded history stays private")
    print("PASS fresh install: 2 projects, 1 selected, 3 Agent sources + 1 guide, zero duplicates, CTO, three MCP handoffs")
}

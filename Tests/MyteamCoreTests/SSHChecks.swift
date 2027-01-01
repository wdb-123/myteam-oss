import MyteamCore
import Foundation

func checkProjectSSH() throws {
    let employee = Assignment(role: .remote, instruction: "ssh")
    let secretary = Assignment(role: .secretary, instruction: "ssh")
    for access in [EmployeeAccess.readOnly, .workspaceWrite] {
        for task in [employee, secretary] {
            func allowed(live: Bool = true, shared: Bool = true, summary: Bool = false, conversation: Bool = true) -> Bool {
                MacSSH.allowsTask(task, conversation: conversation, access: access, shared: shared,
                                  projectGrant: false, summary: summary, live: live)
            }
            precondition(allowed() && !allowed(shared: false) && !allowed(live: false) && !allowed(summary: true))
            precondition(allowed(conversation: false) == (task.role != .secretary))
            precondition(MacSSH.allowsTask(task, conversation: true, access: access, shared: false,
                                            projectGrant: true, summary: false, live: true)
                         == (task.role != .secretary && access == .workspaceWrite))
        }
    }
    for engine in Engine.allCases {
        for local in [false, true] {
            let task = "ssh worker 编译并跑测试" + (local ? "，并修改本地项目" : "")
            let result = TaskPreflight(task: task, member: "秘书", engine: engine, access: .readOnly,
                canGrant: true, brief: DeviceBrief.make(task: task, cards: [], credentials: []),
                deviceCheck: false, macSSH: true)
            precondition((result.prompt != nil) == local && result.gaps == (local ? [.write] : []))
        }
    }
    try checkCursorSSHEnvironment()
    let config = "Host gpu other * !notme\n  IdentityFile secret\nHost=GPU\nHost \"gpu-2\" # note"
    precondition(MacSSH.aliases(in: config) == ["gpu", "other", "gpu-2"])
    for invalid in ["", "-oProxyCommand=echo", "a@-h", "a@b:0", "a@x:65536", "a@b:", "foo\nhost", "a;b", "a@b@c", "x:1:2"] {
        precondition(MacSSH(invalid) == nil)
    }
    let target = MacSSH("dev@gpu:30898")!
    precondition(Array(target.arguments.suffix(4)) == ["-p","30898","--","dev@gpu"])
    precondition(target.arguments.contains("-oStrictHostKeyChecking=yes") && !target.arguments.contains("-oProxyCommand=none"))
    precondition(Array(MacSSH("my-gpu")!.arguments.suffix(2)) == ["--", "my-gpu"])
    var host = ProjectSSH()
    host.name = "测试节点"
    host.project = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path
    host.expectedHost = "example"
    host.endpoint = "test@localhost:2222"
    host.jump = "jump-test"
    host.folder = "/opt/example"
    host.port = 8100
    let args = try host.arguments()
    precondition(args.contains("-oBatchMode=yes") && args.contains("-oStrictHostKeyChecking=yes"))
    precondition(args.contains("-oForwardAgent=no") && args.contains(where: { $0.contains("-W localhost:2222 jump-test") }))
    let report = try host.report(Data("MYTEAM example test\nDIRECTORY\nLISTENING\nuntrusted content".utf8))
    precondition(report.contains("8100 已监听") && !report.contains("untrusted"))
    precondition((try? host.report(Data("MYTEAM other test\n".utf8))) == nil)
    for edit in ["x;echo", "-oCommand", "x y", "x\na", "a$(id)"] {
        var changed = host
        changed.jump = edit
        precondition((try? changed.arguments()) == nil)
        changed = host
        changed.expectedHost = edit
        precondition((try? changed.arguments()) == nil)
    }
    for path in ["/work/../etc", "/work';id", "/work/script\nls"] {
        var changed = host
        changed.folder = path
        precondition((try? changed.arguments()) == nil)
    }
    var development = host
    development.developmentFile = "src/metrics.py"
    try development.validate()
    let stored = try JSONDecoder().decode(ProjectSSH.self, from: JSONEncoder().encode(host))
    precondition(stored.developmentFile == nil)
    for path in ["../f.py","/f.py","a//f.py","a/../f.py","a/.hidden.py","x.py;id","f.sh","f.py\n"] {
        development.developmentFile = path
        precondition((try? development.validate()) == nil)
    }
    development.folder = ""
    development.developmentFile = "metrics.py"
    precondition((try? development.validate()) == nil)
    development.developmentProject = true
    development.folder = "/opt/example"
    precondition((try? development.validate()) == nil)
    development.developmentFile = nil
    try development.validate()
    precondition(!development.directMode && !development.terminalEnabled)
    development.shellAccess = true
    precondition((try? development.validate()) == nil)
    development.directWrite = true
    try development.validate()
    let live = try JSONDecoder().decode(ProjectSSH.self, from: JSONEncoder().encode(development))
    precondition(live.directMode && live.terminalEnabled && live.modeLabel.contains("SSH"))
    development.folder = "/"
    precondition((try? development.validate()) == nil)
    host.port = -1
    precondition((try? host.arguments()) == nil)
    for engine in Engine.allCases {
        let empty = MemoryInterface(engine: engine, database: URL(fileURLWithPath: "/nonexistent"), quiet: true,
                                    sshProject: "/not-a-project-\(UUID())")
        let listed = empty.answer(#"{"id":1,"method":"tools/list"}"#)
        precondition(listed?.contains("myteam_ssh") == false)
        let denied = empty.answer(#"{"id":2,"method":"tools/call","params":{"name":"myteam_ssh","arguments":{"action":"inspect","id":"x","command":"id"}}}"#)
        precondition(denied?.contains("\"isError\":true") == true)
    }
}

private func checkCursorSSHEnvironment() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let dir = home.appendingPathComponent(".cursor")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: home) }
    let file = dir.appendingPathComponent("mcp.json")
    let setup = ToolSetup(home: home, program: URL(fileURLWithPath: "/test/myteam-memory"))
    let config = Data(#"{"mcpServers":{"myteam":{"command":"/test/myteam-memory","args":["--tool","cursor"],"env":{"OTHER":"keep"}},"other":{"command":"keep"}}}"#.utf8)
    try config.write(to: file)
    try setup.prepareCursorMember()
    let before = try Data(contentsOf: file)
    precondition(before == config)
    try Data(#"{"permissions":{"allow":["Mcp(myteam:*)"]}}"#.utf8).write(to: dir.appendingPathComponent("cli-config.json"))
    try setup.prepareCursorMember()
    let once = try Data(contentsOf: file)
    let root = try JSONSerialization.jsonObject(with: once) as! [String: [String: [String: Any]]]
    let env = root["mcpServers"]?["myteam"]?["env"] as? [String: String]
    precondition(env?["MYTEAM_SSH_PROJECT"] == "${env:MYTEAM_SSH_PROJECT}" && env?["MYTEAM_MEMBER"] == "${env:MYTEAM_MEMBER}")
    precondition(env?["OTHER"] == "keep" && root["mcpServers"]?["other"]?["command"] as? String == "keep")
    try setup.prepareCursorMember()
    let twice = try Data(contentsOf: file)
    precondition(once == twice)
}

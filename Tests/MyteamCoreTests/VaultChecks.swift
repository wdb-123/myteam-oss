import Foundation
import MyteamCore

/// What would be collected on this Mac. Prints counts and shapes, never a value.
@MainActor func listCredentials(_ file: String, folder: String) throws {
    let db = try TeamDatabase(url: URL(fileURLWithPath: file)), key = VaultKey(), start = Date()
    let (findings, hosts) = SessionCatalog().credentials()
    print("\(findings.count) findings, \(hosts.count) hosts in \(Int(Date().timeIntervalSince(start))) s")
    if try !db.hasVault { try db.startVault(key) }
    print("new", try db.collect(findings, key), "again", try db.collect(findings, key))
    let items = try db.credentials()
    print(Dictionary(grouping: items, by: \.kind).map { "\($0.key.rawValue) \($0.value.count)" }.sorted())
    print("passwords without machine", items.count { $0.kind == .password && $0.host.isEmpty })
    let project = URL(fileURLWithPath: folder)
    print("cards", try DeviceCard.create(in: project, hosts: hosts, items: items), "again", try DeviceCard.create(in: project, hosts: hosts, items: items))
    let cards = DeviceCard.load(project)
    print("cards with a password", cards.count { card in items.contains { $0.kind == .password && DeviceCard.matches($0, in: cards).contains(card) } }, "exposed", cards.count(where: \.exposed))
    for item in items where item.kind == .password || item.kind == .token {
        let value = try db.secret(of: item.id, key)
        let shape = value.map { $0.isNumber ? "9" : $0.isLetter ? "a" : "#" }.joined().prefix(24)
        print(item.kind.rawValue, shape, value.count, item.host.isEmpty ? "—" : DeviceCard.matches(item, in: cards).isEmpty ? "other" : "card", item.user.isEmpty ? "no user" : "user", "×\(item.sources.count)")
    }
}

@MainActor func checkVault() throws {
    let fm = FileManager.default, root = fm.temporaryDirectory.appendingPathComponent("myteam-vault-\(UUID())")
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let source = Credential.Source(talk: "Codex:1", title: "部署", date: Date(timeIntervalSince1970: 1_000))
    func find(_ text: String, typed: Bool = true) -> [String] { CredentialFinder.find(text, source: source, typed: typed).map { "\($0.kind.rawValue)|\($0.user)@\($0.host):\($0.port)|\($0.value)" } }
    precondition(find("ssh root@10.0.0.2 -p 2222 密码 fake-Pw1!") == ["密码|root@10.0.0.2:2222|fake-Pw1!"])
    precondition(find("sshpass -p 'a b1c2' ssh ops@gpu1 ls") == ["密码|ops@gpu1:|a b1c2"])
    precondition(find("ssh ops@10.0.0.3\nfakepw123\n连上去看看") == ["密码|ops@10.0.0.3:|fakepw123"])
    precondition(find("10.0.0.4 的密码是：123456，端口 2200") == ["密码|@10.0.0.4:2200|123456"])
    precondition(find("http://me:fake9pw@proxy.example.org:8080/x") == ["密码|me@proxy.example.org:8080|fake9pw"])
    for text in ["password = os.getenv(\"PW1\")", "密码：${DB_PASS1}", "password: your-password1", "密码 10.0.0.1", "passwd=config.py", "密码（见 vault.py:12）", "密码没有核实，99 次"] {
        precondition(find(text).isEmpty, text)
    }

    let key = VaultKey(), file = root.appendingPathComponent("team.sqlite3"), db = try TeamDatabase(url: file)
    precondition(try! VaultKey(code: key.code.lowercased().replacingOccurrences(of: "-", with: " ")).data == key.data && key.code.count == 64)
    precondition((try? VaultKey(code: "ABCD")) == nil && (try! db.vaultFits(key)) == nil)
    precondition((try? db.collect([], key)) == nil, "nothing is sealed before the vault has a key")
    try db.startVault(key)
    precondition(try! db.vaultFits(key) == true && db.vaultFits(VaultKey()) == false)
    let one = Finding(.password, "fake-Pw1!", host: "10.0.0.2", port: "2222", user: "root", source: source)
    let bare = Finding(.password, "fake-Pw1!", source: .init(talk: "Cursor:2", title: "另一个", date: nil))
    let other = Finding(.password, "fake-Pw2!", host: "10.0.0.9", user: "root", source: source)
    let added = try db.collect([bare, one, other], key), repeated = try db.collect([one, other, bare], key)
    precondition(added == 2 && repeated == 0)
    var items = try db.credentials()
    precondition(items.count == 2 && items[0].sources.count == 2 && items[0].state == .found)
    let question = "设备检查 root@10.0.0.2:2222 显卡状态"
    let request = DeviceRequest(question: question)!
    precondition(request.matches(items[0]) && !request.matches(items[1]))
    precondition(request.arguments.last == request.check.command && request.arguments.contains("StrictHostKeyChecking=yes"))
    for wrong in ["root@other:2222", "root@10.0.0.2", "demo@10.0.0.2:2222"] {
        precondition(!DeviceRequest(question: "设备检查 " + wrong + " 显卡状态")!.matches(items[0]))
    }
    for bad in ["设备检查 root@-oProxyCommand 登录", "设备检查 x@a:0 磁盘空间", "设备检查 x@a:65536 系统负载",
                "设备检查 x@a;id 验证登录", question + " ;whoami", "设备检查 x@a:22 自定义"] {
        precondition(DeviceRequest(question: bad) == nil)
    }
    var workspace = Workspace(live: true)
    for unit in [Department.engineering, .marketing] {
        var form = EmployeeForm()
        form.name = unit.rawValue + "-测试"; form.job = unit.rawValue; form.directory = root.path; form.unit = unit
        let member = try workspace.upsert(form)
        let run = workspace.submit("查看显卡", to: member)[0]
        workspace.finish(run, summary: "申请检查。\n\n```myteam-ask\n问题：\(question)\n```", thread: UUID())
        let ask = workspace.openDecisions.first { $0.employeeID == member.id }!
        precondition(request.allowed(ask, in: workspace) == (unit == .engineering))
        if unit == .engineering {
            let resumed = try workspace.answer(ask, with: "GPU 0 空闲")
            precondition(resumed.count == 1 && resumed[0].assignment.role == member && resumed[0].assignment.instruction.contains("GPU 0 空闲"))
        } else { workspace.dismiss(ask) }
        precondition(!request.allowed(ask, in: workspace))
    }
    let opened = try db.secret(of: items[0].id, key)
    precondition(opened == "fake-Pw1!" && (try? db.secret(of: items[0].id, VaultKey())) == nil)
    // The user's decisions outlast another search, also after moving the entry to another machine.
    items[0].state = .kept; items[0].host = "10.0.0.7"; items[1].state = .ignored
    try db.update(items)
    try db.save(try db.load())
    let later = try TeamDatabase(url: file)
    let more = try later.collect([one, other], key), after = try later.credentials()
    precondition(more == 0 && after.map(\.state) == [.kept, .ignored] && after[0].host == "10.0.0.7")
    // Neither the file nor its journal shows a value.
    for name in try fm.contentsOfDirectory(atPath: root.path) {
        let data = try Data(contentsOf: root.appendingPathComponent(name))
        precondition(data.range(of: Data("fake-Pw".utf8)) == nil, name)
    }

    let hosts = KnownHost.read("Host gpu1 gpu-a\n  HostName 10.0.0.2\n  Port 2222\n  User root\n  IdentityFile ~/.ssh/id_x\nHost gpu2\n  HostName=10.0.0.2\nHost *\n  User nobody\n# Host no\n")
    precondition(hosts.map(\.names) == [["gpu1", "gpu-a"], ["gpu2"]] && hosts[1].port == "22" && hosts[0].keys == ["~/.ssh/id_x"])
    items[1].state = .found
    let made = try DeviceCard.create(in: root, hosts: hosts, items: [items[1]])
    precondition(made == 3)
    var cards = DeviceCard.load(root)
    precondition(cards.map(\.name) == ["10.0.0.9", "gpu1", "gpu2"] && cards[1].places == ["10.0.0.2:2222"] && cards.allSatisfy { !$0.exposed })
    var item = items[0]
    (item.host, item.port) = ("10.0.0.2", "2222")
    precondition(DeviceCard.matches(item, in: cards).map(\.name) == ["gpu1"])
    item.port = "22"
    precondition(DeviceCard.matches(item, in: cards).map(\.name) == ["gpu2"])
    item.host = "gpu-a"
    precondition(DeviceCard.matches(item, in: cards).map(\.name) == ["gpu1"])
    // A member's edits stay, and one field is changed without touching the rest.
    let text = cards[1].setting("用途", "训练").replacingOccurrences(of: "## 运维记录\n", with: "## 运维记录\n- 换了显卡\n")
    try Data(text.utf8).write(to: cards[1].file)
    let again = try DeviceCard.create(in: root, hosts: hosts, items: [items[1]])
    cards = DeviceCard.load(root)
    precondition(again == 0 && cards[1]["用途"] == "训练" && cards[1].notes.contains("换了显卡") && cards[1]["状态"] == "待确认")
    precondition(DeviceCard(file: cards[1].file, text: text + "密码：fake-Pw1!").exposed)
    let ignored = try String(contentsOf: root.appendingPathComponent(DeviceCard.folder + "/.gitignore"), encoding: .utf8)
    precondition(ignored == "*\n")
    print("PASS: logins found on this Mac, sealed, kept apart from the device cards in the project")
}

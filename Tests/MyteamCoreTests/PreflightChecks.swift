import Foundation
import MyteamCore

/// The device brief, the remembered login and the check before a task goes out.
@MainActor func checkPreflight() throws {
    let fm = FileManager.default
    let project = fm.temporaryDirectory.appendingPathComponent("preflight-\(UUID().uuidString)", isDirectory: true)
    let cardsFolder = project.appendingPathComponent(DeviceCard.folder)
    try fm.createDirectory(at: cardsFolder, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: project) }
    let path = project.resolvingSymlinksInPath().path
    func card(_ file: String, _ text: String) throws { try Data(text.utf8).write(to: cardsFolder.appendingPathComponent(file)) }
    try card("left.md", "# 左臂训练机\n\n- 用途：GPU 训练\n- 地址：198.51.100.15:2221\n- 登录名：dev\n- 系统：Ubuntu 22.04\n- 显卡：4×A800\n- 连接名：left-arm\n- 钥匙：~/.ssh/id_ed25519\n\n## 运维记录\n")
    try card("right.md", "# 右臂训练机\n\n- 地址：198.51.100.15:2222\n- 登录名：dev\n- 连接名：right-arm\n- 钥匙：~/.ssh/id_ed25519\n")
    try card("box.md", "# 4090 工作站\n\n- 用途：推理\n- 显卡：4090 48G\n- 地址：192.0.2.22\n- 登录名：server、admin\n- 上次成功：admin@192.0.2.22 2026-12-20\n")
    let project2 = URL(fileURLWithPath: path)
    let cards = DeviceCard.load(project2)
    expect(cards.count == 3, "three cards")

    // Matching by address, by port written as -p, by name, and a general GPU ask.
    let byFlag = DeviceBrief.make(task: "ssh -p 2222 dev@198.51.100.15 右臂专项模型 你去看看", cards: cards, credentials: [])
    expect(byFlag.entries.map(\.name) == ["右臂训练机"] && byFlag.entries.first?.user == "dev", "the -p port picks one of two machines on one address")
    let both = DeviceBrief.make(task: "看看 198.51.100.15 上的训练", cards: cards, credentials: [])
    expect(Set(both.entries.map(\.name)) == ["左臂训练机", "右臂训练机"], "an address without a port lists every machine behind it")
    let named = DeviceBrief.make(task: "查一下 left-arm 的显卡", cards: cards, credentials: [])
    expect(named.entries.map(\.name) == ["左臂训练机"] && named.entries.first?.gpu == "4×A800" && named.entries.first?.system == "Ubuntu 22.04", "a connection name finds its card with OS and GPU")
    let general = DeviceBrief.make(task: "检查一下 4090 显卡状态", cards: cards, credentials: [])
    expect(general.entries.map(\.name).contains("4090 工作站"), "a general GPU ask lists the GPU machines")
    expect(general.entries.first { $0.name == "4090 工作站" }?.user == "admin", "the login that last worked wins over the card's first")
    let written = DeviceBrief.make(task: "server@192.0.2.22 看显卡", cards: cards, credentials: [])
    expect(written.entries.first?.user == "server", "a login the owner wrote wins")
    let loose = DeviceBrief.make(task: "检查 192.0.2.30 显卡", cards: cards, credentials: [])
    expect(loose.entries.first?.registered == false && loose.entries.first?.user == "", "an unknown address is listed as not registered")
    expect(DeviceBrief.make(task: "帮我写周报", cards: cards, credentials: []).isEmpty, "no machine, no brief")
    expect(DeviceBrief.make(task: "版本 1.2.3.4 发布", cards: cards, credentials: []).entries.allSatisfy { !$0.registered }, "a version number is never a registered machine")

    // The brief carries paths and aliases, never a secret, even when a card holds one.
    let text = named.text(shell: true, deviceCheck: true)
    expect(text.contains("ssh left-arm") && text.contains("~/.ssh/id_ed25519") && text.contains("SSH 用户 dev"), "the brief says how to connect")
    expect(text.contains("不要再问用户") && text.contains("不要索要"), "the brief tells the member not to ask")
    try card("leak.md", "# 泄露机\n\n- 地址：10.9.9.9\n- 登录名：root\n- 钥匙：-----BEGIN OPENSSH \("PRIVATE") KEY-----\n- 系统：password: hunter2\n")
    let leaked = DeviceBrief.make(task: "看 10.9.9.9", cards: DeviceCard.load(project2), credentials: []).text(shell: true, deviceCheck: true)
    expect(!leaked.contains("hunter2") && !leaked.contains("PRIVATE KEY"), "no secret from a card reaches the brief")
    try fm.removeItem(at: cardsFolder.appendingPathComponent("leak.md"))

    // A password in the vault: the brief points at the fixed device check, never at the password.
    let key = VaultKey(), db = try TeamDatabase(url: project.appendingPathComponent("team.sqlite3"))
    try db.startVault(key)
    let source = Credential.Source(talk: nil, title: "手动添加", date: Date())
    try db.collect([Finding(.password, "fake-Pw9!", host: "192.0.2.40", user: "ops", source: source)], key, state: .kept)
    let vaulted = DeviceBrief.make(task: "查 192.0.2.40 的显卡", cards: cards, credentials: try db.credentials())
    let vaultText = vaulted.text(shell: false, deviceCheck: true)
    expect(vaulted.entries.first?.user == "ops" && vaulted.entries.first?.password == true, "a kept password names the login")
    expect(vaultText.contains("设备检查 ops@192.0.2.40:22 显卡状态") && !vaultText.contains("fake-Pw9!"), "the brief names the check, not the password")

    // The owner's answer to a login question is remembered on the card.
    expect(LoginMemory.place(asking: "检查 192.0.2.30 显卡时，SSH 登录名是哪个？") == "192.0.2.30", "a login question names its address")
    expect(LoginMemory.place(asking: "第二版训完后 4 张卡怎么用？") == nil, "other questions are not login questions")
    expect(LoginMemory.user(from: "devuser") == "devuser" && LoginMemory.user(from: "用户名是 devuser") == "devuser", "a bare login is read")
    expect(LoginMemory.user(from: "你在干什么 ！") == nil && LoginMemory.user(from: "先不查了") == nil, "a sentence is not a login")
    try LoginMemory.remember(user: "devuser", place: "192.0.2.30", in: project2)
    let after = DeviceBrief.make(task: "检查 192.0.2.30 显卡", cards: DeviceCard.load(project2), credentials: [])
    expect(after.entries.first?.registered == true && after.entries.first?.user == "devuser", "the remembered login is used next time")
    try LoginMemory.remember(user: "ops2", place: "192.0.2.22", in: project2)
    let box = DeviceCard.load(project2).first { $0.name == "4090 工作站" }
    expect(box?["登录名"] == "ops2、server、admin" && box?["用途"] == "推理", "an answer goes first on an existing card and keeps the rest")
    try LoginMemory.succeeded(DeviceRequest(endpoint: "server@192.0.2.22", check: .gpu)!, in: project2)
    let worked = DeviceBrief.make(task: "检查 192.0.2.22 显卡", cards: DeviceCard.load(project2), credentials: [])
    expect(worked.entries.first?.user == "server", "a check that worked makes that login the first choice")

    // Preflight verdicts per tool and mode.
    func verdict(_ task: String, _ engine: Engine, _ access: EmployeeAccess, grant: Bool = true, brief: DeviceBrief = DeviceBrief.make(task: "", cards: [], credentials: []), check: Bool = true) -> TaskPreflight {
        TaskPreflight(task: task, member: "阿研", engine: engine, access: access, canGrant: grant, brief: brief, deviceCheck: check)
    }
    let github = "核对 github.com/foo/bar 的 releases 和 tags"
    let cursorAsk = verdict(github, .cursor, .readOnly)
    expect(cursorAsk.gaps.contains(.web) && cursorAsk.gaps.contains(.download), "Cursor Ask cannot read GitHub")
    expect(cursorAsk.prompt?.contains("阿研现在是只读（Ask）模式") == true && cursorAsk.prompt?.contains("Agent") == true, "one clear prompt before the start")
    expect(verdict(github, .cursor, .workspaceWrite).gaps.isEmpty && verdict(github, .cursor, .workspaceWrite).prompt == nil, "Cursor Agent mode reads GitHub, no prompt")
    expect(verdict("搜一下 VLA 最新论文", .codex, .readOnly).gaps.isEmpty, "Codex searches the web read-only")
    expect(verdict("搜一下 VLA 最新论文", .claude, .readOnly).gaps.isEmpty, "Claude searches the web read-only")
    let codexDownload = verdict("把 VLA 论文下载到本地", .codex, .workspaceWrite)
    expect(codexDownload.gaps == [.download] && codexDownload.prompt == nil && codexDownload.note.contains("不要中途停下来问"), "a gap no grant closes gets a note, not a prompt")
    expect(verdict("修复 @ 后带 IP 的问题", .codex, .readOnly).prompt != nil, "writing needs the grant")
    expect(verdict("修复 @ 后带 IP 的问题", .codex, .readOnly, grant: false).prompt == nil, "no prompt when the folder cannot be granted")
    expect(verdict("你好，请回复测试", .cursor, .readOnly).needs.isEmpty && verdict("你好", .cursor, .readOnly).note.isEmpty, "small talk needs nothing")
    let keyed = DeviceBrief.make(task: "ssh -p 2222 dev@198.51.100.15 看看", cards: cards, credentials: [])
    expect(verdict("看看右臂训练", .cursor, .workspaceWrite, brief: keyed).gaps.isEmpty, "Cursor with a shell uses the approved key")
    expect(verdict("看看右臂训练", .cursor, .readOnly, brief: keyed).prompt?.contains("连远程设备") == true, "Cursor Ask cannot reach the machine")
    expect(verdict("看看 GPU", .codex, .readOnly, brief: vaulted).gaps.isEmpty, "a vaulted password goes through the device check")
    expect(verdict("看看 GPU", .codex, .readOnly, brief: vaulted, check: false).gaps == [.device], "without the device check the machine is a gap")
    expect(verdict("看 192.0.2.31", .codex, .workspaceWrite, brief: DeviceBrief.make(task: "看 192.0.2.31", cards: cards, credentials: [])).prompt == nil, "an unknown machine is not fixed by a grant")

    // The grant behind 「允许并开始」 stays on the member and project.
    var archive = Archive(); archive.live = true
    var form = EmployeeForm()
    (form.name, form.job, form.directory, form.unit, form.engine) = ("预检-阿研", "负责研究", path, .engineering, .cursor)
    let role = try archive.projects.upsert(form)
    // Members are hired with write access wherever their project folder can be granted, so the
    // grant behind 「允许并开始」 only changes a member still read-only from an older version.
    expect(archive.projects.roles[role]?.access == .workspaceWrite, "hired with write access to the bound project")
    expect(!archive.projects.grantWrite(for: role), "a grant on a writable member changes nothing")
    if let member = archive.projects.roles[role] {
        expect(verdict("修复 @ 后带 IP 的问题", member.engine, member.access).prompt == nil, "a writable member starts without the prompt")
    }
    print("PASS: device brief, remembered login, preflight verdicts per tool and mode")
}

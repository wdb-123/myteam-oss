import Foundation
import MyteamCore

/// One-click switch of every on-duty member's tool, and its undo.
@MainActor func checkTeamSwitch() throws {
    try checkMacProjectAccess()
    var archive = Archive(); archive.live = true
    // Its own project folder, whatever the working directory. Write access needs a path equal to its resolved
    // form, as the app stores a chosen folder. The working directory under /var reads /private/var and fails that.
    let project = FileManager.default.temporaryDirectory.appendingPathComponent("team-switch-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: project) }
    let path = project.resolvingSymlinksInPath().path
    precondition(EmployeeAccess.canGrant(in: path), path)
    precondition(!CageRuntime.isCheckout(project))
    try FileManager.default.createDirectory(at: project.appendingPathComponent(".git"), withIntermediateDirectories: true)
    precondition(CageRuntime.isCheckout(project.resolvingSymlinksInPath()) && EmployeeAccess.byDefault(.claude, in: path) == .workspaceWrite)
    func hire(_ name: String, directory: String? = path, write: Bool = false, backups: [BackupEngine] = [], cached: Bool = false) throws -> Role {
        var form = EmployeeForm()
        (form.name, form.job, form.directory, form.unit) = (name, "负责" + name, directory, .engineering)
        form.engine = .codex
        if write { form.access = .workspaceWrite }
        form.backups = backups
        form.cached = cached
        return try archive.projects.upsert(form)
    }
    let writer = try hire("切换-甲", write: true, backups: [BackupEngine(engine: .cursor, write: true), BackupEngine(engine: .claude)])
    let talker = try hire("切换-乙")
    let busy = try hire("切换-丙")
    let loose = try hire("切换-丁", directory: nil)
    let resting = try hire("切换-戊", cached: true)
    var team: Workspace { archive.projects }

    let thread = UUID()
    guard let chat = archive.projects.submit("@切换-乙 先聊一句", to: talker).first else { fatalError("no run") }
    _ = archive.projects.finish(chat, summary: "好", thread: thread)
    precondition(team.roles[talker]?.thread == thread)
    guard let job = archive.projects.submit("@切换-丙 跑一个长任务", to: busy).first else { fatalError("no run") }
    precondition(team.roles[busy]?.current != nil)

    var sample = team
    let switched = sample.switchTeam(to: .codex, modelID: "sample-v2", deferBusy: true)
    precondition(switched.busy == [busy] && sample.roles[busy]?.current == job)
    precondition(sample.roles[busy]?.preferredModelID == nil && sample.roles[busy]?.nextModel.id == "sample-v2")
    let test = Assignment(role: writer, instruction: "test")
    precondition(sample.modelID(for: test, on: .codex) == "sample-v2")
    precondition(sample.modelID(for: test, on: .cursor) == nil && sample.lineup(for: test).contains(.cursor))
    let handoff = sample.submit("@切换-甲 备用工具", to: writer).first!
    _ = sample.finish(handoff, summary: "ok", on: .cursor)
    precondition(sample.roles[writer]?.preferredModelID == "sample-v2")
    var cancelled = sample
    _ = cancelled.restoreTeam(switched.previous)
    precondition(cancelled.roles[busy]?.switchingModel == false && cancelled.roles[busy]?.current == job)
    _ = sample.finish(job, summary: "ok")
    precondition(sample.roles[busy]?.preferredModelID == "sample-v2")
    _ = sample.restoreTeam(switched.previous)
    precondition(sample.roles[busy]?.preferredModelID == nil && sample.roles[writer]?.preferredModelID == nil)
    let toCursor = archive.projects.switchTeam(to: .cursor)
    precondition(Set(toCursor.switched) == [writer, talker, loose], "every idle on-duty member moves")
    precondition(toCursor.busy == [busy], "a member mid-task is skipped and named")
    precondition(team.roles[busy]?.engine == .codex && team.roles[busy]?.current == job)
    precondition(team.roles[resting]?.engine == .codex, "cached members stay as they are")
    for role in [writer, talker, loose] { precondition(team.roles[role]?.engine == .cursor) }
    precondition(team.roles[writer]?.backups == [BackupEngine(engine: .claude)], "the new tool is no longer its own backup")
    precondition(team.roles[writer]?.access == .workspaceWrite && team.roles[talker]?.access == .workspaceWrite && team.roles[loose]?.access == .readOnly, "members keep reading and writing in their project; one without a folder cannot")
    precondition(team.roles[talker]?.thread == nil && team.roles[talker]?.hasSession(with: .codex, directory: path) == true, "the old conversation is parked")
    precondition(team.roles[writer]?.directory == path && team.roles[loose]?.directory == nil)

    let again = archive.projects.switchTeam(to: .cursor)
    precondition(again.switched.isEmpty && again.previous.isEmpty && again.busy == [busy], "nothing to do twice")

    let noFolder = archive.projects.switchTeam(to: .claude)
    precondition(!noFolder.switched.contains(loose) && team.roles[loose]?.engine == .cursor, "Cage needs a folder")
    precondition(Set(noFolder.switched) == [writer, talker] && team.roles[talker]?.engine == .claude)
    precondition([writer, talker].allSatisfy { team.roles[$0]?.access == .workspaceWrite })
    let chatFolder = path + "/cage-chat"
    let withFolder = archive.projects.switchTeam(to: .claude, chatDirectory: chatFolder)
    precondition(withFolder.switched == [loose] && team.roles[loose]?.directory == chatFolder)

    // Undo both switches at once: the oldest entry per member wins.
    var previous = EngineAssignment.combine(EngineAssignment.combine(toCursor.previous, noFolder.previous), withFolder.previous)
    let restored = archive.projects.restoreTeam(previous)
    precondition(Set(restored.switched) == [writer, talker, loose] && restored.busy.isEmpty)
    for role in [writer, talker, loose] { precondition(team.roles[role]?.engine == .codex) }
    precondition(team.roles[writer]?.access == .workspaceWrite, "the earlier grant comes back with its tool and project")
    precondition(team.roles[writer]?.backups == [BackupEngine(engine: .cursor, write: true), BackupEngine(engine: .claude)])
    precondition(team.roles[talker]?.thread == thread, "the original conversation resumes")
    precondition(team.roles[loose]?.directory == nil, "the Cage chat folder is dropped again")

    // A member busy during the undo waits for a later one; a rebound project keeps the new folder.
    previous = archive.projects.switchTeam(to: .cursor).previous
    guard let late = archive.projects.submit("@切换-甲 再做一个", to: writer).first else { fatalError("no run") }
    precondition(archive.projects.bind(talker, to: path + "/other"))
    let partial = archive.projects.restoreTeam(previous)
    precondition(partial.busy == [writer] && partial.previous.keys.contains(writer.id) && team.roles[writer]?.engine == .cursor)
    precondition(team.roles[talker]?.engine == .codex && team.roles[talker]?.directory == path + "/other" && team.roles[talker]?.access == .readOnly)
    _ = archive.projects.finish(late, summary: "完成")
    precondition(archive.projects.restoreTeam(partial.previous).switched == [writer] && team.roles[writer]?.access == .workspaceWrite)
    _ = archive.projects.finish(job, summary: "完成")

    var demo = Workspace()
    precondition(demo.switchTeam(to: .cursor).switched.isEmpty, "the demo team is never switched")
    print("PASS: team-wide tool switch skips busy and cached members, parks sessions, restores tools, backups and access")
}

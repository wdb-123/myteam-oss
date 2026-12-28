import Foundation
import MyteamCore

@MainActor func checkTransfers() throws {
    var archive = Archive()
    archive.live = true
    let path = FileManager.default.currentDirectoryPath
    func add(_ name: String, _ unit: Department) throws -> Role {
        var f = EmployeeForm()
        f.directory = path
        f.unit = unit
        f.name = name
        f.job = "原职责"
        f.words = "旧关键词"
        f.handbook = "原配置"
        return try archive.projects.upsert(f)
    }
    let hr = try add("HR-大黄", .hr)
    let a = try add("市场总监-喷火龙", .marketing)
    let b = try add("水箭龟", .marketing)
    let thread = UUID()
    let prior = archive.projects.submit("准备资料", to:a)[0]
    archive.projects.finish(prior, summary:"完成\n```myteam-memory\n进度：原记录保留\n```", thread:thread)
    let folder = try makeDatabaseTestFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appendingPathComponent("team.sqlite3")
    let db = try TeamDatabase(url:url)
    _ = try db.load()
    try db.save(archive)
    let command = "帮我把喷火龙变成产品总监、水箭龟变成市场总监"
    let reply = """
    ```myteam-transfer
    [{"original":"市场总监-喷火龙","unit":"其他","job":"需求与验收","keywords":["原型"],"handbook":"产品新配置"},
    {"original":"水箭龟","unit":"市场","job":"渠道与增长","keywords":["渠道"],"handbook":"市场新配置"}]
    ```
    """
    let busy = archive.projects.submit("准备发布", to:b)[0]
    let first = archive.projects.submit(command)[0]
    precondition(first.assignment.role == hr)
    archive.projects.finish(first,summary:reply)
    precondition(archive.projects.roles[a]?.handbook == "原配置")
    archive.projects.finish(busy,summary:"已完成")
    let invalid = archive.projects.submit("先给调岗建议",to:hr)[0]
    archive.projects.finish(invalid,summary:reply)
    precondition(archive.projects.roles[a]?.handbook == "原配置")
    let run = archive.projects.submit(command)[0]
    archive.projects.finish(run,summary:reply + "\n\n")
    func verify(_ w: Workspace) {
        let p = w.employees.first { $0 == a }!
        let m = w.employees.first { $0 == b }!
        precondition(w.employees.count == 3 && w.openDecisions.isEmpty)
        precondition(p.title == "产品总监-喷火龙" && p.duty == "产品" && p.keywords == ["原型"] && p.responsibility == "需求与验收")
        precondition(m.title == "市场总监-水箭龟" && m.duty == "市场" && m.keywords == ["渠道"])
        precondition(w.roles[a]?.handbook == "产品新配置" && w.roles[b]?.handbook == "市场新配置")
        precondition(w.roles[p]?.thread == thread && w.roles[p]?.access == .workspaceWrite) // a transfer keeps the conversation and the member's default read-write access
        precondition(w.memories.contains { $0.employeeID == a.id && $0.text == "原记录保留" })
        guard case let .dispatch(tasks) = w.plan("原型",to:a) else { fatalError() }
        precondition(tasks.first?.role.title == p.title)
    }
    verify(archive.projects)
    try db.save(archive)
    try verify(db.load().projects)
    print("HR transfer checks passed")
}

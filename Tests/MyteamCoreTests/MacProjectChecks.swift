import Foundation
import MyteamCore
import MyteamSettings

@MainActor func checkMacProjectAccess() throws {
    let suite = "myteam-test-projects-" + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let base = try makeDatabaseTestFolder().resolvingSymlinksInPath()
    defer { try? FileManager.default.removeItem(at: base) }
    let root = base.appendingPathComponent("跨模型 项目")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    let settings = AppSettings(defaults: defaults)
    settings.shareProjects([root.path, "/", NSHomeDirectory()])
    let reopened = AppSettings(defaults: defaults)
    precondition(reopened.sharedProjects == [root.path] && reopened.isTrusted(root.path + "/src"))
    precondition(!reopened.isTrusted(root.path + "2"))
    let path = root.appendingPathComponent("demo.txt").path
    func invoke(_ engine: Engine, _ input: [String:Any], ok: Bool = true) throws -> [String:Any] {
        let api = MemoryInterface(engine: engine, database: base.appendingPathComponent("fixture.db"),
                                  quiet: true, projectRoots: reopened.sharedProjects)
        let request: [String:Any] = ["jsonrpc":"2.0","id":1,"method":"tools/call","params":["name":"myteam_projects","arguments":input] as [String:Any]]
        let line = String(decoding: try JSONSerialization.data(withJSONObject: request), as: UTF8.self)
        let output = try JSONSerialization.jsonObject(with: Data(api.answer(line)!.utf8)) as! [String:Any]
        let result = output["result"] as! [String:Any]
        let text = (result["content"] as! [[String:String]])[0]["text"]!
        precondition(result["isError"] as? Bool == !ok, text)
        return ok ? try JSONSerialization.jsonObject(with: Data(text.utf8)) as! [String:Any] : [:]
    }
    let source = String(repeating:"中文", count:6000)
    let created = try invoke(.claude, ["action":"create","path":path,"content":source])
    _ = try invoke(.claude, ["action":"create","path":path,"content":"overwrite"], ok:false)
    let first = try invoke(.codex, ["action":"read","path":path])
    let second = try invoke(.cursor, ["action":"read","path":path,"offset":first["nextOffset"]!])
    precondition((first["content"] as! String) + (second["content"] as! String) == source)
    let update = try invoke(.cursor, ["action":"write","path":path,"version":first["version"]!,"content":"abcd"])
    _ = try invoke(.codex, ["action":"write","path":path,"version":created["version"]!,"content":"old"], ok:false)
    _ = try invoke(.claude, ["action":"edit","path":path,"version":update["version"]!,"old":"bc","content":"OK"])
    let edited = try String(contentsOfFile: path, encoding:.utf8)
    precondition(edited == "aOKd")
    let link = root.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: base)
    for candidate in [link.path+"/new",root.path+"/../new",root.path+"2/new",root.path+"/.env"] {
        _ = try invoke(.claude, ["action":"create","path":candidate,"content":"blocked"], ok:false)
    }
    let listed = try invoke(.claude, ["action":"list","path":root.path])
    precondition((listed["items"] as! [String]).contains("demo.txt"))
    settings.shareProjects([])
    _ = try invoke(.claude, ["action":"read","path":path], ok:false)
}

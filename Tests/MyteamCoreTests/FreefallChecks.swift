import Foundation
import MyteamCore

/// Synthetic recipient detection, revocation and real cross-process MCP transport.
/// Never looks at a live window or runs a model.
func checkFreefall() throws {
    precondition(FileAssistant.matches("文件传输助手"))
    precondition(FileAssistant.matches("File Transfer"))
    precondition(!FileAssistant.matches("文件传输助手（2）"))
    precondition(!FileAssistant.requested(in:"给我写个报告"))
    precondition(FileAssistant.requested(in:"发到微信文件传输助手"))
    let file = "Myteam.txt"
    precondition(FileAssistant.permitsSend(file:file,preview:[file],assistant:true,sendCount:1))
    for (preview,recipient,count) in [([file,file],true,1),([file],false,1),([file],true,2),
                                      (["other.txt"],true,1),([file,"For account security, log in again."],true,1)] {
        precondition(!FileAssistant.permitsSend(file:file,preview:preview,assistant:recipient,sendCount:count))
    }
    let base = try makeDatabaseTestFolder().resolvingSymlinksInPath()
    defer { try? FileManager.default.removeItem(at:base) }
    let root = base.appendingPathComponent("Demo")
    try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false)
    let scope = MacProjectFiles(roots:[root.path])
    let name = root.appendingPathComponent(file).path
    try Data("Hello".utf8).write(to:URL(fileURLWithPath:name))
    let allowed = try scope.deliveryFile(name)
    precondition(allowed.path == name)
    let link = root.appendingPathComponent("link").path
    try FileManager.default.createSymbolicLink(atPath:link,withDestinationPath:name)
    for path in [link,base.path+"/other.txt",root.path+"/.env",root.path+"/../Demo/"+file] {
        precondition((try? scope.deliveryFile(path)) == nil)
    }
    guard let port = FreefallPort(roots:[root.path],handler:{ command, projects, live in
        guard live(), command.action == "status", projects == [root.path] else { throw ClientError("bad session") }
        return "synthetic-desktop"
    }) else { throw ClientError("无法建立桌面测试会话。") }
    let helper = URL(fileURLWithPath:CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("myteam-memory")
    func query(_ tool:String, grant:Bool) throws -> String {
        let child = Process(), input = Pipe(), output = Pipe()
        child.executableURL = helper
        child.standardInput = input
        child.standardOutput = output
        child.arguments = ["--tool",tool]
        child.environment = [MemoryInterface.memberFlag:"1"]
        if grant {
            if tool == "cursor" { child.environment?[FreefallPort.variable] = port.name }
            else { child.arguments! += [FreefallPort.flag, port.name] }
        }
        try child.run()
        let request = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"myteam_desktop","arguments":{"action":"status"}}}"#
        try input.fileHandleForWriting.write(contentsOf: Data((request+"\n").utf8))
        try input.fileHandleForWriting.close()
        let result = output.fileHandleForReading.readDataToEndOfFile()
        child.waitUntilExit()
        precondition(child.terminationStatus == 0)
        return String(decoding:result,as:UTF8.self)
    }
    for tool in ["codex","cursor","claude"] {
        let ok = try query(tool,grant:true)
        precondition(ok.contains("synthetic-desktop"),ok)
        let no = try query(tool,grant:false)
        precondition(no.contains("isError\":true"))
    }
    port.stop()
    let ended = try query("claude",grant:true)
    precondition(ended.contains("isError\":true"))
    print("PASS: Freefall three MCP clients, revocation, project files and assistant-only delivery checks")
}

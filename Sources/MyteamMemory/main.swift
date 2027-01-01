import Foundation
import MyteamCore

// Started by Codex, Cursor or Claude Code when the user opens them directly. Speaks MCP over standard input and output.
let args = CommandLine.arguments
func value(_ name: String) -> String? { args.firstIndex(of: name).flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil } }
let names: [String: Engine] = ["codex": .codex, "cursor": .cursor, "claude": .claude]
guard let engine = value("--tool").flatMap({ names[$0] }) else {
    FileHandle.standardError.write(Data("usage: myteam-memory --tool codex|cursor|claude [--database path]\n".utf8))
    exit(2)
}
// A standalone Cursor launch may leave unset template variables empty or literal.
let environment = ProcessInfo.processInfo.environment.filter {
    !$0.value.isEmpty && $0.value != "${env:\($0.key)}"
}
let referenceJSON = value("--references") ?? environment[MemoryInterface.referenceFlag]
let references = referenceJSON.flatMap { try? JSONDecoder().decode([String].self, from: Data($0.utf8)) } ?? []
if !references.isEmpty, let meter = value("--meter") {
    setenv(MemoryUsage.variable, meter, 1)
}
let member = environment[MemoryInterface.memberFlag] == "1"
let boundProject = value("--ssh-project") ?? environment["MYTEAM_SSH_PROJECT"]
let sshProject = boundProject ?? (!member && referenceJSON == nil && value("--database") == nil ? FileManager.default.currentDirectoryPath : nil)
let scope = value("--mac-projects") ?? (member ? environment[MacProjectFiles.variable] : nil)
let projects = scope.flatMap { try? Data(contentsOf: URL(fileURLWithPath: $0)) }
    .flatMap { try? JSONDecoder().decode(Set<String>.self, from: $0) } ?? []
let interface = MemoryInterface(engine: engine, database: (value("--database") ?? environment["MYTEAM_REFERENCE_DATABASE"]).map { URL(fileURLWithPath: $0) } ?? MemoryInterface.teamFile,
                                quiet: member || referenceJSON != nil,
                                references: Set(references),
                                history: value("--home").map { ToolHistory(home: URL(fileURLWithPath: $0)) } ?? .shared,
                                // A member's lookup snapshot. Cursor starts this program itself, so it arrives in the environment.
                                recall: (value("--recall") ?? environment[MemberRecall.variable]).map { URL(fileURLWithPath: $0) },
                                proposals: (value("--proposals") ?? environment[MemberRecall.proposalVariable]).map { URL(fileURLWithPath: $0) },
                                sshProject: sshProject, explicitProject: boundProject != nil, projectRoots: projects,
                                desktopPort: value(FreefallPort.flag) ?? (member ? environment[FreefallPort.variable] : nil),
                                imageSSH: args.contains("--image-ssh") || (member && environment["MYTEAM_IMAGE_SSH"] == "1"),
                                routines: (value("--routines") ?? (member ? environment[MemberRoutines.variable] : nil)).map { URL(fileURLWithPath: $0) },
                                routineChanges: (value("--routine-changes") ?? (member ? environment[MemberRoutines.changeVariable] : nil)).map { URL(fileURLWithPath: $0) },
                                cageRoot: value("--cage-root"))
while let line = readLine() {
    if let reply = interface.answer(line) { FileHandle.standardOutput.write(Data((reply + "\n").utf8)) }
}

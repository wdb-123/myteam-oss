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
let referenceJSON = value("--references") ?? ProcessInfo.processInfo.environment[MemoryInterface.referenceFlag]
let references = referenceJSON.flatMap { try? JSONDecoder().decode([String].self, from: Data($0.utf8)) } ?? []
if !references.isEmpty, let meter = value("--meter") {
    setenv(MemoryUsage.variable, meter, 1)
}
let interface = MemoryInterface(engine: engine, database: (value("--database") ?? ProcessInfo.processInfo.environment["MYTEAM_REFERENCE_DATABASE"]).map { URL(fileURLWithPath: $0) } ?? MemoryInterface.teamFile,
                                quiet: ProcessInfo.processInfo.environment[MemoryInterface.memberFlag] != nil || referenceJSON != nil,
                                references: Set(references),
                                history: value("--home").map { ToolHistory(home: URL(fileURLWithPath: $0)) } ?? .shared,
                                // A member's lookup snapshot. Cursor starts this program itself, so it arrives in the environment.
                                recall: (value("--recall") ?? ProcessInfo.processInfo.environment[MemberRecall.variable]).map { URL(fileURLWithPath: $0) },
                                proposals: (value("--proposals") ?? ProcessInfo.processInfo.environment[MemberRecall.proposalVariable]).map { URL(fileURLWithPath: $0) })
while let line = readLine() {
    if let reply = interface.answer(line) { FileHandle.standardOutput.write(Data((reply + "\n").utf8)) }
}

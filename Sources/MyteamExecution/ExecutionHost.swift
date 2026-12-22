import Foundation
import MyteamCore

/// Read the current team after each suspension. No database handle, navigation
/// state or writable workbench is exposed to an engine.
@MainActor package protocol ExecutionHost: AnyObject, Sendable {
    var live: Bool { get }
    var workspace: Workspace { get }
    var business: Business { get }
    var status: [Engine: String] { get }
    var usesLocalFile: Bool { get }
    var referenceDatabase: URL { get }
    var guideFacts: [String: String] { get }
    func attachedFile(_ item: ChatAttachment) throws -> ChatFile
    func resolveSource(_ state: RoleState) async
    func context(for state: RoleState) throws -> ProjectContext
    func isTrusted(_ project: String) -> Bool
    func waitForSaves() async
    func keepConversations(atMostEvery pause: TimeInterval) async
    func receiveNotes()
    func directTurns(in project: String) async -> [ToolTurn]
    func companyBackground(for role: Role, task: Assignment) throws -> String
    func recordHandoff(_ run: Run, from: Engine, to: Engine, because: String, started: Date?, files: [String]?) throws
    func delegate(_ item: Delegation.Item, from run: Run) -> UUID?
    func withdraw(_ id: UUID, from role: Role, reason: String)
    func complete(_ run: Run, started: Date, result: RunResult)
}

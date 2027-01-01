import Foundation
import MyteamCore

/// Read the current team after each suspension. No database handle, navigation
/// state or writable workbench is exposed to an engine.
@MainActor package protocol ExecutionHost: AnyObject, Sendable {
    var live: Bool { get }
    var workspace: Workspace { get }
    var tokenBook: TokenArchive { get }
    func archiveTokens(_ receipt: TokenReceipt)
    var business: Business { get }
    var status: [Engine: String] { get }
    func availableEngine(for task: Assignment) -> Engine?
    var usesLocalFile: Bool { get }
    var referenceDatabase: URL { get }
    var guideFacts: [String: String] { get }
    /// Plugin skills the task calls by name.
    func pluginSkills(for task: Assignment) throws -> [Capability]
    func attachedFile(_ item: ChatAttachment) throws -> ChatFile
    func resolveSource(_ state: RoleState) async
    func context(for state: RoleState) throws -> ProjectContext
    func isTrusted(_ project: String) -> Bool
    func waitForSaves() async
    func keepConversations(atMostEvery pause: TimeInterval) async
    func receiveNotes()
    func directTurns(in project: String) async -> [ToolTurn]
    func companyBackground(for role: Role, task: Assignment, onDemand: Bool) throws -> String
    func recordHandoff(_ run: Run, from: Engine, to: Engine, because: String, started: Date?, files: [String]?) throws
    func delegate(_ item: Delegation.Item, from run: Run) -> UUID?
    func withdraw(_ id: UUID, from role: Role, reason: String)
    func complete(_ run: Run, started: Date, result: RunResult)
    /// The running task read these owner messages itself.
    func absorb(_ ids: [UUID], into run: Run)
    /// The member answered the owner's mid-task words; shown as a reply of its own.
    func answerInterjection(_ text: String, by role: Role)
    /// The owner may still be talking to this member, so a task that has not started waits for the rest.
    func holdsLaunch(_ run: Run) -> Bool
}

extension ExecutionHost {
    func meter(_ role: Role, message: UUID = UUID(), activity: String) -> TokenCapture {
        TokenCapture { [weak self] engine, model, usage, failed in
            self?.archiveTokens(TokenReceipt(message: message, role: role, engine: engine, model: model,
                                             activity: activity, usage: usage, failed: failed))
        }
    }
}

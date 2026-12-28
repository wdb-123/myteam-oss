import Foundation

/// Owns conversation and queue state. UI focus is intentionally not part of this model.
public struct Workspace: Sendable, Codable {
    public internal(set) var roles: [Role:RoleState] = [:]
    /// Name and picture are the user's choice. It is stored in its own table and is never an employee.
    public internal(set) var secretary = Role.secretary
    public internal(set) var events: [GroupEvent] = []
    public internal(set) var artifacts: [Artifact] = []
    // Derived in memory only. Rebuilt on reopen from successful task headers,
    // never from reply text, attached files, CLI history or failed attempts.
    var completed: [Role:[Set<String>]] = [:]
    /// Stored in their own SQLite tables, not in the legacy JSON archive.
    public internal(set) var runs: [RunRecord] = []
    public internal(set) var memories: [ProjectMemory] = []
    public internal(set) var decisions: [Decision] = []
    /// Loaded from the app at launch, never stored with the team.
    public var capabilities: [Capability] = []
    public var openDecisions: [Decision] { decisions.filter { $0.status == .open } }
    private enum CodingKeys: String, CodingKey { case roles, events, artifacts, live }

    public let live: Bool
    public init(live: Bool = false) {
        self.live = live
        if !live {
            roles = Dictionary(uniqueKeysWithValues: Role.allCases.map { ($0, RoleState()) })
            artifacts = Artifact.examples
        }
    }

    public var employees: [Role] {
        roles.keys.sorted { (roles[$0]?.position ?? $0.index) < (roles[$1]?.position ?? $1.index) }
    }
    public var active: [Role] { employees.filter { roles[$0]?.isCached == false } }
    public var cached: [Role] { employees.filter { roles[$0]?.isCached == true } }
}

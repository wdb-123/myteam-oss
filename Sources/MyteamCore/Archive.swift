import Foundation

public struct Archive: Codable, Sendable {
    public var demo = Workspace()
    public var projects = Workspace(live: true)
    package var tokenArchive: TokenArchive?
    public var live = false
    public var demoDraft = ""
    public var projectDraft = ""
    public var projectRecipientID: String?
    public var projectAttachments: [ChatAttachment]?
    public var projectReferences: [ConversationReference]?
    public var operations: [String:OperatingMonth]?
    public var selectedHistory: UUID?
    public var customers: [Customer]?
    public var business: Business?
    /// Working methods the team added itself.
    public var shelf: CapabilityShelf?
    /// What the user did with each suggestion, e.g. "2026-12-15 skipped".
    public var briefChoices: [String:String]?
    /// The research library. Nil until the first paper is filed, so the chat history is read once to fill it.
    public var papers: [Paper]?
    private let version: Int
    public init() { version = 1 }

    public static func load(from url: URL) throws -> Self {
        guard FileManager.default.fileExists(atPath: url.path) else { return Self() }
        var state = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        guard state.version == 1, state.projects.live, !state.demo.live,
              Set(state.demo.roles.keys) == Set(Role.allCases) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        state.demo.recover()
        state.projects.recover()
        state.projects.migrateSlots()
        return state
    }

    public func save(to url: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let data = try JSONEncoder().encode(self)
        try data.write(to: url, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

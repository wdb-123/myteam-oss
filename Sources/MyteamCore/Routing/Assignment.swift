import Foundation

public struct Assignment: Equatable, Sendable, Codable {
    public let role: Role
    /// Frozen at dispatch, including when waiting behind another message.
    public internal(set) var modelChoice: ModelChoice?
    public internal(set) var branch: ConversationBranch?
    public internal(set) var branchHistory: BranchHistory?
    var transfers: [Transfer]?
    public internal(set) var instruction: String
    public let attachments: [ChatAttachment]?
    public internal(set) var references: [ConversationReference]?
    /// Public findings the user approved for this task.
    public internal(set) var material: [SearchHit]?
    /// Background a project step hands to the member. The chat shows the instruction only.
    public internal(set) var context: String?
    /// A daily task the user allowed to search the web. It always runs read-only.
    public internal(set) var web: Bool?
    /// A daily task never changes the project, whatever the member may do otherwise.
    public internal(set) var readOnly: Bool?
    /// Memories the user left out of this task. They stay owed.
    public internal(set) var skipped: [Int]?
    /// Things the owner added while the member was working. Such a task is one bundle, sent when the run ends.
    public internal(set) var followups: [Followup]?
    /// The task the owner cut short to change direction. Its partial work stays in the project.
    public internal(set) var redirected: String?
    /// A one-off owner choice never changes the employee or a branch's bound session.
    package func selecting(_ engine: Engine) -> Assignment? {
        guard branch == nil, web != true || engine.searchesWeb,
              engine.supportsImages || attachments?.contains(where: \.visual) != true else { return nil }
        var copy = self
        copy.modelChoice = ModelChoice(engine: engine)
        return copy
    }

    public init(role: Role, instruction: String, attachments: [ChatAttachment] = [], references: [ConversationReference] = []) {
        self.role = role
        self.instruction = instruction
        self.attachments = attachments.isEmpty ? nil : attachments
        self.references = references.isEmpty ? nil : references
    }
}

public enum RouteDecision: Equatable, Sendable {
    case dispatch([Assignment])
    case clarify(String)
}

/// One message the owner sent to a busy member. Its id is the chat's dispatch event for that message.
public struct Followup: Equatable, Sendable, Codable, Identifiable {
    public let id: UUID
    public internal(set) var text: String
    public init(id: UUID, text: String) { (self.id, self.text) = (id, text) }
}

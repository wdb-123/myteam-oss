import Foundation
import MyteamCore

/// A pending confirmation is immutable. The workspace is checked again when
/// the user approves, since recipients, grants or the draft may have changed.
package struct Plan: Identifiable {
    package let id = UUID()
    package let text: String
    package private(set) var assignments: [Assignment]
    package let focus: DailyBrief.Focus?
    package var retryID: UUID?
    package let moved: Bool
    package let references: [ConversationReference]
    package let personal: Todo?
    package let sourceDraft: String?
    package var recipient: Role? { focus == nil && !moved ? nil : assignments.first?.role }

    package init(text: String, assignments: [Assignment], focus: DailyBrief.Focus? = nil,
                 moved: Bool = false, references: [ConversationReference] = [], personal: Todo? = nil,
                 sourceDraft: String? = nil) {
        self.text = text
        self.assignments = assignments
        self.focus = focus
        self.moved = moved
        self.references = references
        self.personal = personal
        self.sourceDraft = sourceDraft
    }

    /// Retain the sheet identity and excluded memories. Only single chat tasks
    /// use a per-send choice; scheduled work has a separate provider binding.
    package func selecting(_ engine: Engine) -> Plan? {
        guard personal == nil, focus == nil, assignments.count == 1,
              let task = assignments[0].selecting(engine) else { return nil }
        var copy = self
        copy.assignments = [task]
        return copy
    }

    package func matches(_ team: Workspace, selected: Role?, attachments: [ChatAttachment],
                         references current: [ConversationReference]) -> Bool {
        if let retryID, let task = assignments.first {
            return assignments.count == 1 && team.matchesRetry(retryID, task: task)
        }
        guard moved || focus != nil || references == current else { return false }
        let files = moved ? assignments.first?.attachments ?? [] : focus == nil ? attachments : []
        return team.plan(text, attachments: files, to: recipient ?? selected,
                         choice: assignments.first?.modelChoice) == .dispatch(assignments)
    }
}

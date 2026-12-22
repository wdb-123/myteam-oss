import Foundation
import MyteamCore

/// A pending confirmation is immutable. The workspace is checked again when
/// the user approves, since recipients, grants or the draft may have changed.
package struct Plan: Identifiable {
    package let id = UUID()
    package let text: String
    package let assignments: [Assignment]
    package let focus: DailyBrief.Focus?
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

    package func matches(_ team: Workspace, selected: Role?, attachments: [ChatAttachment],
                         references current: [ConversationReference]) -> Bool {
        guard moved || focus != nil || references == current else { return false }
        let files = moved ? assignments.first?.attachments ?? [] : focus == nil ? attachments : []
        return team.plan(text, attachments: files, to: recipient ?? selected,
                         choice: assignments.first?.modelChoice) == .dispatch(assignments)
    }
}

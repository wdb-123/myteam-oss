import Foundation
import MyteamCore

extension DemoStore {
    @discardableResult func addReference(_ reference: ConversationReference) -> Bool {
        guard live, !locked, plan == nil else { return false }
        if draftReferences.contains(where: { $0.id == reference.id }) { return true }
        guard draftReferences.count < 8 else { warning = "单条任务最多引用 8 个会话。"; return false }
        do { try commit { $0.projectReferences = draftReferences + [reference] }; return true }
        catch { warning = error.localizedDescription; return false }
    }

    func removeReference(_ id: String) {
        guard live, !locked, plan == nil else { return }
        try? commit { $0.projectReferences = draftReferences.filter { $0.id != id } }
    }

    func updateFiles(_ items: [ChatAttachment], adding: [ChatFile] = []) {
        guard live, plan == nil, !locked, hasStorage else { return }
        do {
            try ChatAttachment.validate(items)
            try commit(adding: adding) { $0.projectAttachments = items }
        } catch { warning = error.localizedDescription }
    }

    func attach(_ files: [ChatFile]) {
        updateFiles(attachments + files.map(\.ref), adding: files)
    }
}

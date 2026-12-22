import Foundation
import MyteamCore

/// Normalize the outgoing text without consuming the draft or starting a search.
package enum ChatInput {
    package static func message(_ draft: String, recipient: Role?, active: [Role],
                                hasReferences: Bool, hasAttachments: Bool) throws -> String {
        var text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        func bareMention() -> Bool { active.contains { text == "@\($0.title)" || text == "＠\($0.title)" } }
        if hasReferences {
            if text.isEmpty, recipient != nil { text = "请按需查阅参考对话。" }
            if bareMention() { text += " 请按需查阅参考对话。" }
            guard !text.isEmpty else { throw ClientError("请选择员工或输入需要处理的任务。") }
        }
        if hasAttachments {
            if text.isEmpty, let recipient, active.contains(recipient) { text = "请分析所附资料。" }
            guard !text.isEmpty else { throw ClientError("请选择 @ 员工，或补充对附件的处理要求。") }
            if bareMention() { text += " 请分析所附资料。" }
        }
        return text
    }
}

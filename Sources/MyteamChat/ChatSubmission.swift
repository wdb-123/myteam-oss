import Foundation
import MyteamCore

extension Archive {
    /// Apply the agenda entry and its optional assignment together. Callers
    /// publish this candidate only if both validation and routing succeed.
    package mutating func submitChat(_ text: String, to recipient: Role?, skipping: [String: [Int]] = [:],
                                     choice: ModelChoice? = nil, personal: Todo? = nil,
                                     branch: ConversationBranch? = nil, history: BranchHistory? = nil) throws -> [Run] {
        var book = business ?? Business()
        if let personal {
            book.todos = (book.todos ?? []) + [personal]
            try book.validate()
        }
        let localOnly = personal != nil && text.isEmpty
        var team = live ? projects : demo
        let previous = team.events.last?.id
        let runs = localOnly ? [] : team.submit(text, attachments: live ? projectAttachments ?? [] : [],
                                               to: recipient, skipping: skipping,
                                               references: live ? projectReferences ?? [] : [], choice: choice, branch: branch, history: history)
        if localOnly {
            projectDraft = ""
        } else if team.events.last?.id != previous, case .dispatch? = team.events.last?.kind {
            if live {
                projectDraft = ""
                projectAttachments = nil
                projectReferences = nil
            } else {
                demoDraft = ""
            }
        } else if branch != nil {
            throw ClientError("分支未发送，请检查员工、项目和起点。草稿已保留。")
        } else if personal != nil {
            throw ClientError("分派条件已变，日程和任务均未提交。")
        }
        if personal != nil { business = book }
        if live { projects = team } else { demo = team }
        return runs
    }
}

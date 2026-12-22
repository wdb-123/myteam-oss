import Foundation

/// Only an explicit user command supplies the employee IDs and new titles.
/// The model supplies the content of the job card, never the account settings.
struct Transfer: Codable, Equatable, Sendable {
    let id: String
    let original: String
    let title: String

    static func orders(_ text: String, roster: [Role]) -> [Transfer]? {
        let pieces = text.components(separatedBy: CharacterSet(charactersIn: "、，,；;\n"))
        var result: [Transfer] = []
        for piece in pieces {
            let line = piece.filter { !$0.isWhitespace }
            guard let match = line.wholeMatch(of: /(?:请)?(?:帮我)?(?:把|将|让)?([\p{L}0-9-]{1,24}?)(?:变成|改成|转为|转任|调为|调任|调岗为|升为|改为|担任|调到)([\p{L}0-9]{2,12})[。！!]?/) else { return nil }
            guard !["吗", "呢", "如何", "怎么样", "可否", "可以吗"].contains(where: { match.2.hasSuffix($0) }) else { return nil }
            let targets = roster.filter { $0.title == match.1 || $0.shortName == match.1 }
            guard targets.count == 1, let old = targets.first, !result.contains(where: { $0.id == old.id }) else { return nil }
            result.append(Transfer(id: old.id, original: old.title, title: "\(match.2)-\(old.shortName)"))
        }
        return result.isEmpty ? nil : result
    }

    struct Card: Decodable {
        let original: String
        let unit: Department
        let job: String
        let keywords: [String]
        let handbook: String
    }
}

extension Workspace {
    mutating func transfer(_ run: Run, body: String) throws -> String {
        let hr = run.assignment.role
        guard hr.duty == "HR", let directory = roles[hr]?.directory,
              let orders = roles[hr]?.current?.assignment.transfers,
              let cards = try? JSONDecoder().decode([Transfer.Card].self, from: Data(body.utf8)),
              cards.count == orders.count else { throw ClientError("缺少明确的调岗指令或完整档案。") }
        var staged = self
        var changes: [String] = []
        for order in orders {
            guard let old = employees.first(where: { $0.id == order.id && $0.title == order.original }),
                  old != hr, let state = roles[old], state.directory == directory,
                  let card = cards.first(where: { $0.original == old.title }),
                  !card.keywords.isEmpty, !card.handbook.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { throw ClientError("请检查原员工、项目和新岗位配置。") }
            var form = EmployeeForm(role: old, state: state)
            form.name = order.title
            form.unit = card.unit
            form.job = card.job
            form.words = card.keywords.joined(separator: "、")
            form.handbook = card.handbook
            let updated = try staged.upsert(form)
            guard !updated.keywords.isEmpty else { throw ClientError("缺少新岗位关键词。") }
            let change = "\(old.title) → \(updated.title)"
            staged.roles[updated]?.history.append("调岗：" + change)
            changes.append(change)
        }
        self = staged
        return "已调岗：" + changes.joined(separator: "，") + "。原会话和记忆已保留。"
    }
}

extension Assignment {
    var transferGuide: String? {
        guard let transfers else { return nil }
        let list = transfers.map { "\($0.original) → \($0.title)" }.joined(separator: "\n")
        return """
        你负责给已有员工调岗。以下原名和新名由本次用户指令确定。
        \(list)
        一次提交所有人的完整新档案。彻底替换旧职责、关键词、配置，不接管权限或账号。
        产品职能填其他，研发填技术，市场填市场，人事填HR。配置用 Markdown，写清目标、步骤、职责边界、协作和验收。
        仅回复一个 myteam-transfer 代码块，内容是 JSON 数组，original 必须是箭头左侧完整原名。
        不要输出招聘、提问或记忆块。由应用执行并报告结果。
        ```myteam-transfer
        [{"original":"完整原名","unit":"其他","job":"新职责","keywords":["关键词"],"handbook":"# 身份\\n完整新配置"}]
        ```
        """
    }
}

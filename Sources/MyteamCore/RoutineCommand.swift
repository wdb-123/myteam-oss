import Foundation

/// "暂停财报简报的定时任务" / "删掉阿研的每日任务" / "停掉这次每日简报" from the chat.
/// Only Myteam's own scheduled tasks are handled here; a server cron job still goes to a member.
public enum RoutineCommand: Equatable, Sendable {
    public enum Action: String, Equatable, Sendable {
        /// Stops the run in progress and keeps the schedule.
        case stopOnce
        /// Stops the run in progress and skips every later day until resumed.
        case pause
        case resume
        /// Stops the run in progress and removes the task. Saved files stay.
        case delete

        public var verb: String {
            switch self {
            case .stopOnce: "已停掉这一次的"
            case .pause: "已暂停"
            case .resume: "已恢复"
            case .delete: "已删除"
            }
        }
    }

    case apply(Action, [UUID])
    case clarify(String)

    public static func read(_ input: String, routines: [Routine], team: [Role]) -> Self? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 300, !routines.isEmpty else { return nil }
        func has(_ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }
        // Longest first, so "财报简报" wins over "财报".
        let ours = has("定时任务|每日任务|每天任务|每天的任务|例行任务|定时的?任务")
        // Without those words the name must sit right next to the verb: "财报简报里取消汇率一节" is an edit for the member.
        let verbs = "删除|删掉|去掉|移除|恢复|继续|启用|开启|取消|暂停|停掉|停止|停了|关掉|关闭|不要再做|别再做"
        let titled = routines.filter { item in
            guard item.title.count >= 2, text.contains(item.title) else { return false }
            if ours { return true }
            let name = NSRegularExpression.escapedPattern(for: item.title)
            return has("(\(verbs))(一下|掉)?(把)?[「“\"]?\(name)") || has("\(name)[」”\"]?(任务)?(先|就)?(\(verbs))")
        }.sorted { $0.title.count > $1.title.count }
        guard !titled.isEmpty || ours else { return nil }
        // "让阿维把服务器上的定时任务删掉" is work for a member, not Myteam's own schedule.
        if titled.isEmpty, has("(?i)服务器|cron|crontab|launchd|systemd|脚本|代码|仓库|项目里|数据库|接口|按钮|页面|界面|功能") { return nil }

        let action: Action
        if has("删除|删掉|删了|去掉|移除|不要这个") { action = .delete }
        else if has("恢复|继续(执行|做|跑)?|重新(开始|启用|打开)|启用|开启") && !has("不要?再?继续|别再?继续") { action = .resume }
        else if has("(停止|停掉|停下|中止|终止|取消|别做了|不用做了)") && has("这一?次|本次|今天(的|这)?|正在(做|跑|执行)|当前") { action = .stopOnce }
        else if has("取消|暂停|停掉|停止|停了|停一下|关掉|关闭|不要再|别再|不用再|先停") { action = .pause }
        else { return nil }

        if has("^(请问)?(怎么|如何|在哪)|(怎么|如何)(取消|暂停|删除|停止|恢复)|能不能|可以吗|吗[？?]?$") {
            return .clarify("可以直接对我说「暂停某某定时任务」「恢复…」「删除…」或「停掉这一次…」；也可以在员工卡片的定时任务里点 ⋯ 操作。")
        }

        var picked = titled
        if picked.isEmpty {
            let members = team.filter { role in text.contains(role.title) || (role.shortName.count >= 2 && text.contains(role.shortName)) }
            picked = members.isEmpty ? routines : routines.filter { item in members.contains { $0.id == item.member } }
        }
        if action == .stopOnce { picked = picked.filter { $0.run != nil } }
        if action == .resume { picked = picked.filter(\.paused) }
        if action == .pause { picked = picked.filter { !$0.paused || $0.run != nil } }
        if picked.isEmpty {
            guard ours else { return nil }
            switch action {
            case .stopOnce: return .clarify("没有正在执行的定时任务，不用停。")
            case .resume: return .clarify("没有找到已暂停的对应定时任务。")
            case .pause: return .clarify("对应的定时任务已经是暂停状态。")
            case .delete: return .clarify("没有找到对应的定时任务。现有：" + names(routines))
            }
        }
        if picked.count > 1 && !has("全部|所有|都") {
            return .clarify("有 \(picked.count) 个定时任务对得上：\(names(picked))。请说出名字，或者说「全部」。")
        }
        return .apply(action, picked.map(\.id))
    }

    private static func names(_ list: [Routine]) -> String {
        list.prefix(8).map { "「\($0.title)」" }.joined(separator: "、") + (list.count > 8 ? " 等" : "")
    }
}

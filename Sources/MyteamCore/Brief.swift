import Foundation

public extension Role {
    /// What the sidebar calls this member's job.
    var duty: String {
        if self == .secretary { return "秘书" }
        let parts = title.split(separator: "-", maxSplits: 1)
        // "机械专家-维克托" and "机械工程师-…" share the mechanical design methods.
        if parts.count == 2, parts[0].hasPrefix("机械"), !parts[1].isEmpty { return "机械设计" }
        // "采购总监-金算盘" does the same job as "采购": same methods, same records.
        if parts.count == 2, (1...4).contains(parts[0].count), !parts[1].isEmpty { return DataSet.duties.first { parts[0].localizedCaseInsensitiveContains($0) } ?? String(parts[0]) }
        if title == "产品" || title.hasPrefix("产品经理") { return "产品" }
        switch department {
        case .hr: return "HR"
        case .engineering: return "研发"
        case .marketing: return "市场"
        case .other:
            let profile = title + responsibility
            if ["销售", "成交", "客户开发"].contains(where: profile.contains) { return "销售" }
            if ["采购", "询价", "供应商"].contains(where: profile.contains) { return "采购" }
            if ["财务", "会计", "记账"].contains(where: profile.contains) { return "财务" }
            return "成员"
        }
    }
    var shortName: String {
        let parts = title.split(separator: "-", maxSplits: 1)
        if parts.count == 2, (1...4).contains(parts[0].count), !parts[1].isEmpty { return String(parts[1]) }
        return title.hasPrefix(duty) && title.count > duty.count && title != "产品经理" ? String(title.dropFirst(duty.count)) : title
    }
}

/// What the secretary puts in front of the user, who is the CEO: worked out on this Mac from recorded facts. No model is called.
public struct DailyBrief: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case assign(Role, String)
        case project(UUID, String)
        case preview(UUID)
        case issue(UUID)
        case accounts
        case hire
    }
    public struct Focus: Equatable, Sendable, Identifiable {
        public let id: String
        public let title: String
        public let why: String
        public let how: String
        public let action: Action
        public internal(set) var project: String? = nil
        public internal(set) var canPrioritize = false
    }
    public enum Proposal: Equatable, Sendable, Identifiable {
        case setBackup([Role])
        public var id: String {
            switch self {
            case .setBackup: "set-backup"
            }
        }
    }

    public let focuses: [Focus]
    public let proposals: [Proposal]

    public init(month: OperatingMonth, active: [Role], withoutBackup: [Role], customers: [Customer],
                business: Business = Business(), workspace: Workspace? = nil, activity: ProjectActivity = .init()) {
        let seller = active.first { $0.duty == "销售" } ?? active.first { $0.duty == "市场" }
        let builder = active.first { $0.duty == "研发" }
        let caution = "先不要联系客户或对外发布，准备好后给我看。"
        var list: [Focus] = []
        let projects = Self.projectAgenda(business, active: active, workspace: workspace, activity: activity)
        // A promised follow-up comes before everything else. Then closest to money first; within a stage, the one that has waited longest.
        let order: [Customer.Stage] = [.won, .quoted, .talking, .lead, .repeating]
        let open = customers.filter { $0.stage != .repeating && !($0.stage == .won && $0.accepted) }
            .sorted { ($0.due() ? 0 : 1, order.firstIndex(of: $0.stage)!, $0.created) < ($1.due() ? 0 : 1, order.firstIndex(of: $1.stage)!, $1.created) }
        for item in open {
            let need = item.need.isEmpty ? "需求还没有记录" : "需求：\(item.need)"
            let work: String = switch item.stage {
            case .won: "核对交付和验收条件"
            case .quoted: "核对报价，准备跟进消息"
            case .talking: "梳理客户需求和交付范围"
            case .lead, .repeating: "整理还需要向客户确认的问题"
            }
            let next = item.next.isEmpty ? work : item.next
            let title = "\(item.name) · \(next)"
            let owner = item.stage == .won ? builder ?? seller : seller
            list.append(Focus(id: "customer-\(item.id.uuidString)-\(item.stage.rawValue)", title: title,
                              why: (item.due() ? "已到跟进时间。" : "") + need,
                              how: owner.map { "让\($0.shortName)整理相关材料和待确认项，交给你过目。" } ?? "先新增一位销售，再派给对方。",
                              action: owner.map { .assign($0, "客户「\(item.name)」。\(need)。下一步：\(next)。请据此备好材料和待确认项。\(caution)") } ?? .hire))
        }
        let due = open.prefix { $0.due() }.count
        let urgent = projects.prefix { !$0.canPrioritize }
        list.insert(contentsOf: urgent, at: due)
        list.append(contentsOf: projects.dropFirst(urgent.count))
        if month.gap == nil {
            list.append(Focus(id: "accounts", title: "先填好本月的目标、收入和成本", why: "没有这三个数字，就不知道离盈利还差多少。",
                              how: "打开账目，填写利润目标、已确认收入和全部成本。", action: .accounts))
        }
        focuses = list

        proposals = Self.proposals(withoutBackup: withoutBackup)
    }

    /// The navigation badge should not build and sort a full customer briefing.
    public static func proposals(withoutBackup roles: [Role]) -> [Proposal] {
        roles.isEmpty ? [] : [.setBackup(roles)]
    }
}

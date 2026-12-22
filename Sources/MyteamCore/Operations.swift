import Foundation

public enum Department: String, Codable, CaseIterable, Sendable {
    case hr = "HR", engineering = "技术", marketing = "市场", other = "其他"

    public var goals: String {
        switch self {
        case .hr: "按需要创建能独立交付的 AI 员工，找能真正节省工时的 Skill"
        case .engineering: "交付客户需求，修复故障，让客户用上新版功能"
        case .marketing: "通过宣发获得付费客户，控制获客成本"
        case .other: "按员工职责执行"
        }
    }

    public static func infer(_ profile: String) -> Self {
        let value = profile.lowercased()
        if ["hr-", "招聘", "招人", "人事", "人力资源"].contains(where:value.contains) || value.hasPrefix("hr ") { return .hr }
        if ["市场营销","市场推广","宣发","新媒体","品牌推广","营销策划","市场部"].contains(where:value.contains) || value.hasPrefix("市场") { return .marketing }
        if ["技术","研发","架构师","编程","开发","debug","软件工程","修复缺陷"].contains(where:value.contains) { return .engineering }
        return .other
    }

    static func intent(_ text: String) -> Self? {
        let value = text.lowercased()
        if ["宣发","推广文案","宣传","推文","发帖","营销","公众号","小红书","视频脚本","样片","视频剪辑","剪辑视频","多平台发布","一键发布","发视频"].contains(where:value.contains) { return .marketing }
        if value.contains("skill") && ["找","推荐","评估","搜"].contains(where:value.contains) { return .hr }
        if ["debug","bug","排错","修复","修 bug","调试","开发","功能","需求实现","版本迭代","版本升级","发版","群聊","对话框","输入框","对话窗口","自动指派","路由逻辑","渲染","编译","闪退","报错","卡顿","没生效","不生效","没显示","不显示","软件上"].contains(where:value.contains) { return .engineering }
        if value.contains("技能推荐") { return .hr }
        return nil
    }
}

/// A month is a reporting period, not a set of chat events. Employee amounts
/// can overlap and are deliberately never added to the team accounts.
public struct OperatingMonth: Equatable, Codable, Sendable {
    public var revenue: Decimal?
    public var costs: Decimal?
    public var target: Decimal?
    public var source = ""
    public var goals: [String:[Contribution]] = [:]
    /// Optional detail behind `costs`. When present it must add up to it.
    public var costItems: [CostItem]?
    public init() {}

    /// Recorded lines, or the amounts written in the source note if they add up exactly.
    public var costBreakdown: [CostItem] {
        if let costItems { return costItems }
        guard let costs, costs > 0,
              let pattern = try? NSRegularExpression(pattern: #"([\p{Han}A-Za-z][\p{Han}A-Za-z ]*?)\s*([0-9]+(?:\.[0-9]{1,2})?)\s*元"#) else { return [] }
        let text = source as NSString
        let items = pattern.matches(in: source, range: NSRange(location: 0, length: text.length)).compactMap { match -> CostItem? in
            var name = text.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
            if name.hasPrefix("月费"), name != "月费" { name = String(name.dropFirst(2)).trimmingCharacters(in: .whitespaces) }
            guard let amount = Decimal(string: text.substring(with: match.range(at: 2)), locale: Locale(identifier: "en_US_POSIX")),
                  amount > 0, !name.contains("收入"), !name.contains("目标") else { return nil }
            return CostItem(name, amount)
        }
        return items.count > 1 && items.map(\.amount).reduce(0, +) == costs ? items : []
    }

    public var balance: Decimal? {
        guard let revenue, let costs else { return nil }
        return revenue - costs
    }
    public var gap: Decimal? {
        guard let balance, let target else { return nil }
        return target - balance
    }

    public func validate() throws {
        if let target, target <= 0 { throw ClientError("利润目标应大于 0。") }
        if (revenue ?? 0) < 0 || (costs ?? 0) < 0 { throw ClientError("收入和成本不能为负。") }
        if (revenue != nil || costs != nil) && source.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
            throw ClientError("请标明经营数据的来源和截至日期。")
        }
        if let costItems {
            guard costItems.allSatisfy({ $0.amount > 0 && !$0.name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }) else {
                throw ClientError("每条成本都要有名称和大于 0 的金额。")
            }
            guard costItems.map(\.amount).reduce(0,+) == costs ?? 0 else { throw ClientError("成本明细与总成本不一致。") }
        }
        for items in goals.values {
            var names = Set<String>()
            for item in items {
                try item.validate()
                guard names.insert(item.metric.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()).inserted else {
                    throw ClientError("该员工本月已有同名指标，请直接点击原指标更新。")
                }
            }
        }
    }

    // Only the chosen employee's figures enter the editable draft, never the books or source notes.
    public func reviewDraft(for role: Role, period: String) -> String? {
        guard let items = goals[role.id], !items.isEmpty else { return nil }
        let rows = items.map { item in
            let actual = item.actual.map { "\($0)\(item.unit)" } ?? "未录入"
            let target = item.target.map { "\(item.lowerIsBetter ? "≤" : "≥")\($0)\(item.unit)" } ?? "未设定"
            return "「\(item.metric)」目标\(target)，实际\(actual)"
        }
        return "@\(role.title) 请复盘 \(period)：\(rows.joined(separator:"；"))。说明给客户带来的变化、对收入或成本的影响和依据。缺数据就指出缺口，不估算利润。提出下一步最值得做的一件事和验收标准，先不要执行。"
    }
}

public struct CostItem: Equatable, Codable, Identifiable, Sendable {
    public let id: UUID
    public var name: String
    public var amount: Decimal
    public init(_ name: String, _ amount: Decimal) { id = UUID(); self.name = name; self.amount = amount }
}

public struct Contribution: Equatable, Codable, Identifiable, Sendable {
    public let id: UUID
    public var metric: String
    public var unit: String
    public var impact: String
    public var lowerIsBetter: Bool
    public var target: Decimal?
    public var actual: Decimal?
    public var evidence = ""

    public init(_ metric: String, _ unit: String, _ impact: String, lower: Bool = false) {
        id = UUID()
        self.metric = metric
        self.unit = unit
        self.impact = impact
        lowerIsBetter = lower
    }

    public var attained: Bool? {
        guard let target, let actual else { return nil }
        return lowerIsBetter ? actual <= target : actual >= target
    }

    public func validate() throws {
        guard [metric,unit,impact].allSatisfy({ !$0.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }),
              let target, target >= 0, lowerIsBetter || target > 0 else {
            throw ClientError("请填写指标、单位、经营贡献和目标值。上限目标可设为零。")
        }
        if let actual, actual < 0 || evidence.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
            throw ClientError("实际值必须非负，并附上依据和截至日期。")
        }
        if unit == "%", target > 100 || (actual ?? 0) > 100 { throw ClientError("百分比不能超过 100。") }
    }

    public static func suggestions(for unit: Department) -> [Self] {
        switch unit {
        case .hr: [
            Self("关键岗位到岗并独立交付", "人", "按本月首次独立交付验收去重，补齐付费项目的交付能力"),
            Self("Skill 实际净节省工时", "小时", "同任务前后耗时差 × 真实使用次数，扣除配置与维护时间；不直接折算利润")
        ]
        case .engineering: [
            Self("付费需求验收金额", "元", "按客户签收的需求去重，推动合同履约，不重复计入团队收入"),
            Self("故障阻断客户使用时长", "小时", "按事件记录合并重叠时段，降低退款与流失风险", lower:true),
            Self("新版本付费客户采用率", "%", "已使用新版核心功能的客户 ÷ 可升级付费客户；无适用客户时留空")
        ]
        case .marketing: [
            Self("宣发带来的首次付费客户", "家", "按约定归因窗口和首笔付款记录去重，剔除全额退款，不按曝光或发帖数计"),
            Self("新增付费客户获客成本", "元/家", "同口径宣发投入 ÷ 新增付费客户数；无新增客户时留空", lower:true)
        ]
        case .other: []
        }
    }
}

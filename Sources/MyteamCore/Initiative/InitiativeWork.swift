import Foundation

extension Initiative {
    /// A kind of step. Standard steps keep their saved names; `package` is one approved task of a phase plan.
    public enum Work: Codable, Hashable, Sendable {
        case research, plan, tech, supply, market, sales, cost, proposal, build, content, leads, operations, acceptance, purchaseCheck, actualCost

        case package(Int)

        // Preserve the original string representation in saved projects.
        static let standard: [Work] = [.research, .plan, .tech, .supply, .market, .sales, .cost, .proposal,
                                       .build, .content, .leads, .operations, .acceptance, .purchaseCheck, .actualCost]
        public var rawValue: String {
            switch self {
            case .research: return "research"
            case .plan: return "plan"
            case .tech: return "tech"
            case .supply: return "supply"
            case .market: return "market"
            case .sales: return "sales"
            case .cost: return "cost"
            case .proposal: return "proposal"
            case .build: return "build"
            case .content: return "content"
            case .leads: return "leads"
            case .operations: return "operations"
            case .acceptance: return "acceptance"
            case .purchaseCheck: return "purchaseCheck"
            case .actualCost: return "actualCost"
            case .package(let index): return "task" + String(index + 1)
            }
        }
        public init?(rawValue: String) {
            if let work = Self.standard.first(where: { $0.rawValue == rawValue }) { self = work }
            else if rawValue.hasPrefix("task"), let index = Int(rawValue.dropFirst(4)), index > 0 { self = .package(index - 1) }
            else { return nil }
        }
        public init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            guard let work = Work(rawValue: try value.decode(String.self)) else {
                throw DecodingError.dataCorruptedError(in: value, debugDescription: "未知项目步骤")
            }
            self = work
        }
        public func encode(to encoder: Encoder) throws {
            var value = encoder.singleValueContainer()
            try value.encode(rawValue)
        }

        public var duty: String {
            switch self {
            case .research, .plan, .proposal, .acceptance: "产品"
            case .package: "指定员工"
            case .operations: "运维"
            case .tech, .build: "研发"
            case .supply, .purchaseCheck: "采购"
            case .market, .content: "市场"
            case .sales, .leads: "销售"
            case .cost, .actualCost: "财务"
            }
        }
        public var name: String {
            switch self {
            case .package(let index): "任务 \(index + 1)"
            case .research: "找需求"
            case .plan: "产品计划"
            case .tech: "评估方案和工期"
            case .supply: "评估物料和交期"
            case .market: "评估获客"
            case .sales: "评估成交"
            case .cost: "核算成本"
            case .proposal: "写立项书"
            case .build: "带队开发"
            case .content: "准备发布内容"
            case .leads: "准备线索跟踪"
            case .operations: "验证部署与运维"
            case .purchaseCheck: "采购成品复核"
            case .actualCost: "核对实际投入"
            case .acceptance: "验收与汇总"
            }
        }
        /// Nobody can stand in for the product member; an empty review seat is shown to the user instead.
        public var required: Bool { duty == "产品" }
        var review: Bool { [.tech, .supply, .market, .sales].contains(self) }
    }
}

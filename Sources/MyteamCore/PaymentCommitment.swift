import Foundation

public extension Initiative {
    /// What a named customer told the user about paying for this project.
    /// Only the user records it. A member's report never creates or changes one.
    struct Commitment: Identifiable, Equatable, Codable, Sendable {
        public enum Level: String, Codable, CaseIterable, Sendable {
            case verbal = "口头愿意", committed = "具体承诺", deposit = "已收定金"
        }
        public let id: UUID
        public let customer: UUID
        public let level: Level
        public let amount: Decimal?
        /// Who signs off the payment on the customer's side.
        public let decider: String
        /// When the customer wants it.
        public let due: Date?
        /// Where the user can check it again: a chat record, a contract, a transfer.
        public let proof: String
        public let recorded: Date

        /// Interest without a figure keeps the project in validation.
        public var opensWork: Bool { level != .verbal }

        public init(customer: Customer, level: Level, amount: Decimal? = nil, decider: String = "",
                    due: Date? = nil, proof: String = "", recorded: Date = Date()) throws {
            let decider = decider.trimmingCharacters(in: .whitespacesAndNewlines)
            let proof = proof.trimmingCharacters(in: .whitespacesAndNewlines)
            try customer.validate()
            guard decider.count <= 60, proof.count <= 400 else { throw ClientError("拍板人限 60 字，凭证位置限 400 字。") }
            if let amount, amount <= 0 { throw ClientError("金额要大于 0，没谈到金额就留空。") }
            if level != .verbal {
                guard amount != nil else { throw ClientError("请填写对方答应的金额。") }
                guard !decider.isEmpty else { throw ClientError("请填写对方谁拍板付款。") }
                guard !proof.isEmpty else { throw ClientError("请填写凭证在哪里，例如聊天记录、合同或转账截图的位置。") }
            }
            if level == .committed, due == nil { throw ClientError("请填写对方要求的交付日期。") }
            if level == .deposit, !customer.paid { throw ClientError("客户档案里还没有这位客户的已收金额，请先在客户页记录实收。") }
            (id, self.customer, self.level, self.amount) = (UUID(), customer.id, level, amount)
            (self.decider, self.due, self.proof, self.recorded) = (decider, due, proof, recorded)
        }
    }

    /// A concrete commitment or a deposit. The only thing that lets work beyond demand research start.
    var funded: Bool { commitments?.contains(where: \.opensWork) == true }

    /// Demand research is back and nobody has yet said what they would pay.
    var awaitsCommitment: Bool {
        stage == .preparing && !funded && step(.research).status == .done && step(.plan).status == .waiting
    }

    mutating func record(_ commitment: Commitment) {
        guard [.preparing, .deciding, .running].contains(stage), (commitments ?? []).count < 50 else { return }
        commitments = (commitments ?? []) + [commitment]
    }

    /// Withdrawing the last one stops later steps from being handed out. Work already running finishes.
    mutating func withdrawCommitment(_ id: UUID) {
        commitments?.removeAll { $0.id == id }
        if commitments?.isEmpty == true { commitments = nil }
    }
}

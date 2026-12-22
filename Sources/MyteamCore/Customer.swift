import Foundation

/// One record from first contact to repeat purchase. Amounts here are per customer
/// and are never added to the monthly accounts, which the user confirms separately.
public struct Customer: Identifiable, Equatable, Codable, Sendable {
    public enum Stage: String, Codable, CaseIterable, Sendable {
        case lead = "线索", talking = "沟通", quoted = "报价", won = "成交", repeating = "复购"
    }
    public struct Note: Identifiable, Equatable, Codable, Sendable {
        public let id: UUID
        public let date: Date
        public let text: String
    }
    public let id: UUID
    public let created: Date
    public var name = ""
    public var stage = Stage.lead
    public var source = ""
    public var need = ""
    /// Where a member found them. Optional, so older records still open.
    public var link: String?
    public var next = ""
    /// When sales has to get back to them.
    public var followUp: Date?
    /// The project whose content brought them in.
    public var project: UUID?
    public var studioRelease: UUID?
    public var received: Decimal?
    public var acquisition: Decimal?
    public var delivery: Decimal?
    /// Evidence that the customer, not the team, considers the work done.
    public var accepted = false
    public private(set) var notes: [Note] = []

    public init(created: Date = Date()) { id = UUID(); self.created = created }

    public var margin: Decimal? {
        guard let received, let acquisition, let delivery else { return nil }
        return received - acquisition - delivery
    }
    public func due(now: Date = Date(), calendar: Calendar = .current) -> Bool {
        followUp.map { calendar.startOfDay(for: $0) <= calendar.startOfDay(for: now) } ?? false
    }
    public var paid: Bool { (received ?? 0) > 0 }

    public mutating func record(_ text: String, date: Date = Date()) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { notes.append(Note(id: UUID(), date: date, text: text)) }
    }

    public func validate() throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ClientError("请填写客户名称。") }
        guard [received, acquisition, delivery].allSatisfy({ ($0 ?? 0) >= 0 }) else { throw ClientError("金额不能为负。") }
    }
}

/// Figures the customer file can prove. Nil means not enough is recorded.
public struct CustomerFigures: Equatable, Sendable {
    public let paying: Int
    public let acquisitionCost: Decimal?
    public let repeatRate: Int?

    public init(_ customers: [Customer]) {
        let paid = customers.filter(\.paid)
        paying = paid.count
        let costs = paid.compactMap(\.acquisition)
        acquisitionCost = !paid.isEmpty && costs.count == paid.count ? costs.reduce(0, +) / Decimal(paid.count) : nil
        repeatRate = paid.isEmpty ? nil : Int((Double(paid.filter { $0.stage == .repeating }.count) / Double(paid.count) * 100).rounded())
    }
}

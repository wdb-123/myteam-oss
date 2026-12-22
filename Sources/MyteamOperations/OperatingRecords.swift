import Foundation
import MyteamCore

/// A read-only view of the reporting periods and decisions in one snapshot.
package struct OperatingRecords {
    private let months: [String: OperatingMonth]
    private let choices: [String: String]

    package init(_ state: Archive) {
        months = state.operations ?? [:]
        choices = state.briefChoices ?? [:]
    }

    package func month(_ key: String) -> OperatingMonth { months[key] ?? OperatingMonth() }

    package static func period(_ date: Date = Date()) -> String {
        let calendar = Calendar(identifier: .gregorian)
        return String(format: "%04d-%02d", calendar.component(.year, from: date), calendar.component(.month, from: date))
    }
    package static func day(_ date: Date = Date()) -> String {
        period(date) + String(format: "-%02d", Calendar(identifier: .gregorian).component(.day, from: date))
    }
    package static func daysLeft(on date: Date) -> Int {
        let calendar = Calendar(identifier: .gregorian)
        return (calendar.range(of: .day, in: .month, for: date)?.count ?? 30) - calendar.component(.day, from: date)
    }

    package enum Decision {
        case skipped, assigned, declined

        func value(on date: Date) -> String {
            switch self {
            case .skipped: OperatingRecords.day(date) + " skipped"
            case .assigned: OperatingRecords.day(date) + " assigned"
            case .declined: OperatingRecords.period(date)
            }
        }
    }

    package func contains(_ decision: Decision, for id: String, on date: Date = Date()) -> Bool {
        choices[id] == decision.value(on: date)
    }
}

extension Archive {
    package mutating func record(_ decision: OperatingRecords.Decision, for id: String, on date: Date = Date()) {
        if briefChoices == nil { briefChoices = [:] }
        briefChoices?[id] = decision.value(on: date)
    }

    package mutating func saveMonth(_ month: OperatingMonth, key: String) throws {
        try month.validate()
        if operations == nil { operations = [:] }
        operations?[key] = month
    }

    package mutating func saveCustomer(_ customer: Customer) throws {
        try customer.validate()
        var list = customers ?? []
        if let i = list.firstIndex(where: { $0.id == customer.id }) { list[i] = customer }
        else { list.append(customer) }
        customers = list
    }

    package mutating func removeCustomer(_ id: UUID) {
        customers?.removeAll { $0.id == id }
    }

    package mutating func updateBusiness(_ change: (inout Business) throws -> Void) throws {
        var next = business ?? Business()
        try change(&next)
        try next.validate()
        business = next
    }
}

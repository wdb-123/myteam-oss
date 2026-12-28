import Foundation

extension Initiative {
    // MARK: Figures

    public var absentDuties: [String] { steps.filter { $0.status == .absent && Self.preparing.joined().contains($0.work) }.map(\.work.duty) }
    public var days: Decimal? { step(.tech).estimate?.days }
    /// Finance has seen every review. Without finance, a sum is shown only when every present reviewer gave a number.
    public var cost: Decimal? {
        if step(.cost).status == .done { return step(.cost).estimate?.cost }
        let given = steps.filter { $0.work.review && $0.status == .done }
        let costs = given.compactMap { $0.estimate?.cost }
        return given.isEmpty || costs.count != given.count ? nil : costs.reduce(0, +)
    }
    public func due(_ calendar: Calendar = .current) -> Date? {
        guard let approved, let days else { return nil }
        return calendar.date(byAdding: .day, value: NSDecimalNumber(decimal: days).intValue, to: approved)
    }
}

/// One plain line at the end of a review, readable by the user and by Myteam.
public struct Estimate: Equatable, Sendable {
    public enum Verdict: String, Sendable { case support = "支持", conditional = "有条件支持", oppose = "反对" }
    public let days: Decimal?
    public let cost: Decimal?
    public let verdict: Verdict?

    static let format = "【评审】工期：数字 天；成本：数字 元；结论：支持／有条件支持／反对"

    /// The last such line counts. A range or a missing unit is not turned into a number.
    public init?(_ text: String) {
        guard let line = text.split(whereSeparator: \.isNewline).last(where: { $0.contains("【评审】") }) else { return nil }
        let plain = line.replacingOccurrences(of: "*", with: "").replacingOccurrences(of: ",", with: "")
        func amount(_ label: String, _ unit: String) -> Decimal? {
            guard let range = plain.range(of: "\(label)[：:]\\s*¥?\\s*[0-9]+(\\.[0-9]+)?\\s*\(unit)", options: .regularExpression),
                  let digits = plain[range].range(of: "[0-9]+(\\.[0-9]+)?", options: .regularExpression) else { return nil }
            return Decimal(string: String(plain[range][digits]), locale: Locale(identifier: "en_US_POSIX"))
        }
        days = amount("工期", "天")
        cost = amount("成本", "元")
        let end = plain.range(of: "结论[：:]", options: .regularExpression).map { plain[$0.upperBound...].trimmingCharacters(in: .whitespaces) } ?? ""
        verdict = [Verdict.conditional, .support, .oppose].first { end.hasPrefix($0.rawValue) && !end.contains("／") }
    }
}

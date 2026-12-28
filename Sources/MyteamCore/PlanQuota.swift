import Foundation

/// Display only. Included usage is not a hard stop when overage billing is enabled.
package struct PlanQuota: Sendable {
    package struct Meter: Sendable {
        package let name: String
        package let used: Double
        package var reset: Date?
        package var remaining: Double { 100 - used }
        package var label: String {
            if remaining > 0 && remaining < 0.1 { return "<0.1%" }
            return remaining.formatted(.number.precision(.fractionLength(0...1))) + "%"
        }
    }
    package let meters: [Meter]
    package let observed: Date
    package var detail: String?
    package var cached = false

    package func outdated(at now: Date) -> Bool {
        cached || !(0..<900).contains(now.timeIntervalSince(observed)) || meters.contains { ($0.reset ?? .distantFuture) <= now }
    }

    package func warning(at now: Date) -> String? {
        guard !outdated(at: now), let tightest = meters.max(by: { $0.used < $1.used }),
              tightest.used >= 85 else { return nil }
        return "\(tightest.name) 剩 \(tightest.label)"
    }
}

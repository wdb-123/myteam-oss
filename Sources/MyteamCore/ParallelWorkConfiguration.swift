import Foundation

/// Configuration shared by the scheduler and its regression checks.
public enum ParallelWorkConfiguration: Sendable {
    public static let defaultLimit = 4
    public static let allowedRange = 1...8

    public static func normalized(_ requested: Int?) -> Int {
        guard let requested, allowedRange.contains(requested) else { return defaultLimit }
        return requested
    }
}

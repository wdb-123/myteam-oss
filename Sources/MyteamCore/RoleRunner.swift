import Foundation

/// A runner receives one scoped role assignment, never the entire group transcript.
public protocol RoleRunner: Sendable {
    func run(_ run: Run) async throws -> String
}

public struct SimulatedRunner: RoleRunner {
    public init() {}
    public func run(_ run: Run) async throws -> String {
        try await Task.sleep(for: .seconds(run.assignment.role == .pi ? 2 : 4))
        return switch run.assignment.role {
        case .pi: "样例训练指标未发现异常波动。"
        case .xdec: "样例回归结果：通过 24 项，剩余 3 项。"
        default: "已生成 \(run.assignment.role.title) 的样例任务回报。"
        }
    }
}

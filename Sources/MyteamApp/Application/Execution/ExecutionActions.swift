import MyteamExecution
import Foundation
import MyteamCore

extension DemoStore {
    var steps: [Role: [AgentStep]] { runCoordinator.steps }
    var working: [Role: Engine] { runCoordinator.working }
    var exhausted: [Engine: Date] { runCoordinator.exhausted }
    var squads: [Role: [String]] { runCoordinator.squads }
    var waiting: Set<Role> { runCoordinator.waiting }
    var stopping: Set<UUID> { runCoordinator.stopping }
    var syncStatus: [Role: String] { runCoordinator.syncStatus }
    var locate: (Engine) -> URL? {
        get { runCoordinator.locate }
        set { runCoordinator.locate = newValue }
    }
    var signedIn: (Engine) async -> Bool {
        get { runCoordinator.signedIn }
        set { runCoordinator.signedIn = newValue }
    }

    static var parallelLimit: Int { RunCoordinator.parallelLimit }
    static func setParallelLimit(_ value: Int) { RunCoordinator.setParallelLimit(value) }
    func isExhausted(_ engine: Engine) -> Bool { runCoordinator.isExhausted(engine) }
    func cancel(_ role: Role) { runCoordinator.cancel(role) }
    func start(_ runs: [Run]) { runCoordinator.start(runs, host: self) }
    func stop(_ run: UUID, by role: Role) {
        Task { await runCoordinator.halt(run, by: role, note: "", host: self) }
    }
}

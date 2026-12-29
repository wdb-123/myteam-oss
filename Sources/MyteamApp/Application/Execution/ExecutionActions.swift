import MyteamExecution
import Foundation
import MyteamCore

extension AppStore {
    var steps: [Role: [AgentStep]] { runCoordinator.steps }
    var drafts: [Role: String] { runCoordinator.drafts }
    var working: [Role: Engine] { runCoordinator.working }
    var exhausted: [Engine: Date] { runCoordinator.exhausted }
    var squads: [Role: [String]] { runCoordinator.squads }
    var waiting: Set<Role> { runCoordinator.waiting }
    /// Members whose new task waits for the owner to finish talking.
    var holding: Set<Role> { runCoordinator.held }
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
    func start(_ runs: [Run]) {
        runCoordinator.start(runs, host: self)
        guard live else { return }
        // 补充 for a member that is working: fold it into a task that has not started yet, or hand it to a tool that reads input mid-task.
        for role in workspace.employees where workspace.bundle(of: role) != nil {
            if runCoordinator.held.contains(role), let current = workspace.roles[role]?.current {
                _ = try? commit { $0.projects.fold(into: current.id, of: role) }
            }
            runCoordinator.offer(role, host: self)
        }
    }

    /// 插话并改方向: the words (or the waiting 补充) go first, the running task stops, and the member starts again at once.
    func redirect(_ run: UUID, by role: Role, text: String?) {
        guard live, !locked, let current = workspace.roles[role]?.current, current.id == run, !stopping.contains(run) else { return }
        let thread = runCoordinator.session(of: role), engine = working[role]
        do {
            guard try commit({ $0.projects.redirect(current, text: text, thread: thread, engine: engine) }) != nil else {
                warning = "先写下要改的方向，再插话。"
                return
            }
        } catch { warning = error.localizedDescription; return }
        Task { await runCoordinator.redirect(run, by: role, host: self) }
    }

    /// Edit or take back items of a waiting 补充.
    func revise(_ bundle: UUID, of role: Role, texts: [UUID: String]) {
        do { try commit { _ = $0.projects.revise(bundle, of: role, texts: texts) } }
        catch { warning = error.localizedDescription }
    }

    func stop(_ run: UUID, by role: Role) {
        Task { await runCoordinator.halt(run, by: role, note: "", host: self) }
    }
}

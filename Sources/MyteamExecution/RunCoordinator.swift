import Foundation
import Observation
import MyteamCore

/// One per workbench. Tasks retain their host only while running. All member,
/// secretary and helper work draws from the same concurrency budget.
@MainActor @Observable
package final class RunCoordinator {
    private struct Briefing {
        let id: UUID
        let perform: @MainActor (UUID) async -> Void
    }
    private var briefings: [Briefing] = []
    package var secretaryQueue: [UUID] { briefings.map(\.id) }
    @ObservationIgnored package private(set) var secretaryJob: Task<Void, Never>?

    /// The running ID stays at the front until its result has been applied.
    /// A cancelled job releases its slot before the next one starts.
    package func enqueueSecretary(_ id: UUID, perform: @escaping @MainActor (UUID) async -> Void) {
        guard !secretaryQueue.contains(id) else { return }
        briefings.append(Briefing(id: id, perform: perform))
        if secretaryJob == nil { runSecretary() }
    }

    private func runSecretary() {
        guard let job = briefings.first else { return }
        secretaryJob = Task {
            await job.perform(job.id)
            secretarySteps = []
            briefings.removeFirst()
            secretaryJob = nil
            runSecretary()
        }
    }

    package private(set) var secretarySteps: [AgentStep] = []

    func secretaryProgress(_ text: String) {
        secretarySteps.append(AgentStep(.say, text))
    }

    func watchSecretary(_ id: UUID) -> @Sendable ([AgentStep]) -> Void {
        { [weak self] found in
            Task { @MainActor in
                guard let self, self.secretaryQueue.first == id else { return }
                // Private replies can contain a structured scheduling proposal.
                // Keep that payload out of the transient progress display.
                let safe = found.filter { step in
                    guard step.kind != .draft else { return false }
                    guard step.kind == .say else { return true }
                    let text = step.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    return !text.hasPrefix("{") && !text.hasPrefix("```") && !text.contains(#""reply""#)
                }
                self.secretarySteps = Array((self.secretarySteps + safe).suffix(200))
            }
        }
    }

    private let runner: any RoleRunner
    @ObservationIgnored private var tasks: [Role: Task<Void, Never>] = [:]
    @ObservationIgnored private var single: [UUID: String] = [:]
    @ObservationIgnored var occupied: Set<Role> = []
    @ObservationIgnored var extra = 0
    package private(set) var stopping: Set<UUID> = []
    package private(set) var waiting: Set<Role> = []
    package private(set) var steps: [Role: [AgentStep]] = [:]
    /// Each running member's reply as it is being written. Read by the phone link only, so no view redraws for it.
    @ObservationIgnored package private(set) var drafts: [Role: String] = [:]
    static let draftLimit = 40_000
    package private(set) var exhausted: [Engine: Date] = [:]
    /// Tools that could not be reached a moment ago. Cleared when one works again.
    package private(set) var unwell: [Engine: Date] = [:]
    static let unwellPause: TimeInterval = 600
    package internal(set) var working: [Role: Engine] = [:]
    package var squads: [Role: [String]] = [:]
    package var syncStatus: [Role: String] = [:]
    /// Replaced by the offline verifier so that it never launches a real CLI.
    @ObservationIgnored package var locate: (Engine) -> URL? = { $0.installed }
    @ObservationIgnored package var signedIn: (Engine) async -> Bool = { await $0.status() == "已登录" }

    package init(runner: any RoleRunner) { self.runner = runner }

    func watch(_ run: Run, host: any ExecutionHost) -> @Sendable ([AgentStep]) -> Void {
        let (role, id) = (run.assignment.role, run.id)
        return { [weak self, weak host] found in
            Task { @MainActor in
                guard let self, host?.workspace.roles[role]?.current?.id == id else { return }
                var draft = self.drafts[role] ?? ""
                var shown = [AgentStep]()
                for step in found {
                    switch step.kind {
                    case .draft:
                        if step.text.isEmpty { draft = "" }
                        else if draft.isEmpty { draft = String(step.text.drop(while: \.isNewline)) }
                        else if draft.utf16.count < Self.draftLimit { draft += step.text }
                    case .say:
                        // The progress line is cut short; the message written so far has the whole answer.
                        let whole = LiveInput.answer(in: draft) != nil ? draft : step.text
                        if let host, let split = LiveInput.answer(in: whole) {
                            host.answerInterjection(split.answer, by: role)
                            if !split.rest.isEmpty { shown.append(AgentStep(.say, String(split.rest.prefix(240)))) }
                        } else { shown.append(step) }
                    default: shown.append(step)
                    }
                }
                if found.contains(where: { $0.kind == .draft }) { self.drafts[role] = draft }
                guard !shown.isEmpty else { return }
                self.steps[role] = Array(((self.steps[role] ?? []) + shown).suffix(200))
            }
        }
    }

    package func updateQuota(_ quota: CodexUsage?) {
        if let windows = quota?.windows, !windows.isEmpty {
            let empty = windows.filter { $0.usedPercent >= 100 }
            if empty.isEmpty { exhausted[.codex] = nil }
            else if isExhausted(.codex), let reset = empty.compactMap(\.resetsAt).max() {
                exhausted[.codex] = Date(timeIntervalSince1970: reset)
            }
        }
    }

    /// Accounts are shared by all members, so one exhausted run spares the others a failed attempt.
    func markExhausted(_ quota: QuotaExhausted) {
        exhausted[quota.engine] = quota.resets ?? Date().addingTimeInterval(1800)
    }

    package func isExhausted(_ engine: Engine) -> Bool { exhausted[engine].map { $0 > Date() } ?? false }

    func markUnwell(_ engine: Engine) { unwell[engine] = Date().addingTimeInterval(Self.unwellPause) }
    func markWell(_ engine: Engine) { if unwell[engine] != nil { unwell[engine] = nil } }
    package func isUnwell(_ engine: Engine) -> Bool { unwell[engine].map { $0 > Date() } ?? false }

    /// First usable tool. Known-empty accounts and tools that just failed are skipped, unless nothing else is left to try.
    func nextEngine(_ lineup: [Engine], tried: Set<Engine>, preferred: Engine, chosen: Bool = false) async -> (Engine, URL)? {
        for skipEmpty in [true, false] {
            for engine in lineup where !tried.contains(engine) && !(skipEmpty && (isExhausted(engine) || isUnwell(engine) && !(chosen && engine == preferred))) {
                guard let tool = locate(engine) else { continue }
                if engine != preferred {
                    guard await signedIn(engine) else { continue }
                }
                return (engine, tool)
            }
        }
        return nil
    }

    /// Each member is a full AI tool that may also compile code. The value is
    /// configurable in UserDefaults under `parallelMemberLimit`.
    static let parallelLimitKey = "parallelMemberLimit"
    package static var parallelLimit: Int {
        let requested = UserDefaults.standard.object(forKey: parallelLimitKey) as? Int
        return ParallelWorkConfiguration.normalized(requested)
    }
    package static func setParallelLimit(_ value: Int) {
        UserDefaults.standard.set(ParallelWorkConfiguration.normalized(value), forKey: parallelLimitKey)
    }

    package func takeSlot(_ role: Role) async throws {
        defer { waiting.remove(role) }
        while occupied.count + extra >= Self.parallelLimit || (role == .secretary && occupied.contains(role)) {
            waiting.insert(role)
            try await Task.sleep(for: .milliseconds(400))
        }
        try Task.checkCancellation()
        occupied.insert(role)
    }

    package func releaseSecretarySlot() { occupied.remove(.secretary) }

    /// The member card's stop. Unlike quitting, the owner meant it, so a daily task is not retried.
    @ObservationIgnored private var ownerStops: Set<Role> = []
    package func cancel(_ role: Role) {
        guard let task = tasks[role] else { return }
        ownerStops.insert(role)
        task.cancel()
    }

    package func cancelAll() async {
        let secretary = secretaryJob
        if briefings.count > 1 { briefings.removeLast(briefings.count - 1) }
        secretary?.cancel()
        let active = Array(tasks.values)
        for task in active { task.cancel() }
        for task in active { await task.value }
        await secretary?.value
    }

    package func halt(_ run: UUID, by role: Role, note: String, host: any ExecutionHost) async {
        guard !stopping.contains(run) else { return }
        switch host.workspace.progress(of: run, by: role) {
        case .queued:
            host.withdraw(run, from: role, reason: "已撤回，还没有开始执行。" + note)
        case .running:
            guard let task = tasks[role] else { return }
            stopping.insert(run)
            single[run] = note
            task.cancel()
            await task.value
            single[run] = nil
            stopping.remove(run)
        case nil: return
        }
    }

    /// Live input of each running member. Claude Code reads it mid-task; for every tool it records the session.
    @ObservationIgnored package private(set) var inputs: [Role: LiveInput] = [:]
    /// Members whose new task waits a moment because the owner is still typing to them.
    package private(set) var held: Set<Role> = []
    /// The longest a new task waits for the owner to finish talking.
    package static let holdLimit: TimeInterval = 15

    /// Offers the member's waiting 补充 to its running task. Nothing happens when the tool does not read input.
    package func offer(_ role: Role, host: any ExecutionHost) {
        guard let live = inputs[role], live.isOpen, let bundle = host.workspace.bundle(of: role),
              bundle.assignment.redirected == nil, let items = bundle.assignment.followups, !items.isEmpty else { return }
        live.offer(items.map { (id: $0.id, text: $0.text) })
    }

    /// 插话并改方向: stops the running task the way 停止 does; the caller has already put the 补充 first in line.
    package func redirect(_ run: UUID, by role: Role, host: any ExecutionHost) async {
        await halt(run, by: role, note: "老板插话改方向，已带着补充重新开始。", host: host)
    }

    /// The session the running tool reported, so a restart can continue it.
    package func session(of role: Role) -> UUID? { inputs[role]?.thread }

    package func start(_ runs: [Run], host: any ExecutionHost) {
        for run in runs {
            let role = run.assignment.role
            let linked = host.workspace.roles[role]?.linkedSource != nil
            tasks[role] = Task { @MainActor in
                var run = run
                var started = Date()
                var seated = false
                let execution = MemberExecution(host: host, coordinator: self)
                let result: RunResult
                do {
                    try Task.checkCancellation()
                    if host.live {
                        // Several quick messages make one task: wait a moment after the owner sends, and while they keep typing.
                        let since = Date()
                        while host.holdsLaunch(run), Date().timeIntervalSince(since) < Self.holdLimit {
                            held.insert(role)
                            try? await Task.sleep(for: .milliseconds(200))
                            if Task.isCancelled { break }
                        }
                        held.remove(role)
                        try Task.checkCancellation()
                        if let current = host.workspace.roles[role]?.current, current.id == run.id { run = current }
                        let id = run.id
                        inputs[role] = LiveInput(opened: { [weak self, weak host] in
                            Task { @MainActor in
                                guard let self, let host, host.workspace.roles[role]?.current?.id == id else { return }
                                self.offer(role, host: host)
                            }
                        }, confirmed: { [weak host] ids in
                            Task { @MainActor in
                                guard let host, let current = host.workspace.roles[role]?.current, current.id == id else { return }
                                host.absorb(ids, into: current)
                            }
                        })
                        try await takeSlot(role)
                        seated = true
                        started = Date()
                        let meter = host.meter(role, message: run.id, activity: run.assignment.branch == nil ? "员工任务" : "对话分支")
                        let answer = try await TokenCapture.$current.withValue(meter) {
                            try await execution.execute(run, as: role, started: started)
                        }
                        try Task.checkCancellation()
                        result = .reply(answer)
                    } else {
                        let text = try await runner.run(run)
                        try Task.checkCancellation()
                        result = .simulation(text)
                    }
                    if linked { syncStatus[role] = "发送时同步" }
                } catch {
                    if linked { syncStatus[role] = "下次重试同步" }
                    result = .failure(message: error.localizedDescription, cancelled: Task.isCancelled,
                                      stopNote: single[run.id], engine: working[role] ?? run.assignment.modelChoice?.engine,
                                      files: execution.lastFiles, byOwner: ownerStops.contains(role))
                }
                // Release before completion: the next queued run may start synchronously.
                tasks[role] = nil
                inputs[role]?.close()
                inputs[role] = nil
                held.remove(role)
                ownerStops.remove(role)
                if seated { occupied.remove(role) }
                working[role] = nil
                steps[role] = nil
                drafts[role] = nil
                host.complete(run, started: started, result: result)
            }
        }
    }
}

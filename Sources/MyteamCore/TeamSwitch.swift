import Foundation

/// A member's tool setup before a team-wide switch, so the switch can be undone.
public struct EngineAssignment: Equatable, Sendable {
    let engine: Engine
    let modelID: String?
    let directory: String?
    let access: EmployeeAccess
    let backups: [BackupEngine]
    /// The project right after the switch. Changed since then means the user rebound the member.
    let switchedDirectory: String?

    /// Several switches undo at once back to the oldest setup, unless the member was rebound in between.
    public static func combine(_ older: [String: EngineAssignment]?, _ newer: [String: EngineAssignment]) -> [String: EngineAssignment] {
        (older ?? [:]).merging(newer) { old, new in
            guard old.switchedDirectory == new.directory else { return new }
            return EngineAssignment(engine: old.engine, modelID: old.modelID, directory: old.directory, access: old.access,
                                    backups: old.backups, switchedDirectory: new.switchedDirectory)
        }
    }
}

public struct TeamSwitch: Sendable {
    public internal(set) var switched: [Role] = []
    /// Still running a task, left as they are.
    public internal(set) var busy: [Role] = []
    /// What every switched member had before, keyed by member ID.
    public internal(set) var previous: [String: EngineAssignment] = [:]
}

struct PendingSwitch: Codable, Sendable {
    let choice: ModelChoice
    let directory: String?
}

extension RoleState {
    mutating func applyPendingSwitch() {
        guard let change = pendingSwitch else { return }
        pendingSwitch = nil
        changeTool(to: change.choice.engine, directory: change.directory)
        preferredModelID = change.choice.id
        backups.removeAll { $0.engine == change.choice.engine }
        history.append("全员切换：\(change.choice.label)")
    }
}

extension Workspace {
    /// An employee default must not pin the task to the primary tool or leak IDs to a stand-in.
    public func modelID(for task: Assignment, on engine: Engine) -> String? {
        if let choice = task.modelChoice { return choice.engine == engine ? choice.id : nil }
        guard let member = roles[task.role], member.engine == engine else { return nil }
        return member.preferredModelID
    }

    public mutating func switchTeam(to engine: Engine, chatDirectory: String? = nil,
                                    modelID: String? = nil, deferBusy: Bool = false) -> TeamSwitch {
        var result = TeamSwitch()
        guard live else { return result }
        let choice = ModelChoice(engine: engine, id: modelID)
        for role in active where role != .secretary {
            guard var state = roles[role], state.nextModel != choice else { continue }
            if state.current != nil {
                result.busy.append(role)
                if !deferBusy { continue }
            }
            let directory = engine == .claude ? state.directory ?? chatDirectory : state.directory
            guard engine != .claude || directory != nil else { continue }
            result.previous[role.id] = EngineAssignment(engine: state.engine, modelID: state.preferredModelID,
                directory: state.directory, access: state.access, backups: state.backups, switchedDirectory: directory)
            state.pendingSwitch = choice == ModelChoice(engine: state.engine, id: state.preferredModelID)
                ? nil : PendingSwitch(choice: choice, directory: directory)
            if state.current == nil {
                state.applyPendingSwitch()
                result.switched.append(role)
            }
            roles[role] = state
        }
        return result
    }

    /// One line-up for the whole team: `main` is everyone's tool and memory centre, the others take over
    /// in order when it has no quota left. Write access stays as it is. Busy members are skipped.
    public mutating func setTeamLineup(main: Engine, standIns: [Engine]) -> TeamSwitch {
        var result = TeamSwitch()
        guard live, main != .claude else { return result }
        var order: [BackupEngine] = []
        for engine in standIns where engine != main && !order.contains(where: { $0.engine == engine }) {
            order.append(BackupEngine(engine: engine, write: true))
        }
        for role in active where role != .secretary {
            guard let state = roles[role], state.engine != main || state.backups != order else { continue }
            guard state.current == nil else { result.busy.append(role); continue }
            result.previous[role.id] = EngineAssignment(engine: state.engine, modelID: state.preferredModelID, directory: state.directory, access: state.access,
                                                        backups: state.backups, switchedDirectory: state.directory)
            var next = state
            next.changeTool(to: main, directory: state.directory)
            next.backups = order
            next.history.append("全员阵容：\(([main] + order.map(\.engine)).map(\.rawValue).joined(separator: " → "))")
            roles[role] = next
            result.switched.append(role)
        }
        return result
    }

    /// Lets every idle on-duty member write in the project it is bound to. Returns who changed.
    public mutating func grantTeamWrite() -> [Role] {
        guard live else { return [] }
        var changed: [Role] = []
        for role in active where role != .secretary {
            guard var state = roles[role], state.current == nil, state.grantWrite() else { continue }
            roles[role] = state
            changed.append(role)
        }
        return changed
    }

    /// Puts back the tools, backups and write access recorded by `switchTeam`. Busy members are skipped
    /// and returned in `previous`, so they can be restored later.
    public mutating func restoreTeam(_ previous: [String: EngineAssignment]) -> TeamSwitch {
        var result = TeamSwitch()
        guard live else { return result }
        for role in employees {
            guard let old = previous[role.id], let state = roles[role] else { continue }
            if state.current != nil {
                roles[role]?.pendingSwitch = nil
                if state.engine == old.engine && state.preferredModelID == old.modelID && state.directory == old.directory {
                    result.switched.append(role)
                } else {
                    result.busy.append(role)
                    result.previous[role.id] = old
                }
                continue
            }
            var next = state
            next.restore(old)
            next.history.append("恢复切换前：\(old.engine.rawValue)")
            roles[role] = next
            result.switched.append(role)
        }
        return result
    }
}

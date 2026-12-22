import Foundation

/// A member's tool setup before a team-wide switch, so the switch can be undone.
public struct EngineAssignment: Equatable, Sendable {
    let engine: Engine
    let directory: String?
    let access: EmployeeAccess
    let backups: [BackupEngine]
    /// The project right after the switch. Changed since then means the user rebound the member.
    let switchedDirectory: String?

    /// Several switches undo at once back to the oldest setup, unless the member was rebound in between.
    public static func combine(_ older: [String: EngineAssignment]?, _ newer: [String: EngineAssignment]) -> [String: EngineAssignment] {
        (older ?? [:]).merging(newer) { old, new in
            guard old.switchedDirectory == new.directory else { return new }
            return EngineAssignment(engine: old.engine, directory: old.directory, access: old.access,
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

extension Workspace {
    /// Moves every on-duty member to one tool with its default model. Busy members are skipped.
    /// Each keeps the conversation of its old tool parked, as a single switch does.
    public mutating func switchTeam(to engine: Engine, chatDirectory: String? = nil) -> TeamSwitch {
        var result = TeamSwitch()
        guard live else { return result }
        for role in active where role != .secretary {
            guard let state = roles[role], state.engine != engine else { continue }
            guard state.current == nil else { result.busy.append(role); continue }
            let directory = engine == .claude ? state.directory ?? chatDirectory : state.directory
            guard engine != .claude || directory != nil else { continue }
            result.previous[role.id] = EngineAssignment(engine: state.engine, directory: state.directory, access: state.access,
                                                        backups: state.backups, switchedDirectory: directory)
            var next = state
            next.move(to: engine, directory: directory)
            next.backups.removeAll { $0.engine == engine }
            next.history.append("全员切换：\(engine.rawValue) · " + (next.thread != nil ? "继续原会话" : "下次将新建会话"))
            roles[role] = next
            result.switched.append(role)
        }
        return result
    }

    /// Puts back the tools, backups and write access recorded by `switchTeam`. Busy members are skipped
    /// and returned in `previous`, so they can be restored later.
    public mutating func restoreTeam(_ previous: [String: EngineAssignment]) -> TeamSwitch {
        var result = TeamSwitch()
        guard live else { return result }
        for role in employees {
            guard let old = previous[role.id], let state = roles[role] else { continue }
            guard state.current == nil else { result.busy.append(role); result.previous[role.id] = old; continue }
            var next = state
            let sameProject = state.directory == old.switchedDirectory
            next.move(to: old.engine, directory: sameProject ? old.directory : state.directory)
            next.backups = sameProject ? old.backups : old.backups.map { BackupEngine(engine: $0.engine) }
            // The user granted this access to this tool and project before the switch.
            if sameProject { next.access = old.access }
            next.history.append("恢复切换前：\(old.engine.rawValue)")
            roles[role] = next
            result.switched.append(role)
        }
        return result
    }
}

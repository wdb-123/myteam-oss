import Foundation

// The one home of the seat and write-access rules.
//
// A member's project determines access across preferred tools, temporary
// choices and stand-ins. Re-evaluate it on restore as old snapshots can carry
// legacy read-only defaults. Cage checks the actual share before launching.
extension RoleState {
    /// The same member working with another tool. The preferred tool and access stay as configured.
    public func seat(on engine: Engine) -> RoleState {
        guard engine != self.engine else { return self }
        var copy = self
        copy.changeTool(to: engine, directory: directory)
        return copy
    }

    /// The same member with the tool picked in chat, with the member's own access.
    public func chatSeat(_ choice: ModelChoice?) -> RoleState {
        guard let choice, choice.engine != engine else { return self }
        return seat(on: choice.engine)
    }

    /// Every configured stand-in may take over any task, with the member's own access.
    func allows(_ backup: BackupEngine, readOnlyTask: Bool) -> Bool { true }

    /// Another tool, maybe another project. The grant follows the member only when the project stays.
    mutating func changeTool(to engine: Engine, directory: String?) {
        move(to: engine, directory: directory)
    }

    /// Bound to another project. The stand-ins come along.
    mutating func rebind(to directory: String?) {
        move(to: engine, directory: directory)
    }

    /// Puts back the setup recorded before a team switch. The recorded grant and consents only
    /// return if the member is still in the project the switch left it in.
    mutating func restore(_ old: EngineAssignment) {
        let sameProject = directory == old.switchedDirectory
        move(to: old.engine, directory: sameProject ? old.directory : directory)
        preferredModelID = old.modelID
        pendingSwitch = nil
        backups = sameProject ? old.backups : old.backups.map { BackupEngine(engine: $0.engine) }
        access = EmployeeAccess.byDefault(engine, in: directory)
    }

    /// Lets the member write in the project it is bound to. False if it already may, or the folder cannot be granted.
    mutating func grantWrite() -> Bool {
        guard access == .readOnly, EmployeeAccess.byDefault(engine, in: directory) == .workspaceWrite else { return false }
        access = .workspaceWrite
        history.append("执行权限：\(EmployeeAccess.workspaceWrite.label) · \(directory ?? "")")
        return true
    }

    /// Leave the current conversation intact and pick up the one last used with that tool and project.
    /// Ends writable wherever the folder can be granted.
    mutating func move(to engine: Engine, directory: String?) {
        guard engine != self.engine || directory != self.directory else { return }
        var list = sessions
        if let old = self.directory {
            list.removeAll { $0.engine == self.engine && $0.directory == old }
            if thread != nil || linkedSource != nil {
                list.append(ParkedSession(engine: self.engine, directory: old, thread: thread, source: linkedSource,
                                          syncedTurn: syncedTurn, readMemory: readMemory, owedMemory: owedMemory))
            }
        }
        let found = list.firstIndex { $0.engine == engine && $0.directory == directory }.map { list.remove(at: $0) }
        sessions = list
        if self.engine != engine { preferredModelID = nil }
        self.engine = engine
        self.directory = directory
        access = EmployeeAccess.byDefault(engine, in: directory)
        thread = found?.thread
        linkedSource = found?.source
        // Last: changing either ID clears the checkpoints.
        syncedTurn = found?.syncedTurn
        readMemory = found?.readMemory
        owedMemory = found?.owedMemory
    }
}

import Foundation
import MyteamChat
import MyteamCore

extension AppStore {
    /// What this task needs against the tool and mode it will run with, and the machines it talks about.
    func preflight(for task: Assignment) -> (check: TaskPreflight, brief: DeviceBrief)? {
        guard let seat = chatState(for: task) else { return nil }
        let quick = workspace.preflight(task, seat: seat, credentials: [])
        // The vault is read only when the task names a machine.
        let full = quick.1.isEmpty ? quick : workspace.preflight(task, seat: seat, credentials: vaultEntries)
        return (full.0, full.1)
    }

    /// Tasks that wait for the one prompt before they start.
    func preflightPrompts(_ plan: Plan) -> [(role: Role, text: String)] {
        plan.assignments.compactMap { task in preflight(for: task)?.check.prompt.map { (task.role, $0) } }
    }

    /// "允许并开始": the project write grant for the members that need it, then the task goes out as planned.
    func allowAndStart(_ proposed: Plan) {
        guard canEditTeam, proposed.id == plan?.id, proposed.assignments == plan?.assignments else { return }
        let roles = proposed.assignments.filter { preflight(for: $0)?.check.grantCloses == true }.map(\.role)
        var granted: [Role] = []
        do {
            try commit { state in
                for role in roles where state.projects.grantWrite(for: role) { granted.append(role) }
            }
        } catch { warning = error.localizedDescription; return }
        confirm(proposed)
        if !granted.isEmpty {
            let cursor = granted.contains { workspace.roles[$0]?.engine == .cursor }
            warning = "已允许 \(granted.map(\.title).joined(separator: "、")) 在本项目读写" + (cursor ? "，Cursor 改用 Agent 模式" : "") + "，任务已开始。"
        }
    }

    /// The device brief and the preflight note, added to the task's background when it runs.
    func preflightBackground(for role: Role, task: Assignment) -> String {
        guard role != .secretary, let seat = workspace.roles[role]?.chatSeat(task.modelChoice) else { return "" }
        let quick = workspace.preflight(task, seat: seat, credentials: [])
        let (check, brief) = quick.1.isEmpty ? quick : workspace.preflight(task, seat: seat, credentials: vaultEntries)
        let shell = seat.engine == .cursor && seat.access == .workspaceWrite
        let deviceCheck = role.department == .engineering && task.readOnly != true && task.branch == nil
        // Daily tasks keep their own read-only policy and stop reasons.
        return brief.text(shell: shell, deviceCheck: deviceCheck, macSSH: workspace.usesMacSSH(task, seat: seat)) + (task.readOnly == true ? "" : check.note)
    }

    /// The owner answered which login a machine uses: written on its card, so it is never asked again.
    func rememberLogin(_ decision: Decision, answer: String) {
        guard usesLocalFile, live, let place = LoginMemory.place(asking: decision.question),
              let user = LoginMemory.user(from: answer) else { return }
        let folder = workspace.deviceFolder ?? URL(fileURLWithPath: decision.project)
        guard EmployeeAccess.canGrant(in: folder.path) else { return }
        try? LoginMemory.remember(user: user, place: place, in: folder)
    }

    /// The approved check worked: this login is picked first next time.
    func rememberDeviceSuccess(_ request: DeviceRequest, project: String) {
        guard usesLocalFile, live else { return }
        let folder = workspace.deviceFolder ?? URL(fileURLWithPath: project)
        guard EmployeeAccess.canGrant(in: folder.path) else { return }
        try? LoginMemory.succeeded(request, in: folder)
    }
}

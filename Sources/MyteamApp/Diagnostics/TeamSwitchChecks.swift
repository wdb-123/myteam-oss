import Foundation
import MyteamCore

extension LaunchMyteam {
    /// The AI status panel's team-wide switch: login guard, the switch itself and its undo. No CLI runs.
    @MainActor static func verifyTeamSwitch(_ dir: URL) async {
        let file = dir.appendingPathComponent("team-switch.sqlite3")
        let store = DemoStore(storage: file)
        store.status = [.codex: "已登录", .cursor: "未登录"]
        func add(_ name: String) -> Role {
            var form = EmployeeForm()
            form.name = name; form.job = "负责" + name; form.directory = dir.path; form.engine = .codex
            return try! store.saveEmployee(form)
        }
        let team = [add("全员-甲"), add("全员-乙")]
        func engines() -> [Engine?] { team.map { store.workspace.roles[$0]?.engine } }

        precondition(store.teamSwitchRefusal(.cursor) == AIHealth.signedOut.label)
        precondition(store.switchTeam(to: .cursor).hasPrefix("没有切换") && engines() == [.codex, .codex], "a signed-out tool is refused")
        precondition(store.employees.lastTeamSwitch == nil && store.teamSwitchRefusal(.codex) == "已全员在用")
        store.status[.cursor] = "已登录"
        precondition(store.teamSwitchRefusal(.cursor) == nil)
        precondition(store.switchTeam(to: .cursor).contains("2 位") && engines() == [.cursor, .cursor])
        precondition(store.employees.lastTeamSwitch?.count == 2)
        await store.waitForSaves()
        let reopened = DemoStore(storage: file)
        precondition(team.map { reopened.workspace.roles[$0]?.engine } == [.cursor, .cursor], "the switch is saved")
        precondition(reopened.employees.lastTeamSwitch == nil, "undo lasts until the app quits")
        await reopened.shutdown()

        precondition(store.restoreTeam().contains("2 位") && engines() == [.codex, .codex])
        precondition(store.employees.lastTeamSwitch == nil && store.restoreTeam() == "没有可恢复的切换。")
        await store.shutdown()
        print("PASS: team-wide tool switch refuses signed-out tools, saves the switch, restores until quit")
    }
}

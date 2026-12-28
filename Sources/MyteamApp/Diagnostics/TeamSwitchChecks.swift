import Foundation
import MyteamCore

extension LaunchMyteam {
    /// The AI status panel's team-wide switch: login guard, the switch itself and its undo. No CLI runs.
    @MainActor static func verifyTeamSwitch(_ dir: URL) async {
        let file = dir.appendingPathComponent("team-switch.sqlite3")
        let store = AppStore(storage: file)
        store.status = [.codex: "已登录", .cursor: "未登录"]
        func add(_ name: String) -> Role {
            var form = EmployeeForm()
            form.name = name; form.job = "负责" + name; form.directory = dir.resolvingSymlinksInPath().path; form.engine = .codex
            return try! store.saveEmployee(form)
        }
        let team = [add("全员-甲"), add("全员-乙")]
        func engines() -> [Engine?] { team.map { store.workspace.roles[$0]?.engine } }

        precondition(store.employees.readOnlyTeam.isEmpty && store.employees.grantTeamWrite().contains("没有需要"), "members read and write in their project by default")
        func writable() -> [Bool] { team.map { store.workspace.roles[$0]?.access == .workspaceWrite } }
        precondition(writable() == [true, true] && store.employees.readOnlyTeam.isEmpty)
        precondition(store.employees.teamSwitchRefusal(.cursor) == AIHealth.signedOut.label)
        precondition(store.employees.switchTeam(to: .cursor).hasPrefix("没有切换") && engines() == [.codex, .codex], "a signed-out tool is refused")
        precondition(store.employees.lastTeamSwitch == nil && store.employees.teamSwitchRefusal(.codex) == "已全员在用")
        store.status[.cursor] = "已登录"
        precondition(store.employees.teamSwitchRefusal(.cursor) == nil)
        precondition(store.employees.switchTeam(to: .cursor).contains("2 位") && engines() == [.cursor, .cursor])
        precondition(store.employees.lastTeamSwitch?.count == 2)
        precondition(writable() == [true, true], "write access follows a switch within the same project")
        await store.waitForSaves()
        // AppStore.shutdown saves. Reopen copies so a test reader never advances the writer's revision.
        func reopen() -> AppStore {
            let db = try! TeamDatabase(url: file)
            _ = try! db.load()
            let copy = dir.appendingPathComponent(UUID().uuidString + ".sqlite3")
            try! db.backup(to: copy)
            return AppStore(storage: copy)
        }
        let reopened = reopen()
        precondition(team.map { reopened.workspace.roles[$0]?.engine } == [.cursor, .cursor], "the switch is saved")
        precondition(reopened.employees.lastTeamSwitch == nil, "undo lasts until the app quits")
        precondition(team.map { reopened.workspace.roles[$0]?.access == .workspaceWrite } == [true, true], "write access survives a restart after the switch")
        await reopened.shutdown()
        precondition(store.employees.restoreTeam().contains("2 位") && engines() == [.codex, .codex])
        precondition(store.employees.lastTeamSwitch == nil && store.employees.restoreTeam() == "没有可恢复的切换。")
        var mobile = RemotePacket("switchTeam", id: UUID().uuidString)
        mobile.teamModel = store.teamModel
        mobile.engine = Engine.cursor.rawValue
        mobile.modelID = "not-in-catalog"
        let refused = try? await store.switchFromPhone(mobile)
        precondition(refused == nil && engines() == [.codex, .codex])
        mobile.modelID = nil
        let response = try! await store.switchFromPhone(mobile)
        precondition(response.teamModel == store.teamModel && store.teamModel.count == 2 && engines() == [.cursor, .cursor])
        let stale = try? await store.switchFromPhone(mobile)
        precondition(stale == nil)
        _ = store.employees.switchTeam(to: .cursor, modelID: "fixture")
        precondition(store.teamModel.modelID == "fixture")
        await store.waitForSaves()
        let saved = reopen()
        precondition(saved.teamModel == store.teamModel && team.allSatisfy { saved.workspace.roles[$0]?.preferredModelID == "fixture" })
        await saved.shutdown()
        _ = store.employees.restoreTeam()
        precondition(store.teamModel.engine == Engine.codex.rawValue && store.teamModel.modelID == nil)
        // Codex 用完时常见的走法：全员换到 Claude Code，再换到 Cursor。写权限要一路跟着。
        store.status[.claude] = "已登录"
        if store.employees.teamSwitchRefusal(.claude) == nil {
            _ = store.employees.switchTeam(to: .claude)
            _ = store.employees.switchTeam(to: .cursor)
            precondition(engines() == [.cursor, .cursor])
            precondition(writable() == [true, true], "write access follows Codex → Claude Code → Cursor")
            await store.waitForSaves()
            let again = reopen()
            precondition(team.map { again.workspace.roles[$0]?.access == .workspaceWrite } == [true, true], "and survives a restart")
            await again.shutdown()
        }

        await store.shutdown()
        print("PASS: team-wide tool switch refuses signed-out tools, keeps write access, saves the switch, restores until quit")
    }
}

import MyteamCore
import SwiftUI

extension LaunchMyteam {
    /// Synthetic responses only. Never open Cage, use a real profile or run an OAuth flow in regression tests.
    @MainActor static func verifyCage() {
        typealias Cage = CageRuntime
        func wrap(_ data: [String: Any], protocolVersion: Int = 1) -> Data {
            try! JSONSerialization.data(withJSONObject: ["protocol": protocolVersion, "version": "0.2.7",
                                                       "status": "completed", "data": data])
        }
        let capabilities = wrap(["commands": ["doctor"],
                                 "operations": ["status", "account.status", "environment.start"].map { ["name": $0] }])
        let basic = ["config_valid", "host_virtualization_ready"]
        let unlocked = basic + ["account_unlocked"]
        let prepared = unlocked + ["proxy_running"]
        let ready = prepared + ["environment_ready"]
        func state(_ good: [String], _ failures: [String] = [], _ changes: [String: Any] = [:]) -> Cage.State {
            var environment: [String: Any] = ["local_vm_storage": true, "storage_missing": false,
                "vm_running": true, "ready": true, "network_open": true, "network_paused": false,
                "safety": ["gate": ["mode": "open"]]]
            environment.merge(changes) { _, value in value }
            let checks = good.map { ["code": $0, "status": "ok"] } + failures.map { ["code": $0, "status": "blocked"] }
            return try! Cage.interpret(capabilities: capabilities, doctor: wrap(["checks": checks, "environment": environment]))
        }
        let incompatible = wrap(["checks": []], protocolVersion: 2)
        precondition((try? Cage.interpret(capabilities: capabilities, doctor: incompatible)) == nil)
        precondition(state(basic, ["account_missing"]).step == .configure)
        precondition(state(basic, ["service_unavailable"]).step == .open)
        precondition(state(basic, ["account_locked"]).step == .unlock)
        precondition(state(unlocked, ["proxy_stopped"]).step == .network)
        precondition(state(ready, [], ["network_paused": true]).step == .network)
        precondition(state(ready, ["unknown_check"]).step == .blocked)
        precondition(state(ready, ["private_file_permissions"]).step == .blocked)
        precondition(state(ready, ["job_running"]).step == .waiting)
        let cold = state(prepared, ["environment_not_ready"], ["vm_running": false, "ready": false])
        precondition(cold.step == .start && !cold.guest && !cold.online)
        precondition(Cage.initialization(wrap(["required": true, "prepared": false]), state: cold).step == .configure)
        precondition(Cage.initialization(wrap(["required": false, "prepared": true]), state: cold).step == .start)
        precondition(Cage.initialization(Data(), state: cold).step == .blocked)
        precondition(!Engine.localCases.contains(.claude))
        precondition(!ToolSetup().isConnected(.claude) && !ToolSetup().isAllowed(.claude))
        precondition(Set(Cage.environment.keys).isDisjoint(with: ["ANTHROPIC_API_KEY", "CLAUDE_CONFIG_DIR", "SSH_AUTH_SOCK", "HTTPS_PROXY"]))
        let verified = state(ready)
        precondition(verified.step == .verify)
        let positive = Data(#"{"loggedIn":true,"email":"private@example.com"}"#.utf8)
        let connected = Cage.authorization(positive, exit: 0, state: verified)
        precondition(connected.step == .connected && !connected.message.contains("private"))
        precondition(Cage.authorization(positive, exit: 1, state: verified).step != .connected)
        precondition(Cage.authorization(Data(), exit: 0, state: verified).step != .connected)
        let login = Cage.authorization(Data(#"{"loggedIn":false}"#.utf8), exit: 1, state: verified)
        precondition(login.step == .login)
        let unsafe: [[String: Any]] = [["local_vm_storage": false], ["storage_missing": true], ["network_open": false],
                                      ["safety": [:]], ["safety": ["gate": ["mode": "closed"]]]]
        for changes in unsafe {
            let blocked = state(ready, [], changes)
            precondition(Cage.authorization(positive, exit: 0, state: blocked).step == .blocked)
        }
        precondition(Cage.Command.auth.args == ["claude", "auth", "status"])
        precondition(Cage.Command.login.args == ["login"] && Cage.Command.start.args == ["start"])
        for snapshot in [Cage.State.missing, cold, login, connected] {
            let view = NSHostingView(rootView: CageWorkspace(initialState: snapshot).frame(width: 490))
            let size = view.fittingSize
            precondition(size.width == 490 && size.height > 100 && size.height < 600)
        }
        print("PASS: Cage local VM, network, startup and Claude authorization checks")
    }
}

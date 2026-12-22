import MyteamDevices
import Foundation
import MyteamCore

extension DemoStore {
    func loadDevices() async {
        guard usesLocalFile else { return }
        let directory = workspace.deviceKeeper.flatMap { workspace.roles[$0]?.directory }
        await devices.refresh(project: directory, real: live)
    }

    func showDevices() { infoTab = "devices"; navigate(to: .memory) }
}

import SwiftUI

struct ComputersPlugin: WorkspacePlugin {
    static let id = "computers"
    let manifest = PluginManifest(builtIn: id, permissions: ["screen", "input", "network"], provides: ["设备管理页面（远程电脑、设备运维）", "员工的工作桌面按钮", "/desktop 命令"],
        keeps: "已保存的电脑、设备卡和密码都保留。员工请求的单次设备检查仍需你逐次批准。", symbol: "desktopcomputer")
    let commands: Set<String> = ["desktop"]
    let pages = [PluginPage(page: .desktops, title: "设备管理", symbol: "desktopcomputer", wide: false, leavesComposer: true) { $0.openDesktop() }]

    func body(_ context: PluginContext) -> AnyView { AnyView(ComputersPage(context: context)) }
    func stop(_ store: AppStore) { store.closeRemoteDesktop() }
}

private struct ComputersPage: View {
    let context: PluginContext

    var body: some View {
        let store = context.store, desktop = context.desktop
        if context.active == .desktops {
            VStack(spacing: 0) {
                if !desktop.active {
                    Picker("设备管理", selection: Binding(get: { store.navigation.showingDevices }, set: { store.navigation.showingDevices = $0 })) {
                        Text("远程电脑").tag(false)
                        Text("设备运维").tag(true)
                    }.labelsHidden().pickerStyle(.segmented).fixedSize().padding(.top, 10).padding(.bottom, 4)
                }
                if store.navigation.showingDevices && !desktop.active {
                    DeviceBoard(store: store).padding(16)
                } else {
                    DesktopPanel(store: store)
                }
                if !desktop.active, let member = store.desktopMember, member == store.groupFilter {
                    Divider()
                    Scope { context.recipient() }
                }
            }
        }
    }
}

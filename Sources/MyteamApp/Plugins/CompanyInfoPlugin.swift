import SwiftUI

struct CompanyInfoPlugin: WorkspacePlugin {
    static let id = "company-info"
    let manifest = PluginManifest(builtIn: id, permissions: ["files"], provides: ["公司信息页面"],
        keeps: "共享记忆和权限照常生效，员工仍按原来的权限读取，只是没有管理页面。", symbol: "building.2")
    let pages = [PluginPage(page: .memory, title: "公司信息", symbol: "building.2", place: .more) { $0.navigate(to: .memory) }]

    func body(_ context: PluginContext) -> AnyView {
        let active = context.active == .memory
        return AnyView(RetainedPage(active: active) { MemoryPanel(store: context.store, visible: active).padding(16) })
    }
}

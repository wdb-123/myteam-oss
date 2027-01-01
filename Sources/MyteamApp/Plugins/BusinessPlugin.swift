import SwiftUI

struct BusinessPlugin: WorkspacePlugin {
    static let id = "business"
    let manifest = PluginManifest(builtIn: id, permissions: ["network", "files"], provides: ["客户、运营中心和宣发中心页面", "每天自动搜索线索"],
        keeps: "客户、账目和宣发作品都保留。员工仍可按权限读取已有记录。", symbol: "chart.bar")
    let pages = [
        PluginPage(page: .customers, title: "客户", symbol: "person.2", place: .more) { $0.navigate(to: .customers) },
        PluginPage(page: .books, title: "运营中心", symbol: "chart.bar", place: .more) { $0.navigate(to: .books) },
        PluginPage(page: .studio, title: "宣发中心", symbol: "megaphone", place: .more, leavesComposer: true) { $0.openStudio() },
    ]

    func body(_ context: PluginContext) -> AnyView { AnyView(BusinessPages(context: context)) }

    func busy(_ store: AppStore) -> String? {
        store.studioBusy ? "宣发任务正在执行，请在完成后再卸载。" : store.radarSearching ? "线索雷达正在搜索，请稍后再卸载。" : nil
    }
    func tick(_ store: AppStore, now: Date) { store.radarTick(now) }
}

private struct BusinessPages: View {
    let context: PluginContext

    var body: some View {
        let store = context.store, active = context.active
        ZStack {
            RetainedPage(active: active == .studio) {
                MarketingStudio(store: store, target: store.studio)
                    .id(store.studio.id).padding(16).disabled(active != .studio)
            }
            RetainedPage(active: active == .books) {
                @Bindable var model = store
                OperationsPanel(store: store, compose: context.compose, section: $model.operationsSection).padding(16)
            }
            RetainedPage(active: active == .customers) {
                CustomersPanel(store: store).padding(16).disabled(active != .customers)
            }
        }
    }
}

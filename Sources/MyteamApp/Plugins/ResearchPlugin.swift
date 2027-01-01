import SwiftUI

struct ResearchPlugin: WorkspacePlugin {
    static let id = "research-library"
    let manifest = PluginManifest(builtIn: id, permissions: ["network", "files"], provides: ["文献页面", "对话里的论文按钮", "手机端文献库"],
        keeps: "论文、PDF 和解读都保留。对话里的论文链接改为在浏览器打开。", symbol: "books.vertical")
    let pages = [PluginPage(page: .research, title: "文献", symbol: "books.vertical", wide: true) { $0.showResearch() }]

    func body(_ context: PluginContext) -> AnyView {
        let active = context.active == .research
        return AnyView(RetainedPage(active: active) {
            ResearchPanel(store: context.store, visible: active).disabled(!active)
        })
    }

    func busy(_ store: AppStore) -> String? {
        store.researchFilling || store.paperCatalogBusy ? "文献库正在整理，请稍后再卸载。" : nil
    }
    func stop(_ store: AppStore) { store.requestedPaper = nil }
}

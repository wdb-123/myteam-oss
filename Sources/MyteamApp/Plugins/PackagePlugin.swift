import MyteamPlugins
import SwiftUI

/// An installed package, seen by the workbench as any other plugin.
struct PackagePlugin: WorkspacePlugin {
    let package: PluginPackage
    let views: [PluginView]
    let manifest: PluginManifest
    let pages: [PluginPage]

    init(_ package: PluginPackage, views: [PluginView]) {
        (self.package, self.views) = (package, views)
        manifest = PluginManifest(name: package.name, displayName: package.displayName, version: package.version, description: package.summary,
            permissions: package.permissions.map(\.rawValue), provides: views.map { "「\($0.title)」页面" } + package.skills.map { "/\(package.name):\($0.name)" },
            keeps: "它保存的数据保留，填写的密钥和给过的权限会删除。", symbol: "puzzlepiece.extension", icon: package.iconFile, external: true, package: package)
        pages = views.map { view in
            let key = package.name + "/" + view.id
            return PluginPage(page: .package, title: view.title, symbol: "puzzlepiece.extension", place: .more, package: key) { $0.navigation.openPackage(key) }
        }
    }

    func body(_ context: PluginContext) -> AnyView {
        let store = context.store
        return AnyView(ForEach(Array(zip(views, pages)), id: \.1.id) { view, page in
            let active = store.isOpen(page)
            RetainedPage(active: active) {
                PackagePage(store: store, package: package, view: view, visible: active)
                    .id(store.pluginHost.revisions[package.name])
                    .padding(8).disabled(!active)
            }
        })
    }

    func busy(_ store: AppStore) -> String? {
        store.pluginHost.busy(package.name) ? "「\(package.displayName)」正在执行，请稍后再卸载。" : nil
    }
    func stop(_ store: AppStore) { store.pluginHost.stop(package.name) }
}

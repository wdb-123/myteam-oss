import Foundation
import MyteamCore
import MyteamNavigation
import MyteamPlugins

extension AppStore {
    /// Nothing chosen yet: everything the app showed before plugins existed. The business pages were off unless turned on.
    var installedPlugins: Set<String> {
        settings.installedPlugins ?? Set(PluginCatalog.all.map(\.manifest.id)).subtracting(settings.showedBusinessPages ? [] : [BusinessPlugin.id])
    }
    var plugins: [any WorkspacePlugin] {
        let installed = installedPlugins
        return PluginCatalog.all.filter { installed.contains($0.manifest.id) } + pluginHost.packages.map { PackagePlugin($0, views: pluginHost.views[$0.name] ?? []) }
    }
    /// Skills the user can call now, of built-in and added plugins alike.
    var skillPackages: [PluginPackage] {
        PluginCatalog.all.filter { has($0.manifest.id) }.compactMap(\.manifest.package) + pluginHost.packages
    }
    /// An installed plugin, built in or from a package.
    func plugin(_ id: String) -> (any WorkspacePlugin)? { plugins.first { $0.manifest.id == id } }
    func has(_ plugin: String) -> Bool { installedPlugins.contains(plugin) }
    func isOpen(_ item: PluginPage) -> Bool {
        item.page == activePage && (item.package == nil || item.package == navigation.packagePage)
    }

    /// False, and the market opens at the missing plugin, when the page belongs to one that is not installed.
    func canOpen(_ page: Page) -> Bool {
        guard let owner = PluginCatalog.owner(of: page), !has(owner.manifest.id) else { return true }
        showMarket(owner.manifest.id)
        return false
    }

    func showMarket(_ plugin: String? = nil) {
        settings.marketFocus = plugin
        navigation.select(.plugins)
    }

    func installPlugin(_ id: String) {
        guard PluginCatalog.find(id) != nil else { return }
        settings.installedPlugins = installedPlugins.union([id])
    }

    /// The user agreed to what the review listed. Opens the new page.
    func installReviewed(permissions: [PluginPackage.Permission] = []) {
        do {
            guard let package = try pluginHost.install(permissions: permissions) else { return }
            let from = activePage
            Task {
                await pluginHost.listViews(of: package)
                // Only if the user is still where they agreed.
                if activePage == from { plugin(package.name)?.pages.first?.open(self) }
            }
        } catch { warning = error.localizedDescription }
    }

    /// Takes the feature away and keeps its records: installing it again brings everything back.
    @discardableResult func uninstallPlugin(_ id: String) -> Bool {
        guard let plugin = plugin(id) else { return false }
        if let reason = plugin.busy(self) { warning = reason; return false }
        plugin.stop(self)
        if plugin.pages.contains(where: isOpen) { returnToChat() }
        if plugin is PackagePlugin {
            do { try pluginHost.remove(id) } catch { warning = error.localizedDescription; return false }
            return true
        }
        settings.installedPlugins = installedPlugins.subtracting([id])
        return true
    }
}

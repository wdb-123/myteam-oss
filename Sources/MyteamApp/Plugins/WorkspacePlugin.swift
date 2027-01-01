import MyteamCore
import MyteamNavigation
import MyteamPlugins
import SwiftUI

/// What the market shows, the same for built-in and packaged plugins.
struct PluginManifest: Identifiable, Equatable {
    let name: String
    let displayName: String
    let version: String
    let description: String
    let permissions: [String]
    /// What stops when it is uninstalled, in the user's words.
    let provides: [String]
    /// What keeps working without it.
    let keeps: String
    let symbol: String
    var icon: URL? = nil
    /// Installed from a folder, not part of the app.
    var external = false
    /// The plugin folder behind it, built in or installed.
    var package: PluginPackage? = nil
    var id: String { name }
    var permissionNames: [String] {
        permissions.map { ["files": "本机文件", "commands": "运行命令", "screen": "查看屏幕", "input": "键盘和鼠标", "network": "网络"][$0] ?? $0 }
    }
}

extension PluginManifest {
    /// A built-in plugin is a folder in the public format too, in `Resources/Plugins`. Only its pages are part of the app.
    @MainActor init(builtIn id: String, permissions: [String], provides: [String], keeps: String, symbol: String) {
        let package = try? PluginPackage(folder: AppStore.pluginFolder.appendingPathComponent(id), builtIn: true)
        self.init(name: id, displayName: package?.displayName ?? id, version: package?.version ?? "", description: package?.summary ?? "",
                  permissions: permissions, provides: provides + (package?.skills.map { "/\(id):\($0.name)" } ?? []), keeps: keeps, symbol: symbol, package: package)
    }
}

/// One page a plugin adds to the left rail.
struct PluginPage: Identifiable {
    enum Place { case tab, more }
    let page: Page
    let title: String
    let symbol: String
    var place = Place.tab
    /// Opens over the full window width, without the side rails.
    var wide = false
    /// Stops dictation and leaves the composer first.
    var leavesComposer = false
    /// Set for a page of an installed package: "plugin/view".
    var package: String? = nil
    var open: @MainActor (AppStore) -> Void
    var id: String { package ?? page.rawValue }
}

/// What the workbench lends to a plugin's pages.
struct PluginContext {
    let store: AppStore
    let desktop: DesktopPresentation
    let compose: (String) -> Void
    let recipient: () -> AnyView
    @MainActor var active: Page? { store.activePage }
}

/// A feature that can be taken out. The workbench knows plugins only through this protocol:
/// no page, menu, command or timer of a plugin is named outside its own file.
@MainActor protocol WorkspacePlugin {
    var manifest: PluginManifest { get }
    var pages: [PluginPage] { get }
    /// Slash commands this plugin answers.
    var commands: Set<String> { get }
    @ViewBuilder func body(_ context: PluginContext) -> AnyView
    /// Work in progress that an uninstall would cut off, or nil.
    func busy(_ store: AppStore) -> String?
    /// Close windows and connections. Never delete records here.
    func stop(_ store: AppStore)
    /// The workbench's minute clock. Only installed plugins get it.
    func tick(_ store: AppStore, now: Date)
}

extension WorkspacePlugin {
    var commands: Set<String> { [] }
    func busy(_ store: AppStore) -> String? { nil }
    func stop(_ store: AppStore) {}
    func tick(_ store: AppStore, now: Date) {}
}

@MainActor enum PluginCatalog {
    /// To add a built-in feature, write one plugin file and list it here.
    static let all: [any WorkspacePlugin] = [ResearchPlugin(), CompanyInfoPlugin(), ComputersPlugin(), BusinessPlugin()]

    static func find(_ id: String) -> (any WorkspacePlugin)? { all.first { $0.manifest.id == id } }
    static func owner(of page: Page) -> (any WorkspacePlugin)? { all.first { $0.pages.contains { $0.page == page } } }
}

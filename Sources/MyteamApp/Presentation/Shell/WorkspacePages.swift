import SwiftUI
import MyteamCore

/// Routes determine visibility. Only the page host decides which views stay mounted.
struct WorkspacePages<Recipient: View>: View {
    let store: AppStore
    let desktop: DesktopPresentation
    let compose: (String) -> Void
    @ViewBuilder let recipient: () -> Recipient

    var body: some View {
        let active = store.activePage
        let context = PluginContext(store: store, desktop: desktop, compose: compose) { AnyView(recipient()) }
        ForEach(store.plugins.map(\.manifest.id), id: \.self) { id in
            if let plugin = store.plugin(id) { plugin.body(context) }
        }
        if active == .plugins { PluginMarket(store: store).padding(16) }
        RetainedPage(active: active == .projects) {
            ProjectsPanel(store: store).padding(16).disabled(active != .projects)
        }
        // Retain only the file index. Never hold an opened report, document
        // or appointment on screen after its route is closed.
        let library = store.navigation.showingLibrary
        RetainedPage(active: library) {
            FileBoard(store: store, route: .library(nil))
                .disabled(!library)
        }
        if !library, let route = store.fileBoard {
            FileBoard(store: store, route: route)
        }
    }
}

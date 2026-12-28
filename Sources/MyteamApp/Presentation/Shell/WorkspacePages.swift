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
        if active == .desktops {
            VStack(spacing: 0) {
                if !desktop.active {
                    Picker("电脑", selection: Binding(get: { store.navigation.showingDevices }, set: { store.navigation.showingDevices = $0 })) {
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
                    Scope { recipient() }
                }
            }
        }
        RetainedPage(active: active == .memory) {
            MemoryPanel(store: store, visible: active == .memory).padding(16)
        }
        RetainedPage(active: active == .studio) {
            MarketingStudio(store: store, target: store.studio)
                .id(store.studio.id).padding(16).disabled(active != .studio)
        }
        RetainedPage(active: active == .books) {
            @Bindable var model = store
            OperationsPanel(store: store, compose: compose, section: $model.operationsSection).padding(16)
        }
        RetainedPage(active: active == .projects) {
            ProjectsPanel(store: store).padding(16).disabled(active != .projects)
        }
        RetainedPage(active: active == .research) {
            ResearchPanel(store: store, visible: active == .research).disabled(active != .research)
        }
        RetainedPage(active: active == .customers) {
            CustomersPanel(store: store).padding(16).disabled(active != .customers)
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

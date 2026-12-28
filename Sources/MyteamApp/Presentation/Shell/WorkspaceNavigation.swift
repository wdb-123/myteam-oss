import MyteamCore
import MyteamNavigation
import SwiftUI

struct WorkspaceNavigation: View {
    let store: AppStore
    let leaveComposer: () -> Void

    var body: some View {
        HStack(spacing: 2) {
            tab("工作台", .desk)
            tab("项目", .projects)
            tab("文献", .research)
            tab("公司信息", .memory)
            moreMenu
            if store.classicRails.focused || store.classicRails.rightCollapsed || !store.classicRails.notificationsOpen {
                let events = store.attentionEvents
                if !events.isEmpty {
                    Button { store.revealNotification(events.first?.id) } label: {
                        Label("\(events.count)", systemImage: "bell.badge").foregroundStyle(alertOrange)
                    }.buttonStyle(.plain).padding(.leading, 6).help("查看待处理通知")
                }
            }
        }.fixedSize()
    }

    private func openDesktop() {
        leaveComposer()
        store.openDesktop()
    }

    /// Everything outside assigning work and team memory.
    private var moreMenu: some View {
        let current = store.activePage
        let activeTitle: String? = store.navigation.showingLibrary ? "文件看板" : current == .desktops ? "电脑"
            : current == .customers ? "客户" : current == .books ? "运营中心" : current == .studio ? "宣发" : nil
        return Menu {
            Button { store.openBoard() } label: { Label("文件看板", systemImage: "doc.richtext") }.accessibilityIdentifier("open-file-board")
            Button(action: openDesktop) { Label("电脑", systemImage: "desktopcomputer") }.accessibilityIdentifier("open-desktops")
            Divider()
            Button { store.navigate(to: .customers) } label: { Label("客户", systemImage: "person.2") }
            Button { store.navigate(to: .books) } label: { Label("运营中心", systemImage: "chart.bar") }
            Button { leaveComposer(); store.openStudio() } label: { Label("宣发中心", systemImage: "megaphone") }
        } label: {
            // Sized for the longest title, so the bar does not shift when the menu shows another page.
            HStack(spacing: 4) {
                ZStack {
                    SteadyTitle(title: "文件看板", active: false).hidden()
                    SteadyTitle(title: activeTitle ?? "更多", active: activeTitle != nil)
                }
                Image(systemName: "chevron.down").font(.caption2)
            }
            .foregroundStyle(activeTitle != nil ? Palette.paper : Palette.ink)
            .padding(.horizontal, 10).frame(height: 29)
            .background(activeTitle != nil ? Palette.ink : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .accessibilityLabel("更多，文件看板、电脑、客户、运营中心和宣发中心")
            .help("文件看板、电脑、客户、运营中心和宣发中心")
    }

    private func tab(_ title: String, _ page: Page) -> some View {
        let active = page == store.activePage
        return Button { page == .research ? store.showResearch() : store.navigate(to: page) } label: {
            SteadyTitle(title: title, active: active)
                .foregroundStyle(active ? Palette.paper : Palette.ink)
                .padding(.horizontal, 10).frame(height: 29)
                .background(active ? Palette.ink : .clear, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// Sized for the bold face, so a tab is as wide selected as it is not.
private struct SteadyTitle: View {
    let title: String
    let active: Bool
    var body: some View {
        Text(title).fontWeight(.semibold).hidden()
            .overlay { Text(title).fontWeight(active ? .semibold : .regular).fixedSize() }
    }
}

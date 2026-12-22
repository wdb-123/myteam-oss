import MyteamNavigation
import SwiftUI

struct WorkspaceNavigation: View {
    let store: DemoStore
    let leaveComposer: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            navigation(compact: false)
            navigation(compact: true)
        }
    }

    private func navigation(compact: Bool) -> some View {
        HStack(spacing: 2) {
            tab("工作台", .desk)
            tab("文件看板", nil).accessibilityIdentifier("open-file-board")
            if !compact {
                button("电脑", active: store.activePage == .desktops, action: openDesktop)
                    .help("电脑管理与远程桌面").accessibilityIdentifier("open-desktops")
            }
            tab("项目", .projects)
            businessMenu
            if compact {
                moreMenu
            } else {
                tab("公司信息", .memory)
            }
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

    private var moreMenu: some View {
        let activeTitle: String? = store.activePage == .desktops ? "电脑"
            : store.activePage == .memory ? "公司信息" : nil
        return Menu {
            Button("电脑", action: openDesktop).accessibilityIdentifier("open-desktops")
            Button("公司信息") { store.navigate(to: .memory) }
        } label: {
            menuLabel(activeTitle ?? "更多", active: activeTitle != nil)
        }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .help("电脑和公司信息")
    }

    private var businessMenu: some View {
        let current = store.activePage
        let label = current == .customers ? "业务 · 客户" : current == .books ? "业务 · 经营" : current == .studio ? "业务 · 宣发" : "业务"
        let active = current == .customers || current == .books || current == .studio
        return Menu {
            Button { store.navigate(to: .customers) } label: { Label("客户", systemImage: "person.2") }
            Button { store.navigate(to: .books) } label: { Label("经营", systemImage: "chart.bar") }
            Button { leaveComposer(); store.openStudio() } label: { Label("宣发中心", systemImage: "megaphone") }
        } label: {
            menuLabel(label, active: active)
        }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .accessibilityLabel("业务，客户、经营和宣发中心")
            .help("客户、经营和宣发中心")
    }

    private func menuLabel(_ title: String, active: Bool) -> some View {
        HStack(spacing: 4) {
            Text(title).fontWeight(active ? .semibold : .regular)
            Image(systemName: "chevron.down").font(.caption2)
        }
        .foregroundStyle(active ? Palette.paper : Palette.ink)
        .padding(.horizontal, 10).frame(height: 29)
        .background(active ? Palette.ink : .clear, in: RoundedRectangle(cornerRadius: 7))
        .contentShape(Rectangle())
    }

    private func tab(_ title: String, _ page: Page?) -> some View {
        let active = page == store.activePage
        return button(title, active: active) {
            if let page {
                store.navigate(to: page)
            } else {
                store.openBoard()
            }
        }
    }

    private func button(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).fontWeight(active ? .semibold : .regular)
                .foregroundStyle(active ? Palette.paper : Palette.ink)
                .padding(.horizontal, 10).frame(height: 29)
                .background(active ? Palette.ink : .clear, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
    }
}

import MyteamCore
import MyteamNavigation
import SwiftUI

struct WorkspaceNavigation: View {
    let store: DemoStore
    let leaveComposer: () -> Void

    var body: some View {
        // Which layout fits must not depend on the page. Tabs keep their bold width when not selected, and each
        // layout is measured with its menu titles at their longest. Tighter spacing comes before folding
        // 电脑 and 公司信息 into a menu.
        let rails = store.classicRails
        let waiting = rails.focused || rails.rightCollapsed || !rails.notificationsOpen ? store.attentionEvents : []
        ViewThatFits(in: .horizontal) {
            measured(compact: false, tight: false, waiting)
            measured(compact: false, tight: true, waiting)
            measured(compact: true, tight: true, waiting)
        }
    }

    private func measured(compact: Bool, tight: Bool, _ waiting: [AttentionEvent]) -> some View {
        navigation(compact: compact, tight: tight, waiting, widest: true).hidden().accessibilityHidden(true)
            .overlay(alignment: .leading) { navigation(compact: compact, tight: tight, waiting) }
    }

    private func navigation(compact: Bool, tight: Bool, _ events: [AttentionEvent], widest: Bool = false) -> some View {
        let pad: CGFloat = tight ? 6 : 10
        return HStack(spacing: 2) {
            tab("工作台", .desk, pad)
            tab("文件看板", nil, pad).accessibilityIdentifier("open-file-board")
            if !compact {
                button("电脑", active: store.activePage == .desktops, pad, action: openDesktop)
                    .help("电脑管理与远程桌面").accessibilityIdentifier("open-desktops")
            }
            tab("项目", .projects, pad)
            businessMenu(pad, widest: widest)
            if compact {
                moreMenu(pad, widest: widest)
            } else {
                tab("公司信息", .memory, pad)
            }
            if !events.isEmpty {
                Button { store.revealNotification(events.first?.id) } label: {
                    Label("\(events.count)", systemImage: "bell.badge").foregroundStyle(alertOrange)
                }.buttonStyle(.plain).padding(.leading, 6).help("查看待处理通知")
            }
        }.fixedSize()
    }

    private func openDesktop() {
        leaveComposer()
        store.openDesktop()
    }

    private func moreMenu(_ pad: CGFloat, widest: Bool) -> some View {
        let activeTitle: String? = widest ? "公司信息" : store.activePage == .desktops ? "电脑"
            : store.activePage == .memory ? "公司信息" : nil
        return Menu {
            Button("电脑", action: openDesktop).accessibilityIdentifier("open-desktops")
            Button("公司信息") { store.navigate(to: .memory) }
        } label: {
            menuLabel(activeTitle ?? "更多", active: activeTitle != nil, pad)
        }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .help("电脑和公司信息")
    }

    private func businessMenu(_ pad: CGFloat, widest: Bool) -> some View {
        let current = store.activePage
        let label = widest ? "业务 · 宣发" : current == .customers ? "业务 · 客户" : current == .books ? "业务 · 经营" : current == .studio ? "业务 · 宣发" : "业务"
        let active = current == .customers || current == .books || current == .studio
        return Menu {
            Button { store.navigate(to: .customers) } label: { Label("客户", systemImage: "person.2") }
            Button { store.navigate(to: .books) } label: { Label("经营", systemImage: "chart.bar") }
            Button { leaveComposer(); store.openStudio() } label: { Label("宣发中心", systemImage: "megaphone") }
        } label: {
            menuLabel(label, active: active, pad)
        }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .accessibilityLabel("业务，客户、经营和宣发中心")
            .help("客户、经营和宣发中心")
    }

    private func menuLabel(_ title: String, active: Bool, _ pad: CGFloat) -> some View {
        HStack(spacing: 4) {
            SteadyTitle(title: title, active: active)
            Image(systemName: "chevron.down").font(.caption2)
        }
        .foregroundStyle(active ? Palette.paper : Palette.ink)
        .padding(.horizontal, pad).frame(height: 29)
        .background(active ? Palette.ink : .clear, in: RoundedRectangle(cornerRadius: 7))
        .contentShape(Rectangle())
    }

    private func tab(_ title: String, _ page: Page?, _ pad: CGFloat) -> some View {
        let active = page == store.activePage
        return button(title, active: active, pad) {
            if let page {
                store.navigate(to: page)
            } else {
                store.openBoard()
            }
        }
    }

    private func button(_ title: String, active: Bool, _ pad: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            SteadyTitle(title: title, active: active)
                .foregroundStyle(active ? Palette.paper : Palette.ink)
                .padding(.horizontal, pad).frame(height: 29)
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


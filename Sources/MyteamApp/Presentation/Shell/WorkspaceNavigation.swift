import MyteamCore
import MyteamNavigation
import SwiftUI

/// What the left rail needs from the window: dictation, and the sheets the window owns.
struct RailActions {
    let leaveComposer: () -> Void
    let stopVoice: () -> Void
    let recording: @MainActor () -> Bool
    let showAccount: () -> Void
    let showTokens: () -> Void
}

/// One line of the left rail. Folded, only its icon stays.
struct RailLabel: View {
    let title: String
    let symbol: String
    var active = false
    var tint: Color? = nil
    var note = ""
    let compact: Bool
    @State private var hover = false

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: symbol).scaledFont(.system(size: 14)).frame(width: 20)
            if !compact {
                Text(title).lineLimit(1)
                Spacer(minLength: 4)
                if !note.isEmpty { Text(note).scaledFont(.caption).monospacedDigit().foregroundStyle(tint ?? Palette.fine) }
            }
        }
        .foregroundStyle(tint ?? Palette.ink)
        .padding(.horizontal, compact ? 0 : 8)
        .frame(width: compact ? 32 : nil, height: compact ? 32 : 30)
        .frame(maxWidth: compact ? nil : .infinity)
        .background(active ? Palette.ink.opacity(0.10) : hover ? Palette.ink.opacity(0.05) : .clear, in: RoundedRectangle(cornerRadius: 7))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(note.isEmpty ? title : title + " " + note)
    }
}

/// The core pages, then whatever the installed plugins add.
struct WorkspaceNavigation: View {
    let store: AppStore
    let actions: RailActions
    let compact: Bool

    var body: some View {
        let pages = store.plugins.flatMap(\.pages)
        VStack(spacing: 2) {
            if compact {
                // The team list is folded away, so this is the way back to the open chat.
                item("对话", "bubble.left.and.bubble.right", active: store.showingChat) { store.returnToChat() }
            }
            Scope { PendingButton(store: store, compact: compact) }
            Scope { TodayButton(store: store, compact: compact) }
            item("项目", "folder", active: store.activePage == .projects) { store.navigate(to: .projects) }
            ForEach(pages.filter { $0.place == .tab }) { page in
                item(page.title, page.symbol, active: store.isOpen(page)) { open(page) }
            }
            moreMenu(pages.filter { $0.place == .more })
        }
    }

    private func open(_ item: PluginPage) {
        if item.leavesComposer { actions.leaveComposer() }
        item.open(store)
    }

    private func moreMenu(_ pages: [PluginPage]) -> some View {
        let current = store.activePage
        let pageTitle: String? = current == .plugins ? "插件市场" : pages.first(where: store.isOpen)?.title
        let activeTitle: String? = store.navigation.showingLibrary ? "文件看板" : pageTitle
        let names: String = (["文件看板"] + pages.map(\.title) + ["插件市场"]).joined(separator: "、")
        return Menu {
            Button { store.openBoard() } label: { Label("文件看板", systemImage: "doc.richtext") }.accessibilityIdentifier("open-file-board")
            ForEach(pages) { item in
                Button { open(item) } label: { Label(item.title, systemImage: item.symbol) }.accessibilityIdentifier("open-\(item.id)")
            }
            Divider()
            Button { store.showMarket() } label: { Label("插件市场", systemImage: "puzzlepiece.extension") }.accessibilityIdentifier("open-plugins")
        } label: {
            RailLabel(title: activeTitle ?? "更多", symbol: "ellipsis", active: activeTitle != nil, compact: compact)
        }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .accessibilityLabel("更多，" + names)
            .help(names)
    }

    private func item(_ title: String, _ symbol: String, active: Bool, open: @escaping () -> Void) -> some View {
        Button(action: open) { RailLabel(title: title, symbol: symbol, active: active, compact: compact) }
            .buttonStyle(.plain).help(title).accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// Everything that waits for the user, from any page. A question jumps to the chat, the rest opens the right rail.
struct PendingButton: View {
    let store: AppStore
    let compact: Bool

    var body: some View {
        let events = store.attentionEvents
        let label = RailLabel(title: "待处理", symbol: "bell.badge", tint: alertOrange, note: String(events.count), compact: compact)
        if events.count == 1 {
            Button { store.revealNotification(events[0].id) } label: { label }
                .buttonStyle(.plain).help(events[0].summary).accessibilityIdentifier("pending-events")
        } else if !events.isEmpty {
            Menu {
                ForEach(events) { item in
                    Button(Self.line(item.summary)) { store.revealNotification(item.id) }
                }
            } label: { label }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                .help("\(events.count) 件事等你处理").accessibilityIdentifier("pending-events")
        }
    }

    private static func line(_ text: String) -> String {
        let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        return flat.count > 42 ? flat.prefix(42) + "…" : flat
    }
}

/// Opens and folds the schedule in the right rail.
struct TodayButton: View {
    let store: AppStore
    let compact: Bool
    @State private var today = Date()

    var body: some View {
        let rails = store.classicRails
        let brief = DailyAgenda(day: today, business: store.business, workspace: store.workspace, now: today).brief(day: today, workspace: store.workspace)
        let done = brief.filter { $0.state == .done }.count
        let open = store.onDesk && !rails.focused && !rails.rightCollapsed
        Button {
            if open { rails.toggle(left: false) } else { store.openToday() }
        } label: {
            RailLabel(title: "今日", symbol: "calendar", active: open, note: brief.isEmpty ? "" : "\(done)/\(brief.count)", compact: compact)
        }.buttonStyle(.plain).help(open ? "收起今日安排" : "查看今日安排、个人待办和日历")
            .accessibilityAddTraits(open ? .isSelected : []).accessibilityIdentifier("open-today")
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in today = Date() }
    }
}

/// The bottom of the left rail: AI accounts, unread messages and settings.
struct RailFooter: View {
    let store: AppStore
    let actions: RailActions
    let compact: Bool

    var body: some View {
        let layout = compact ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 4))
        VStack(spacing: 4) {
            if RemoteControl.shared.enabled, case .authorization = RemoteControl.shared.status {
                Button(action: actions.showAccount) {
                    RailLabel(title: "恢复手机连接", symbol: "iphone.badge.exclamationmark", tint: alertOrange, compact: compact)
                }.buttonStyle(.plain).help("手机遥控正在等待钥匙串授权，点击恢复原有配对")
            }
            layout {
                AIStatusButton(store: store, compact: compact)
                if !compact { Spacer(minLength: 0) }
                MessageBell(store: store, recording: actions.recording())
                settings
            }
        }
    }

    private var settings: some View {
        let focused = store.classicRails.focused
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return Menu {
            Section("团队") {
                Button { store.showCapabilities = true } label: { Label("岗位能力", systemImage: "wrench.and.screwdriver") }
                Button { store.editingSecretary = true } label: { Label("秘书设置…", systemImage: "person.crop.circle") }.disabled(store.plan != nil)
            }
            Section("工作台") {
                Button { store.classicRails.focused.toggle() } label: {
                    Label(focused ? "退出专注" : "专注 · 收起两侧栏", systemImage: focused ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                }.accessibilityIdentifier("focus-chat")
                Button { actions.stopVoice(); store.classic.toggle() } label: {
                    Label(store.classic ? "切换为简洁风格" : "切换为经典风格", systemImage: "rectangle.3.group")
                }
                Button { actions.stopVoice(); actions.showTokens() } label: { Label("Token 用量", systemImage: "chart.bar") }
                Button { actions.stopVoice(); store.showMarket() } label: { Label("插件市场…", systemImage: "puzzlepiece.extension") }
                Menu {
                    Button { store.browse() } label: { Label("Codex 历史对话", systemImage: "bubble.left.and.bubble.right") }
                    Button { store.backup() } label: { Label("备份团队数据…", systemImage: "externaldrive.badge.plus") }
                } label: { Label("历史与备份", systemImage: "archivebox") }
                Button { store.switchMode(false) } label: { Label("看看演示", systemImage: "play.circle") }
                    .disabled(store.running || actions.recording())
            }
            Section("帮助" + (version.map { " · Myteam \($0)" } ?? "")) {
                Button { MyteamGuide.open() } label: { Label("使用说明", systemImage: "book") }
                Link(destination: MyteamGuide.feedback) { Label("反馈问题", systemImage: "bubble.left") }
            }
            Section("账号") {
                Button(action: actions.showAccount) { Label("Myteam 账号…", systemImage: "person.crop.circle.badge.checkmark") }
            }
        } label: {
            Image(systemName: "gearshape").scaledFont(.system(size: 14)).frame(width: 28, height: 28).contentShape(Rectangle())
        }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("设置").help("设置：团队、专注、工作台风格、历史与备份、账号")
    }
}

extension AppStore {
    func openToday() {
        if !onDesk { returnToChat() }
        classicRails.focused = false
        if classicRails.rightCollapsed { classicRails.toggle(left: false) }
    }
}

import SwiftUI
import MyteamCore
import Observation

/// Local layout state, separate from the team's persisted business data.
@MainActor @Observable final class ClassicRailState {
    var leftCollapsed = false
    var rightCollapsed = false
    var focused = false
    var notificationsOpen = true
    var notificationID: String?
    func leftWidth(_ width: CGFloat) -> CGFloat { min(264, max(218, width * 0.17)) }
    func rightWidth(_ width: CGFloat) -> CGFloat { min(326, max(282, width * 0.21)) }
    @ObservationIgnored var measuring = false
    @ObservationIgnored var measuredCenterWidth: CGFloat = 0

    nonisolated static let foldedWidth: CGFloat = 28
    nonisolated static let spacing: CGFloat = 10
    private static let readingWidth: CGFloat = 920
    func columns(_ width: CGFloat) -> (left: CGFloat, middle: CGFloat, right: CGFloat, gap: CGFloat) {
        // One centered conversation layout. Only the restore handles differ.
        if focused || (leftCollapsed && rightCollapsed) {
            let handle = focused ? 0 : Self.foldedWidth
            let inset = max(16, handle + Self.spacing)
            let middle = min(Self.readingWidth, max(1, width - 2 * inset))
            return (handle, middle, handle, (width - middle) / 2 - handle)
        }
        let left = leftCollapsed ? Self.foldedWidth : leftWidth(width)
        let right = rightCollapsed ? Self.foldedWidth : rightWidth(width)
        return (left, max(1, width - left - right - 2 * Self.spacing), right, Self.spacing)
    }

    func centerWidth(_ width: CGFloat) -> CGFloat { columns(width).middle }
    func toggle(left: Bool) {
        // Commit geometry once when folding either rail. An
        // animated width would reflow every long Markdown message per frame.
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if left { leftCollapsed.toggle() } else { rightCollapsed.toggle() }
        }
    }
}

/// Both styles share the same rails, calendar and full-height conversation.
struct ClassicDesk<Chat: View, Pages: View>: View {
    @Environment(DesktopPresentation.self) private var desktop
    @Bindable var store: AppStore
    let compose: (String) -> Void
    @ViewBuilder let chat: () -> Chat
    @ViewBuilder let pages: () -> Pages
    private var rails: ClassicRailState { store.classicRails }

    var body: some View {
        GeometryReader { geo in
            // Fixed proposals prevent HStack asking the large chat tree
            // for its minimum/ideal width while either rail disappears.
            let left = rails.leftWidth(geo.size.width)
            let right = rails.rightWidth(geo.size.width)
            let standard = rails.columns(geo.size.width)
            let reading = store.activePage == .research
            let hideRails = rails.focused || desktop.active || reading
            let columns = reading || (hideRails && store.activePage == .desktops)
                ? (left: CGFloat.zero, middle: geo.size.width, right: CGFloat.zero, gap: CGFloat.zero)
                : standard
            RailColumns(widths: [columns.left, columns.middle, columns.right],
                        height: geo.size.height, gap: columns.gap) {
                StableRailSlot(left: true, collapsed: rails.leftCollapsed || hideRails, width: left, height: geo.size.height, toggle: { rails.toggle(left: true) }) {
                    if store.classic { StaffRail(store: store) }
                    else { Sidebar(store: store) }
                }.hiddenInFocus(hideRails)
                center(height: geo.size.height, chatWidth: standard.middle)
                    .frame(width: columns.middle, height: geo.size.height)
                    .clipped()
                StableRailSlot(left: false, collapsed: rails.rightCollapsed || hideRails, width: right, height: geo.size.height, toggle: { rails.toggle(left: false) }) {
                    ScheduleCenter(store: store, compose: compose)
                }.hiddenInFocus(hideRails)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
        }.padding(desktop.active ? 0 : 10)
    }

    private func center(height: CGFloat, chatWidth: CGFloat) -> some View {
        // Keep the same transcript and editor behind the other pages.
        // Keep a real middle layout slot even when a deep link opens before
        // the first chat. An unvisited RetainedPage contributes zero subviews.
        ZStack {
            Color.clear
            RetainedPage(active: store.showingChat) {
                Scope { chat() }
            }
        }
        .frame(width: chatWidth, height: height)
        .frame(maxWidth: .infinity)
        .frame(height: height, alignment: .top)
        .overlay {
            ZStack { pages() }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(CutFrame(corner: desktop.active ? 0 : 7))
                .RPGFrame(visible: !desktop.active)
                .pageVisible(!store.onDesk)
        }
        .background {
            if rails.measuring {
                GeometryReader { area in
                    Color.clear.onChange(of: area.size.width, initial: true) { _, width in rails.measuredCenterWidth = width }
                }
            }
        }
    }

}

private extension View {
    func hiddenInFocus(_ focused: Bool) -> some View {
        frame(width: focused ? 0 : nil).clipped().opacity(focused ? 0 : 1)
            .disabled(focused).allowsHitTesting(!focused).accessibilityHidden(focused)
    }
}

/// No ideal/minimum-size probes into complex text or calendars. The parent
/// has already computed all three widths and the available height.
private struct RailColumns: Layout {
    let widths: [CGFloat]
    let height: CGFloat
    let gap: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: widths.reduce(0, +) + CGFloat(max(0, widths.count - 1)) * gap, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        for (view, width) in zip(subviews, widths) {
            view.place(at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading, proposal: ProposedViewSize(width: width, height: height))
            x += width + gap
        }
    }
}

/// Keep the rail at its last natural width even when folded. This preserves
/// scroll position and calendar selection and avoids recreating the entire
/// subtree when opening. The invisible subtree cannot receive input or play animations.
private struct StableRailSlot<Content: View>: View {
    let left: Bool
    let collapsed: Bool
    let width: CGFloat
    let height: CGFloat
    let toggle: () -> Void
    @ViewBuilder let content: () -> Content
    @Environment(\.scenePhase) private var phase

    var body: some View {
        let label = (collapsed ? "展开" : "收起") + (left ? "员工栏" : "日程栏")
        let symbol = (left == collapsed) ? "chevron.right" : "chevron.left"
        ZStack(alignment: left ? .topTrailing : .topLeading) {
            Scope { content() }
                .frame(width: width, height: height, alignment: .top)
                .environment(\.scenePhase, collapsed ? .background : phase)
                .opacity(collapsed ? 0 : 1)
                .allowsHitTesting(!collapsed)
                .accessibilityHidden(collapsed)
            if collapsed {
                RoundedRectangle(cornerRadius: 7).fill(Palette.tan.opacity(0.55))
                    .overlay { RoundedRectangle(cornerRadius: 7).stroke(Palette.rule.opacity(0.45)) }
                    .frame(width: ClassicRailState.foldedWidth, height: height)
            }
            Button(action: toggle) {
                Image(systemName: symbol).font(.caption.weight(.semibold))
                    .frame(width: 24, height: 24).contentShape(Rectangle())
            }.buttonStyle(.plain).background(Palette.paper, in: RoundedRectangle(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).stroke(Palette.rule.opacity(0.45)).allowsHitTesting(false) }
                .padding(2).help(label).accessibilityLabel(label)
                .accessibilityIdentifier(left ? "toggle-left-rail" : "toggle-right-rail")
        }
        .frame(width: collapsed ? ClassicRailState.foldedWidth : width, height: height, alignment: left ? .topTrailing : .topLeading)
        .clipped()
    }
}

private struct StaffRail: View {
    @Bindable var store: AppStore

    var body: some View {
        VStack(spacing: 9) {
            staff(store.conversationRoster, cached: false)
            if !store.cached.isEmpty {
                staff(store.cached, cached: true).frame(height: min(180, 56 + CGFloat(store.cached.count) * 60))
            }
        }
    }

    private func framed(cached: Bool, count: Int, @ViewBuilder action: () -> some View, @ViewBuilder content: () -> some View) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: cached ? "tray.2" : "person.2.fill")
                Text(cached ? "缓存员工" : "在岗员工").fontWeight(.semibold)
                Text(String(count)).foregroundStyle(Palette.fine)
                Spacer()
                action()
            }.padding(.trailing, cached ? 0 : 26)
                .padding(.horizontal, 12).frame(height: 38).background(Palette.tan.opacity(0.55))
            Divider().overlay(Palette.rule.opacity(0.28))
            VStack(spacing: 0) { content() }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }.clipShape(CutFrame()).RPGFrame()
    }

    private func staff(_ members: [Role], cached: Bool) -> some View {
        framed(cached: cached, count: members.count + (!cached && store.live ? 1 : 0)) {
            Button {
                var form = EmployeeForm()
                form.cached = cached
                form.avatar = store.workspace.roles.count % EmployeeAvatar.robots.count
                store.employees.editing = form
            } label: { Image(systemName: "plus") }
                .help(cached ? "新增到缓存区" : "新增员工").accessibilityLabel(cached ? "新增到缓存区" : "新增员工")
        } content: {
            if members.isEmpty && (cached || !store.live) {
                if !cached { Text("点 + 组建团队").foregroundStyle(Palette.fine) }
            } else {
                if !cached && store.live { TeamChatRow(store: store) }
                ScrollViewReader { proxy in
                    ScrollView { VStack(spacing: 2) {
                        if !cached && store.live { SecretaryRow(store: store) }
                        ForEach(cached ? members : members.filter { store.workspace.lead(of: $0).map { !members.contains($0) } ?? true }) { role in
                            EmployeeRow(store: store, role: role, cached: cached).id(role.id)
                            if !cached { TeamRows(store: store, lead: role, edge: 22) }
                        }
                    }.padding(6) }
                        .onChange(of: members.first?.id) { _, id in
                            if !cached, let id { proxy.scrollTo(id, anchor: .top) }
                        }
                }
            }
        }
    }

}

struct EmployeeRow: View {
    let store: AppStore
    let role: Role
    let cached: Bool
    @State private var hover = false

    private func status(_ state: RoleState) -> String {
        if cached { return "已缓存" }
        if store.waiting.contains(role) { return "等待执行" }
        if let team = store.squads[role] { return "带队 \(team.count) 人" }
        if let current = state.current { return "进行中 · " + current.assignment.instruction }
        if store.workspace.openDecisions.contains(where: { $0.employeeID == role.id }) { return "等你决定" }
        if !state.pending.isEmpty { return "排队 \(state.pending.count) 项" }
        if state.directory == nil { return "未选择项目目录" }
        return "空闲 · " + role.responsibility
    }

    var body: some View {
        let state = store.workspace.roles[role] ?? RoleState()
        let running = state.current != nil
        let detail = status(state)
        let selected = store.groupFilter == role
        HStack(spacing: 2) {
            Button { store.openMemberMessages(role) } label: {
                HStack(spacing: 7) {
                    Portrait(role: role, edge: 37, running: store.animating(role))
                        .overlay(alignment: .topTrailing) { UnreadDot(store: store, role: role) }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(role.title).fontWeight(.semibold).lineLimit(1)
                        Text(verbatim: detail).font(.caption).lineLimit(1)
                            .foregroundStyle(running ? Palette.blue : Palette.fine)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).help("\(role.title) · \(detail)\n查看与 TA 的对话记录")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("employee-\(role.id)")
            EmployeeControls(store: store, role: role, cached: cached)
        }
        .padding(.horizontal, 5).padding(.vertical, 7)
        .background(selected ? Palette.blue.opacity(0.14) : running ? Palette.blue.opacity(0.08) : hover ? Palette.tan.opacity(0.65) : .clear, in: RoundedRectangle(cornerRadius: 7))
        .overlay { if selected { RoundedRectangle(cornerRadius: 7).strokeBorder(Palette.blue.opacity(0.45)).allowsHitTesting(false) } }
        .onHover { hover = $0 }
        .contextMenu { TeamActions(store: store, role: role, cached: cached) }
    }
}

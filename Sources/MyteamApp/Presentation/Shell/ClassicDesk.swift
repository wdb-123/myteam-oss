import SwiftUI
import MyteamCore
import Observation

/// Local layout state, separate from the team's persisted business data.
@MainActor @Observable final class ClassicRailState {
    var leftCollapsed = false
    /// Takes no room until 今日 or 待处理 in the left rail opens it.
    var rightCollapsed = true
    var focused = false
    var notificationsOpen = true
    var notificationID: String?
    /// A question to scroll to in the chat.
    var askTarget: UUID?
    /// Half-written answers, kept while another chat or page is open.
    var answers: [UUID: String] = [:]
    func leftWidth(_ width: CGFloat) -> CGFloat { min(264, max(218, width * 0.17)) }
    func rightWidth(_ width: CGFloat) -> CGFloat { min(326, max(282, width * 0.21)) }
    @ObservationIgnored var measuring = false
    @ObservationIgnored var measuredCenterWidth: CGFloat = 0

    /// The folded left rail keeps a strip of icons, so every page stays one click away.
    nonisolated static let foldedWidth: CGFloat = 44
    nonisolated static let spacing: CGFloat = 10
    private static let readingWidth: CGFloat = 920
    func columns(_ width: CGFloat) -> (left: CGFloat, middle: CGFloat, right: CGFloat, gap: CGFloat) {
        // One centered conversation layout, with the same room on both sides of it.
        if focused || (leftCollapsed && rightCollapsed) {
            let strip = Self.foldedWidth
            let middle = min(Self.readingWidth, max(1, width - 2 * (strip + Self.spacing)))
            return (strip, middle, strip, (width - middle) / 2 - strip)
        }
        let left = leftCollapsed ? Self.foldedWidth : leftWidth(width)
        let right = rightCollapsed ? 0 : rightWidth(width)
        // A folded right rail leaves no gap behind: its empty slot falls just outside the window's content.
        return (left, max(1, width - left - right - (rightCollapsed ? 1 : 2) * Self.spacing), right, Self.spacing)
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
    let actions: RailActions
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
            let reading = store.plugins.flatMap(\.pages).contains { $0.wide && store.isOpen($0) }
            let hideRails = rails.focused || desktop.active || reading
            let wide = reading || (rails.focused && store.activePage == .desktops)
            let strip = ClassicRailState.foldedWidth, space = ClassicRailState.spacing
            let columns = desktop.active ? (left: CGFloat.zero, middle: geo.size.width, right: CGFloat.zero, gap: CGFloat.zero)
                : wide ? (left: strip, middle: max(1, geo.size.width - strip - space), right: CGFloat.zero, gap: space)
                : standard
            RailColumns(widths: [columns.left, columns.middle, columns.right],
                        height: geo.size.height, gap: columns.gap) {
                StableRailSlot(left: true, collapsed: rails.leftCollapsed || hideRails, width: left, height: geo.size.height, toggle: reading ? nil : {
                    if rails.focused { rails.focused = false; if !rails.leftCollapsed { return } }
                    rails.toggle(left: true)
                }) {
                    VStack(spacing: 8) {
                        Text("Myteam").scaledFont(.system(size: 15, weight: .semibold))
                            .padding(.leading, 8).frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                        Scope { WorkspaceNavigation(store: store, actions: actions, compact: false) }
                        Group {
                            if store.classic { StaffRail(store: store) }
                            else { Sidebar(store: store) }
                        }.frame(maxHeight: .infinity).padding(.top, 6)
                        Scope { RailFooter(store: store, actions: actions, compact: false) }
                    }
                } folded: {
                    VStack(spacing: 2) {
                        Scope { WorkspaceNavigation(store: store, actions: actions, compact: true) }
                        Spacer(minLength: 8)
                        Scope { RailFooter(store: store, actions: actions, compact: true) }
                    }
                }.railHidden(desktop.active)
                center(height: geo.size.height, chatWidth: standard.middle)
                    .frame(width: columns.middle, height: geo.size.height)
                    .clipped()
                StableRailSlot(left: false, collapsed: rails.rightCollapsed || hideRails, width: right, height: geo.size.height, toggle: { rails.toggle(left: false) }) {
                    ScheduleCenter(store: store, compose: compose)
                } folded: { EmptyView() }.railHidden(rails.rightCollapsed || hideRails)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }.padding(.top, desktop.active ? 0 : 4).padding([.horizontal, .bottom], desktop.active ? 0 : 10)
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
                .clipShape(store.classic || desktop.active ? AnyShape(CutFrame(corner: desktop.active ? 0 : 7)) : AnyShape(RoundedRectangle(cornerRadius: 10)))
                .RPGFrame(visible: store.classic && !desktop.active)
                // The plain look frames a page the way it frames the chat.
                .background(store.classic || desktop.active ? .clear : Palette.paper, in: RoundedRectangle(cornerRadius: 10))
                .overlay {
                    if !store.classic && !desktop.active { RoundedRectangle(cornerRadius: 10).stroke(Palette.rule.opacity(0.3)).allowsHitTesting(false) }
                }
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
    func railHidden(_ hidden: Bool) -> some View {
        frame(width: hidden ? 0 : nil).clipped().opacity(hidden ? 0 : 1)
            .disabled(hidden).allowsHitTesting(!hidden).accessibilityHidden(hidden)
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
private struct StableRailSlot<Content: View, Folded: View>: View {
    let left: Bool
    let collapsed: Bool
    let width: CGFloat
    let height: CGFloat
    /// Nil while an open page decides the width.
    let toggle: (() -> Void)?
    @ViewBuilder let content: () -> Content
    @ViewBuilder let folded: () -> Folded
    @Environment(\.scenePhase) private var phase

    var body: some View {
        let label = (collapsed ? "展开" : "收起") + (left ? "员工栏" : "日程栏")
        ZStack(alignment: left ? .topTrailing : .topLeading) {
            Scope { content() }
                .frame(width: width, height: height, alignment: .top)
                .environment(\.scenePhase, collapsed ? .background : phase)
                .opacity(collapsed ? 0 : 1)
                .allowsHitTesting(!collapsed)
                .accessibilityHidden(collapsed)
            if collapsed {
                folded().padding(.top, toggle == nil ? 0 : 36)
                    .frame(width: ClassicRailState.foldedWidth, height: height, alignment: .top)
            }
            if let toggle {
                Button(action: toggle) {
                    Image(systemName: left ? "sidebar.left" : "sidebar.right").scaledFont(.system(size: 14)).foregroundStyle(Palette.fine)
                        .frame(width: 28, height: 28).contentShape(Rectangle())
                }.buttonStyle(.plain).padding(.horizontal, collapsed ? 8 : 2).help(label).accessibilityLabel(label)
                    .accessibilityIdentifier(left ? "toggle-left-rail" : "toggle-right-rail")
            }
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
            }.padding(.horizontal, 12).frame(height: 38).background(Palette.tan.opacity(0.55))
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
                        Text(verbatim: detail).scaledFont(.caption).lineLimit(1)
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

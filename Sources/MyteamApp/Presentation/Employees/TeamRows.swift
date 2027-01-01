import SwiftUI
import MyteamCore

/// A lead's people, folded under the lead. Whoever is working stays visible.
struct TeamRows: View {
    let store: AppStore
    let lead: Role
    let edge: CGFloat
    @AppStorage private var open: Bool

    init(store: AppStore, lead: Role, edge: CGFloat) {
        (self.store, self.lead, self.edge) = (store, lead, edge)
        _open = AppStorage(wrappedValue: false, "team.open.\(lead.id)")
    }

    var body: some View {
        let team = store.workspace.team(of: lead).filter { store.workspace.roles[$0]?.isCached != true }
        if !team.isEmpty {
            let busy = team.filter { store.workspace.roles[$0]?.current != nil }
            VStack(alignment: .leading, spacing: 2) {
                Button { open.toggle() } label: {
                    HStack(spacing: 5) {
                        Image(systemName: open ? "chevron.down" : "chevron.right").scaledFont(.system(size: 9, weight: .semibold)).frame(width: 12)
                        Text("下属 \(team.count)")
                        if !busy.isEmpty { Text("\(busy.count) 人在工作").foregroundStyle(Palette.blue) }
                        Spacer(minLength: 0)
                    }.scaledFont(.system(size: 12)).foregroundStyle(Palette.fine).frame(height: 24).contentShape(Rectangle())
                }.buttonStyle(.plain).help(open ? "收起 \(lead.shortName) 的下属" : "展开 \(lead.shortName) 的下属")
                ForEach(open ? team : busy) { row($0) }
            }
            .padding(.leading, 10)
            .overlay(alignment: .leading) { Rectangle().fill(Palette.rule.opacity(0.35)).frame(width: 1.5).padding(.vertical, 3).padding(.leading, 3) }
        }
    }

    private func row(_ role: Role) -> some View {
        let state = store.workspace.roles[role] ?? RoleState()
        let running = state.current != nil
        return HStack(spacing: 2) {
            Button { store.openMemberMessages(role) } label: {
                HStack(spacing: 8) {
                    Portrait(role: role, edge: edge, running: store.animating(role))
                        .overlay(alignment: .topTrailing) { UnreadDot(store: store, role: role) }
                    Text(edge < 26 ? role.shortName : role.title).scaledFont(.system(size: 13)).lineLimit(1)
                    Spacer(minLength: 2)
                    Text(store.waiting.contains(role) ? "等待中" : running ? "● 工作中" : "空闲").scaledFont(.caption)
                        .foregroundStyle(running ? Palette.blue : Palette.fine).fixedSize()
                }.frame(height: edge + 8).contentShape(Rectangle())
            }.buttonStyle(.plain).help("查看与\(role.title)的对话记录\n\(state.engine.rawValue) · \(state.access.label)")
                .accessibilityAddTraits(store.groupFilter == role ? .isSelected : [])
            EmployeeControls(store: store, role: role, cached: false)
        }
        .background(store.groupFilter == role ? Palette.blue.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 7))
        .contextMenu { TeamActions(store: store, role: role, cached: false) }.accessibilityIdentifier("employee-\(role.id)")
    }
}

struct EmployeeControls: View {
    let store: AppStore
    let role: Role
    let cached: Bool

    var body: some View {
        Menu { TeamActions(store: store, role: role, cached: cached) } label: { Image(systemName: "ellipsis") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 24, height: 24)
            .help("员工操作").accessibilityLabel("\(role.title) 的操作")
    }
}

struct TeamActions: View {
    let store: AppStore
    let role: Role
    let cached: Bool

    var body: some View {
        let running = store.workspace.roles[role]?.current != nil
        let count = store.routines.count { $0.member == role.id }
        Button(cached ? "员工卡片" : "员工卡片与定时任务" + (count > 0 ? " (\(count))" : "")) { store.employees.expandedRole = role }
        Button("编辑资料") { store.employees.editing = store.form(for: role) }.disabled(running)
        Divider()
        Button(cached ? "调回在岗" : "移入缓存，会话保留") { store.toggleCache(role) }.disabled(running)
    }
}

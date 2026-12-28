import SwiftUI
import MyteamCore

struct SoftButton: ButtonStyle {
    var strong = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .medium)).lineLimit(1)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .foregroundStyle(strong ? Palette.paper : Palette.ink)
            .background(strong ? Palette.ink : Color(red: 0.90, green: 0.86, blue: 0.79), in: RoundedRectangle(cornerRadius: 7))
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
    }
}

extension View {
    func card(_ border: Double = 0.45) -> some View {
        frame(maxWidth: .infinity, alignment: .leading).padding(14)
            .background(Palette.paper, in: RoundedRectangle(cornerRadius: 9))
            .overlay { RoundedRectangle(cornerRadius: 9).stroke(Palette.rule.opacity(border)).allowsHitTesting(false) }
    }
}

let alertOrange = Color(red: 0.69, green: 0.31, blue: 0.06)

/// Current month only, above the business overview.
struct GoalBar: View {
    let store: AppStore
    var body: some View {
        let month = store.thisMonth
        HStack(spacing: 10) {
            if let gap = month.gap, let target = month.target, let revenue = month.revenue, let costs = month.costs {
                Text(gap > 0 ? "本月还差 ¥\(number(gap)) 收入" : "本月利润目标已达成").font(.system(size: 14, weight: .semibold))
                ProgressView(value: NSDecimalNumber(decimal: min(revenue, target + costs)).doubleValue,
                             total: NSDecimalNumber(decimal: target + costs).doubleValue)
                    .tint(moneyGreen).frame(width: 130)
                Text("利润目标 ¥\(number(target)) · 剩 \(AppStore.daysLeft) 天").foregroundStyle(Palette.fine)
            } else {
                Text("还没填好本月的目标、收入和成本").font(.system(size: 14, weight: .semibold)).foregroundStyle(alertOrange)
            }
        }.lineLimit(1)
    }
}

struct Sidebar: View {
    @Bindable var store: AppStore
    @State private var showCached = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("成员").font(.caption).foregroundStyle(Palette.fine)
                Spacer()
                Button {
                    var form = EmployeeForm()
                    form.avatar = store.workspace.roles.count % EmployeeAvatar.robots.count
                    store.employees.editing = form
                } label: { Image(systemName: "plus").frame(width: 20, height: 20).contentShape(Rectangle()) }
                    .buttonStyle(.plain).help("新增成员").accessibilityLabel("新增成员")
            }.padding(.horizontal, 10).padding(.trailing, 26).padding(.bottom, 6)
            let members = store.conversationRoster
            TeamChatRow(store: store)
            ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 2) {
                    SecretaryRow(store: store)
                    ForEach(members.filter { store.workspace.lead(of: $0).map { !members.contains($0) } ?? true }) { role in
                        member(role).id(role.id)
                        TeamRows(store: store, lead: role, edge: 22).padding(.leading, 8)
                    }
                    if !store.cached.isEmpty {
                        Button { showCached.toggle() } label: {
                            HStack {
                                Text("已缓存 \(store.cached.count)").font(.caption)
                                Image(systemName: showCached ? "chevron.down" : "chevron.right").font(.system(size: 9))
                                Spacer()
                            }.foregroundStyle(Palette.fine).padding(.horizontal, 10).padding(.vertical, 6).contentShape(Rectangle())
                        }.buttonStyle(.plain).help("缓存的成员保留会话，不参与派单")
                        if showCached { ForEach(store.cached) { role in member(role).opacity(0.65) } }
                    }
                }
            }.onChange(of: members.first?.id) { _, id in
                if let id { proxy.scrollTo(id, anchor: .top) }
            }
            }
        }.padding(.horizontal, 10).padding(.vertical, 5).frame(maxHeight: .infinity, alignment: .top)
    }

    private func row(_ role: Role, name: String, note: String, busy: Bool) -> some View {
        HStack(spacing: 8) {
            Portrait(role: role, edge: 28, running: busy && store.animating(role))
            Text(name).lineLimit(1)
            Spacer(minLength: 2)
            Text(note).font(.caption).foregroundStyle(busy ? Palette.blue : Palette.fine).lineLimit(1)
        }.padding(.horizontal, 8).frame(height: 38).contentShape(Rectangle())
    }

    private func member(_ role: Role) -> some View {
        EmployeeRow(store: store, role: role, cached: store.workspace.roles[role]?.isCached == true)
    }
}

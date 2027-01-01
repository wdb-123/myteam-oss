import SwiftUI
import MyteamChat
import MyteamCore

@MainActor enum MessageAlerts {
    static func connect(_ inbox: MessageInbox) {
        inbox.notify = { count, play in
            NSApp.dockTile.badgeLabel = count > 0 ? String(count) : nil
            if play { NSSound(named: "Glass")?.play() }
        }
        inbox.notify?(inbox.pending.count, false)
    }
}

struct UnreadDot: View {
    let store: AppStore
    let role: Role

    var body: some View {
        if store.firstUnread(for: role) != nil {
            Circle().fill(.red).frame(width: 9, height: 9)
                .overlay { Circle().stroke(Palette.page, lineWidth: 1) }
                .accessibilityLabel("有未读消息")
        }
    }
}

struct MessageBell: View {
    let store: AppStore
    let recording: Bool

    var body: some View {
        @Bindable var inbox = store.inbox
        let items = inbox.pending
        let groups = Dictionary(grouping: items, by: \.destination)
        Menu {
            if items.isEmpty {
                Text("没有未读消息")
            } else {
                Section("未读消息 · \(items.count)") {
                    ForEach(items.filter { groups[$0.destination]?.first == $0 }) { item in
                        Button {
                            store.openUnread(item)
                        } label: {
                            Text(verbatim: "\(store.unreadTitle(item)) · \(groups[item.destination]?.count ?? 1)")
                        }.disabled(recording || store.plan != nil)
                    }
                }
                Button("全部标为已读") { inbox.readAll() }
                Divider()
            }
            Toggle("未读消息提示音", isOn: $inbox.sound)
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "message")
                if !items.isEmpty {
                    Text(items.count > 99 ? "99+" : String(items.count))
                        .scaledFont(.system(size: 10, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(.white).padding(.horizontal, 4).frame(minWidth: 16, minHeight: 16)
                        .background(.red, in: Capsule())
                }
            }
            .frame(minWidth: 26, minHeight: 26)
            .contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help("未读消息 \(items.count) 条 · 提示音\(inbox.sound ? "已开启" : "已关闭")")
        .accessibilityLabel("消息提醒，\(items.count) 条未读")
    }
}

/// A row can be mounted in a hidden page or far outside the viewport. A short
/// dwell avoids acknowledging replies while passing through them during a jump.
struct UnreadMarker: View {
    let store: AppStore
    let id: UUID
    let height: CGFloat
    @Environment(\.controlActiveState) private var activity
    @State private var visible = false

    var body: some View {
        if store.inbox.contains(id) && store.showingChat && activity == .key {
            Color.clear
                .onGeometryChange(for: Bool.self) { proxy in
                    let rect = proxy.frame(in: .scrollView)
                    let overlap = min(rect.maxY, height) - max(0, rect.minY)
                    return overlap >= min(64, rect.height * 0.6) && rect.height > 0
                } action: { visible = $0 }
                .overlay(alignment: .topTrailing) {
                    Circle().fill(Palette.blue).frame(width: 7, height: 7).accessibilityLabel("未读")
                }
                .allowsHitTesting(false)
                .task(id: visible) {
                    guard visible else { return }
                    do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                    guard !Task.isCancelled, store.showingChat else { return }
                    store.inbox.read(id)
                }
                .onDisappear { visible = false }
        }
    }
}

import Foundation
import MyteamChat
import MyteamCore

extension AppStore {
    func firstUnread(for role: Role) -> MessageInbox.Receipt? {
        let destination: MessageInbox.Destination = role == .secretary ? .secretary : .member(role.id)
        return inbox.pending.first { $0.destination == destination }
    }

    func openMemberMessages(_ role: Role) {
        if let item = firstUnread(for: role) { openUnread(item) }
        else { openChat(role) }
    }

    func unreadTitle(_ item: MessageInbox.Receipt) -> String {
        switch item.destination {
        case .member(let id): workspace.employees.first { $0.id == id }?.title ?? "全部成员"
        case .branch(let id): "分支 · " + (workspace.chatBranches.first { $0.id == id }?.title ?? "原会话")
        case .secretary: workspace.secretary.title + " · 私聊"
        case .group: "群聊 · 秘书回复"
        }
    }

    func openUnread(_ item: MessageInbox.Receipt) {
        guard live, plan == nil, inbox.contains(item.id) else { return }
        switch item.destination {
        case .branch(let id):
            guard let branch = workspace.chatBranches.first(where: { $0.id == id }),
                  resumeBranch(branch) else { return }
        case .member(let id): openChat(workspace.employees.first { $0.id == id })
        case .secretary: openChat(.secretary)
        case .group: openChat(nil)
        }
        chat.unreadTarget = item.id
    }
}

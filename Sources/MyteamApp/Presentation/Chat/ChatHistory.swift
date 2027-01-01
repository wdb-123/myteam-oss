import Foundation
import MyteamCore

enum ChatHistory {
    static func isStatusOnly(_ message: String) -> Bool {
        switch message {
        case "已停止", "已停止。", "已撤回，还没有开始执行。": true
        default: false
        }
    }

    /// Opening an older unread reply must not render hundreds of newer ones.
    static func throughTarget<T: Identifiable>(_ items: [T], target: UUID?, limit: Int) -> [T] where T.ID == UUID {
        guard let target, let i = items.lastIndex(where: { $0.id == target }), i < items.count - limit else { return items }
        return Array(items.prefix(through: i))
    }

    static func page(_ events: [GroupEvent], limit: Int) -> ArraySlice<GroupEvent> {
        let slice = events.suffix(limit)
        let start = slice.startIndex
        guard start > 0, let first = slice.first, case .user = events[start - 1].kind else { return slice }
        // Keep the request with its routing label even across page boundaries.
        switch first.kind {
        case .report(let role, _, _) where role == .secretary && events[start - 1].secretaryReplyID == first.id: return events[(start - 1)...]
        case .dispatch, .clarify: return events[(start - 1)...]
        default: return slice
        }
    }

    /// A label before the first row of each day; nil where the day continues or is unknown.
    static func dayDividers(_ dates: [Date?], now: Date = Date()) -> [String?] {
        var last: Date?
        return dates.map { date in
            guard let date else { return nil }
            defer { last = date }
            if let last, Calendar.current.isDate(last, inSameDayAs: date) { return nil }
            return AppStore.chatDay(date, now: now)
        }
    }

    struct Row: Identifiable {
        let event: GroupEvent
        var id: UUID { event.id }
        var files: [ChatAttachment] = []
    }

    /// A user message and its dispatch have separate IDs for scrolling and
    /// task controls. Move only the presentation of the files to the message.
    static func rows(_ events: [GroupEvent]) -> [Row] {
        var rows = events.map { Row(event: $0, files: $0.secretaryFiles ?? []) }
        for (i, event) in events.enumerated() {
            guard case .dispatch(let tasks) = event.kind, tasks.count == 1,
                  let files = tasks.first?.attachments, !files.isEmpty else { continue }
            if i > 0, event.automatic != true, event.by == nil, event.parent == nil,
               case .user = events[i - 1].kind {
                rows[i - 1].files = files
            } else {
                rows[i].files = files
            }
        }
        return rows
    }

    static func nextLimit(shown: Int, total: Int, height: CGFloat, viewport: CGFloat) -> Int? {
        guard shown < total, height > 0, height < viewport else { return nil }
        return min(total, shown + 6)
    }
}

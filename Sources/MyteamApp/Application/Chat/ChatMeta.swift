import Foundation
import MyteamCore

extension AppStore {
    /// The quiet line under a member's reply: when it finished, which tool, how long it took.
    func replyMeta(_ run: UUID) -> String? {
        guard let record = workspace.runs.last(where: { $0.id == run }) else { return nil }
        var parts = [Self.chatTime(record.finished), record.engine.rawValue]
        if let started = record.started {
            let seconds = Int(record.finished.timeIntervalSince(started))
            if seconds >= 60 { parts.append("用时 \(seconds / 60) 分钟") }
            else if seconds > 0 { parts.append("用时 \(seconds) 秒") }
        }
        return parts.joined(separator: " · ")
    }

    nonisolated static func chatTime(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        let time = date.formatted(Date.FormatStyle(locale: Locale(identifier: "zh_CN")).hour(.twoDigits(amPM: .omitted)).minute())
        if calendar.isDate(date, inSameDayAs: now) { return time }
        return chatDay(date, now: now) + " " + time
    }

    /// 今天, 昨天, or 12月28日 周一; the year only when it differs.
    nonisolated static func chatDay(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) { return "今天" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return "昨天" }
        let style = Date.FormatStyle(locale: Locale(identifier: "zh_CN")).month(.defaultDigits).day().weekday(.abbreviated)
        let day = date.formatted(style)
        return calendar.component(.year, from: date) == calendar.component(.year, from: now) ? day
            : "\(calendar.component(.year, from: date))年" + day
    }

    /// The day a chat row belongs to: when it was sent, or when its run finished.
    func chatDate(_ event: GroupEvent) -> Date? {
        if let sent = event.sentAt { return sent }
        guard let run = event.run else { return nil }
        return workspace.runs.last(where: { $0.id == run })?.finished
    }

    /// Open the library at a paper named in a phone or reader request; the library alone if it is gone.
    func openPaper(titled title: String) {
        showResearch()
        let key = title.trimmingCharacters(in: .whitespaces)
        if let paper = papers.first(where: { $0.title == key }) ?? papers.first(where: { $0.title.hasPrefix(String(key.prefix(60))) }) {
            requestedPaper = paper.id
        }
    }
}

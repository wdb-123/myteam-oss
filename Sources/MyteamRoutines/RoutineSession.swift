import Observation
import Foundation
import MyteamCore

@MainActor @Observable
package final class RoutineSession {
    package init() {}

    package var form: Routine?
    @ObservationIgnored package var sourceText: String?

    // Runs and group events are append-only. Feedback changes whether a reply belongs to a discussion.
    @ObservationIgnored private var reportIndex: (key: ReportKey, entries: [Workspace.ReportEntry])?
    private struct ReportKey: Equatable {
        let tail: UUID?
        let run: UUID?
        let feedback: UUID?
        let timeZone: TimeZone
    }
    package func invalidateReports() { reportIndex = nil }

    package func reports(in workspace: Workspace, business: Business) -> [Workspace.ReportEntry] {
        let key = ReportKey(tail: workspace.events.last?.id, run: workspace.runs.last?.id,
                            feedback: business.resultFeedback?.last?.id, timeZone: .current)
        if let reportIndex, reportIndex.key == key { return reportIndex.entries }
        let entries = workspace.reportEntries(in: business)
        reportIndex = (key, entries)
        return entries
    }

    package func makeForm(_ words: String, recipient: Role?, team: Workspace) -> Routine? {
        guard let request = RoutineRequest(words) else { return nil }
        let active = team.active
        var item = Routine()
        (item.title, item.task, item.at, item.days, item.web) = (request.title, words, request.at, request.days, request.web)
        item.folder = request.folder ?? Routine.shelf(request.title)
        var member = recipient ?? active.first { words.contains($0.title) || words.contains($0.shortName) }
        if member == nil { member = active.first { role in ["让", "叫", "请", "派", "由", "安排", "@"].contains { words.contains($0 + role.duty) } } }
        if member == nil, case .dispatch(let tasks) = team.plan(words) { member = tasks.first?.role }
        item.member = member?.id
        return item
    }

    /// The app owns the task lifetime. Recheck the wall clock after sleep.
    package func keepTime(tick: (Date) -> Void) async {
        while !Task.isCancelled {
            tick(Date())
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
        }
    }
}

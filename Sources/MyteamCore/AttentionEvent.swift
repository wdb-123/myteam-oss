import Foundation

/// One actionable item in the notification panel. The daily tip is not an unresolved event.
public enum AttentionEvent: Identifiable, Sendable {
    public enum Priority: Int, Sendable { case urgent, high, normal, suggestion }

    case question(Decision, blocked: Bool)
    case failure(RoutineNotice)
    case project(Initiative)
    /// A suggestion from a member, or a note from a tool opened outside Myteam. Nobody reads it until approved.
    case memory(ProjectMemory)
    /// A lesson a member suggests for itself after the user corrected it.
    case lesson(Role, EmployeeLesson)
    case proposal(DailyBrief.Proposal)

    public var id: String {
        switch self {
        case .question(let item, _): "question-\(item.id)"
        case .failure(let item): "failure-\(item.id)"
        case .project(let item): "project-\(item.id)"
        case .memory(let item): "memory-\(item.seq)"
        case .lesson(_, let item): "lesson-\(item.id)"
        case .proposal(let item): "proposal-\(item.id)"
        }
    }

    public var priority: Priority {
        switch self {
        case .question(let decision, let blocked):
            if blocked { return .urgent }
            // Do not search handbooks, options or other supporting text for urgency.
            if HireRequest(question: decision.question) != nil || CapabilityRequest(question: decision.question) != nil {
                return .normal
            }
            let text = decision.question
            if ["不紧急", "不着急", "无需立即", "不用立即", "不需要立即", "不急"].contains(where: text.contains) {
                return .normal
            }
            if ["紧急", "立即", "马上", "已逾期", "今天截止", "今日截止", "被阻塞"].contains(where: text.contains) {
                return .urgent
            }
            return .normal
        case .failure, .project: return .high
        case .memory, .lesson, .proposal: return .suggestion
        }
    }

    private var date: Date {
        switch self {
        case .question(let item, _): item.created
        case .failure(let item): item.created
        case .project(let item): item.created
        case .memory(let item): item.created
        case .lesson(_, let item): item.created
        case .proposal: .distantFuture
        }
    }

    public static func pending(decisions: [Decision], business: Business, proposals: [DailyBrief.Proposal], phases: Set<UUID> = [],
                               memories: [ProjectMemory] = [], lessons: [(role: Role, lesson: EmployeeLesson)] = []) -> [Self] {
        let projects = business.initiatives ?? []
        let blocked = Set(projects.filter { $0.stage == .preparing || $0.stage == .running }
            .flatMap(\.steps).filter { $0.status == .asking }.compactMap(\.question))
        var items = decisions.filter { $0.status == .open }.map { Self.question($0, blocked: blocked.contains($0.id)) }
        items += (business.routineNotices ?? []).filter { !$0.handled }.map(Self.failure)
        items += projects.filter { $0.stage == .deciding || phases.contains($0.id) }.map(Self.project)
        items += memories.filter { $0.pending && !$0.hidden }.map(Self.memory)
        items += lessons.filter(\.lesson.pending).map { Self.lesson($0.role, $0.lesson) }
        items += proposals.map(Self.proposal)
        // Swift's stable sort preserves input order when creation times coincide.
        return items.map { (event: $0, rank: $0.priority.rawValue, date: $0.date) }
            .sorted { ($0.rank, $0.date) < ($1.rank, $1.date) }.map(\.event)
    }
}

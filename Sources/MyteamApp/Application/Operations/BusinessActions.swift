import MyteamOperations
import Foundation
import MyteamCore

extension AppStore {
    static func period(_ date: Date = Date()) -> String { OperatingRecords.period(date) }
    static var daysLeft: Int { OperatingRecords.daysLeft(on: Date()) }
    func operatingMonth(_ key: String) -> OperatingMonth { records.month(key) }
    var thisMonth: OperatingMonth { operatingMonth(Self.period()) }
    var brief: DailyBrief { DailyBrief(month: thisMonth, active: active, withoutBackup: membersWithoutBackup, customers: customers, business: business, workspace: workspace, activity: conversations.activity) }

    /// A focus is skipped or handed out for the day, a proposal declined for the month.
    var todaysOptions: [DailyBrief.Focus] {
        let log = records
        return brief.focuses.filter { !log.contains(.skipped, for: $0.id) && !log.contains(.assigned, for: $0.id) }
    }

    // Keep due customers and pending approvals ahead of discretionary project planning.
    func planningOptions(_ list: [DailyBrief.Focus]) -> [DailyBrief.Focus] {
        guard business.level(.products, for: Role.secretary.duty) != .none else { return [] }
        return Array(list.prefix { $0.canPrioritize }.prefix(12))
    }

    func review(for list: [DailyBrief.Focus]) -> DailyBrief.Advice? {
        guard let review = briefReview, review.day == OperatingRecords.day(),
              review.options == planningOptions(list) else { return nil }
        return review.advice
    }

    var focus: DailyBrief.Focus? {
        let list = todaysOptions
        return review(for: list)?.chosen ?? list.first
    }

    func planToday() {
        let options = planningOptions(todaysOptions)
        guard live, !locked, !planningBrief, !options.isEmpty else { return }
        let day = OperatingRecords.day()
        let model = groupFilter == nil ? secretaryModel : preferredSecretaryModel ?? defaultSecretaryModel
        planningBrief = true
        runCoordinator.enqueueSecretary(UUID()) { [weak self] _ in
            guard let self else { return }
            defer { self.planningBrief = false }
            @MainActor func current() -> Bool {
                !Task.isCancelled && self.live && !self.locked && day == OperatingRecords.day() &&
                    self.planningOptions(self.todaysOptions) == options
            }
            guard current() else { return }
            do {
                let advice = try await self.runCoordinator.prioritize(options, using: model, host: self)
                guard current() else { return }
                self.briefReview = (day, options, advice)
            } catch {
                if current() { self.warning = error.localizedDescription }
            }
        }
    }

    func assigned(_ focus: DailyBrief.Focus) -> Bool { records.contains(.assigned, for: focus.id) }
    var proposals: [DailyBrief.Proposal] {
        DailyBrief.proposals(withoutBackup: membersWithoutBackup).filter { !records.contains(.declined, for: $0.id) }
    }

    func skip(_ focus: DailyBrief.Focus) { choose(focus.id, .skipped) }
    func decline(_ proposal: DailyBrief.Proposal) { choose(proposal.id, .declined) }
    private func choose(_ id: String, _ decision: OperatingRecords.Decision) {
        guard canEditTeam else { return }
        try? commit { $0.record(decision, for: id) }
    }

    func saveMonth(_ month: OperatingMonth, key: String) throws {
        guard canEditTeam else { throw ClientError("当前无法编辑经营数据。") }
        try commit { try $0.saveMonth(month, key: key) }
    }

    func saveCustomer(_ customer: Customer) throws {
        guard canEditTeam else { throw ClientError("当前无法编辑客户。") }
        try commit { try $0.saveCustomer(customer) }
    }

    func removeCustomer(_ customer: Customer) {
        guard canEditTeam else { return }
        try? commit { $0.removeCustomer(customer.id) }
    }

    func updateBusiness(_ change: (inout Business) throws -> Void) throws {
        guard canEditTeam else { throw ClientError("当前无法编辑经营记录。") }
        try commit { try $0.updateBusiness(change) }
    }

    func edit(_ change: (inout Business) -> Void) {
        do { try updateBusiness(change) } catch { warning = error.localizedDescription }
    }

    /// The company's knowledge and the records this job may see, as they are now.
    func companyBackground(for role: Role, task: Assignment, onDemand: Bool = false) throws -> String {
        let query = task.instruction + (task.context ?? "")
        let base = try Governance.background(for: role, task: query, business: business, customers: customers, month: thisMonth,
                                             company: onDemand ? [] : workspace.companyMemories(for: role.duty), relevantOnly: true)
        let known = preflightBackground(for: role, task: task)
        guard task.memoryDemand != .continuation else { return base + known }
        if role.duty == "财务", business.level(.accounts, for: role.duty) != .none,
           ["记忆用量", "记忆消耗", "记忆调用", "记忆命中", "token"].contains(where: query.lowercased().contains) {
            let rows = business.memoryReport(members: workspace.employees)
            return base + "\n近28天最近1000次内的成功单次任务，token为整次用量，命中仅表示搜到记录。\n" + (rows.isEmpty ? "暂无记录" : rows.joined(separator: "\n")) + known
        }
        let excerpts = onDemand ? "" : workspace.resourceBackground(for: role, business: business, task: query)
        return base + excerpts + workspace.deviceBackground(for: role, task: query) + known
    }

    /// Everything that waits for the user, shown as one number.
    var attentionEvents: [AttentionEvent] {
        AttentionEvent.pending(decisions: workspace.openDecisions, business: business, proposals: proposals,
                               phases: Set(projects.filter { live && $0.needsCloseout }.map(\.id)), memories: live ? workspace.memories : [],
                               lessons: live ? workspace.pendingLessons : [])
    }
    var awaiting: Int { attentionEvents.count }
}

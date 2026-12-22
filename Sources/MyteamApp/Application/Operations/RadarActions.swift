import MyteamOperations
import MyteamRoutines
import Foundation
import MyteamCore

/// Customer radar: sales reads public posts and scores them; the user decides and replies in person.
extension DemoStore {
    func showRadar() { navigation.openRadar() }
    var radar: Radar { business.radar ?? Radar() }
    var radarRoutine: Routine? { radar.routine.flatMap { id in routines.first { $0.id == id } } }

    /// Sales does the work; marketing when there is no sales member.
    var radarMember: Role? {
        let team = workspace.employees.filter { $0 != .secretary }
        return team.first { $0.duty == "销售" } ?? team.first { $0.duty == "市场" }
    }

    /// Why nothing can be handed out right now, or nil.
    var radarBlocked: String? {
        guard live else { return "示例团队不能派活，请先打开你的团队。" }
        guard let member = radarMember else { return "团队里还没有销售成员。先招一位销售，再让 TA 看线索。" }
        guard let state = workspace.roles[member], !state.isCached else { return "\(member.shortName)在缓存区。" }
        guard status[state.engine] == "已登录" else { return "请先登录 \(state.engine.rawValue)。" }
        return nil
    }

    /// Keywords and whether sales sweeps every day. The routine follows the keywords.
    func saveRadar(keywords: String, excluded: String, daily: Bool) throws {
        guard canEditTeam else { throw ClientError("当前无法编辑客户。") }
        var next = radar
        (next.keywords, next.excluded) = (Radar.words(keywords), Radar.words(excluded))
        let current = radarRoutine
        if daily {
            guard live else { throw ClientError("示例团队不能设置每日任务。") }
            guard let member = radarMember else { throw ClientError("团队里还没有销售成员，不能每天汇总。") }
            let routine = next.routine(for: member, current: current)
            next.routine = routine.id
            try commit { archive in
                try archive.saveRoutine(routine, source: nil)
                archive.business?.radar = next
            }
        } else {
            next.routine = nil
            try updateBusiness { book in
                if let current { book.routines?.removeAll { $0.id == current.id } }
                book.radar = next
            }
        }
    }

    /// What the user pasted: links or a copied search result page.
    func reviewLeads(_ material: String) throws {
        let text = material.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ClientError("请先粘贴链接或搜索结果。") }
        try handRadar(radar.reviewTask(text))
    }

    func draftReply(_ lead: Lead) throws { try handRadar(Radar.replyTask(lead)) }

    private func handRadar(_ task: String) throws {
        if let reason = radarBlocked { throw ClientError(reason) }
        guard !locked, plan == nil, let member = radarMember, let state = workspace.roles[member] else { throw ClientError("当前无法派发，请稍后再试。") }
        _ = try context(for: state)
        try dispatchRuns { archive in
            let runs = archive.projects.submit(task, to: member, automatic: true, web: true)
            guard !runs.isEmpty || archive.projects.roles[member]?.pending.isEmpty == false else { throw ClientError("\(member.shortName)暂时不能接任务。") }
            return runs
        }
    }

    /// A customer that keeps the source link. Returns its id so the page can show it.
    @discardableResult
    func addLead(_ lead: Lead) throws -> UUID {
        guard canEditTeam else { throw ClientError("当前无法编辑客户。") }
        if let known = lead.customer, customers.contains(where: { $0.id == known }) { return known }
        let customer = Radar.customer(from: lead)
        try commit { archive in
            try archive.saveCustomer(customer)
            guard var radar = archive.business?.radar, let i = radar.leads.firstIndex(where: { $0.id == lead.id }) else { return }
            (radar.leads[i].status, radar.leads[i].customer) = (.added, customer.id)
            archive.business?.radar = radar
        }
        return customer.id
    }

    func ignoreLead(_ lead: Lead) {
        edit { book in
            var radar = book.radar ?? Radar()
            radar.ignore(lead.id)
            book.radar = radar
        }
    }
}

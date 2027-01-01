import MyteamOperations
import MyteamRoutines
import Foundation
import MyteamCore
import MyteamRadar

/// Customer radar: sales reads public posts and scores them; the user decides and replies in person.
extension AppStore {
    func showRadar() { if canOpen(.customers) { navigation.openRadar() } }
    var radar: Radar { business.radar ?? Radar() }
    /// The daily search of versions before batch search, until the settings are saved again.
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

    /// Keywords, the terms sales tuned, and whether Myteam searches every day. The daily search of older
    /// versions was a routine in which sales searched by itself; saving retires it.
    func saveRadar(keywords: String, excluded: String, queries: String, daily: Bool) throws {
        guard canEditTeam else { throw ClientError("当前无法编辑客户。") }
        if daily { guard live else { throw ClientError("示例团队不能每天搜索。") } }
        var next = radar
        (next.keywords, next.excluded) = (Radar.words(keywords), Radar.words(excluded))
        let terms = Radar.words(queries)
        next.queries = terms.isEmpty ? nil : terms
        next.daily = daily ? true : nil
        let old = next.routine
        next.routine = nil
        try updateBusiness { book in
            if let old { book.routines?.removeAll { $0.id == old } }
            book.radar = next
        }
    }

    var radarSources: [CollectRequest.Source] { sources.radarSources }
    var radarSearching: Bool { sources.radarSearching }

    /// Searches every term on every source, keeps what the radar has not seen, and hands it to sales to judge.
    /// Returns a line for the page. `automatic` is the daily search: it stays quiet when there is nothing new.
    @discardableResult
    func searchRadar(automatic: Bool = false, now: Date = Date()) async -> String? {
        if let reason = radarBlocked { if !automatic { warning = reason }; return nil }
        let before = radar
        guard !before.terms.isEmpty else { if !automatic { warning = "请先在「设置」里填关键词。" }; return nil }
        let list = radarSources
        guard let result = await sources.search(before.requests(sources: list), since: before.since(now)) else { return nil }
        let found = radar.fresh(result.hits)
        // The round counts even when a source refused, so a broken key does not retry all day.
        try? updateBusiness { book in
            var current = book.radar ?? Radar()
            current.count(now)
            book.radar = current
        }
        let missing = result.problems.isEmpty ? "" : "（未查全：" + result.problems.joined(separator: "；") + "）"
        guard !found.isEmpty else {
            let line = "这一轮没有新内容\(missing)。可以换几种说法，或让销售调整搜索词。"
            if !automatic { warning = line }
            return line
        }
        do {
            let batch = Radar.batch(found)
            try handRadar(radar.searchTask(found: batch.count, total: found.count, sources: list, problems: result.problems), material: batch)
        } catch {
            if !automatic { warning = error.localizedDescription }
            return nil
        }
        return "搜到 \(found.count) 条新内容，已交给\(radarMember?.shortName ?? "销售")判断\(missing)。"
    }

    /// Called with the routines' minute clock: sales picks terms when there are none, Myteam searches at 9:00
    /// and again after sales tuned the terms, at most three rounds a day.
    func radarTick(_ now: Date = Date()) {
        guard live, !radarSearching, radarBlocked == nil, let step = radar.next(now) else { return }
        switch step {
        case .plan: try? planRadar(now)
        case .search: Task { await searchRadar(automatic: true, now: now) }
        }
    }

    /// Asks sales for search terms. The first round starts by itself once they are filed.
    func planRadar(_ now: Date = Date()) throws {
        try handRadar(radar.planTask(sources: radarSources))
        try updateBusiness { book in
            var current = book.radar ?? Radar()
            current.planned = now
            book.radar = current
        }
    }

    /// Turns the automatic radar on and takes its first step now.
    func startRadar() throws {
        if let reason = radarBlocked { throw ClientError(reason) }
        try updateBusiness { book in
            var current = book.radar ?? Radar()
            // The daily routine of older versions searched by itself; the automatic radar replaces it.
            if let old = current.routine { book.routines?.removeAll { $0.id == old } }
            (current.daily, current.routine) = (true, nil)
            book.radar = current
        }
        radarTick()
    }

    /// Sources sales asked for that still have no key.
    var radarWanted: [(source: CollectRequest.Source, reason: String)] {
        Radar.openable.compactMap { source in
            guard !keyedSources.contains(source), let reason = radar.wanted?[source.rawValue] else { return nil }
            return (source, reason)
        }
    }

    /// Saves the key the user just got and drops the request.
    func saveRadarKey(_ key: String, for source: CollectRequest.Source) throws {
        try sources.save(key.trimmingCharacters(in: .whitespacesAndNewlines), for: source)
        try? updateBusiness { book in
            book.radar?.wanted?[source.rawValue] = nil
            if book.radar?.wanted?.isEmpty == true { book.radar?.wanted = nil }
        }
    }

    /// What the user pasted: links or a copied search result page.
    func reviewLeads(_ material: String) throws {
        let text = material.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ClientError("请先粘贴链接或搜索结果。") }
        try handRadar(radar.reviewTask(text))
    }

    func draftReply(_ lead: Lead) throws { try handRadar(Radar.replyTask(lead)) }

    private func handRadar(_ task: String, material: [SearchHit] = []) throws {
        if let reason = radarBlocked { throw ClientError(reason) }
        guard !locked, plan == nil, let member = radarMember, let state = workspace.roles[member] else { throw ClientError("当前无法派发，请稍后再试。") }
        _ = try context(for: state)
        try dispatchRuns { archive in
            let runs = archive.projects.submit(task, to: member, material: material, automatic: true, web: true)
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

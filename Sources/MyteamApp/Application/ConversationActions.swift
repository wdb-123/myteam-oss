import MyteamConversations
import Foundation
import MyteamCore

extension DemoStore {
    var catalog: [CatalogEntry] { conversations.catalog }
    var catalogBusy: Bool { conversations.catalogBusy }
    var catalogUnread: Set<Engine> { conversations.catalogUnread }
    var catalogMissing: Int { conversations.catalogMissing }
    var catalogProgress: (done: Int, total: Int)? { conversations.catalogProgress }

    func refreshCatalogForDisplay() async {
        do {
            if try await conversations.refresh() { await keepConversations(atMostEvery: 60) }
        } catch {
            if !Task.isCancelled { warning = "会话目录读取失败：\(error.localizedDescription)" }
        }
    }

    func loadCatalog() {
        do { try conversations.load() }
        catch { warning = "会话目录读取失败：\(error.localizedDescription)" }
    }

    func keepConversations(atMostEvery pause: TimeInterval = 0) async {
        guard canEditTeam, usesLocalFile, moving == nil, !restored else { return }
        do {
            try await conversations.sync(atMostEvery: pause) { self.canEditTeam && self.moving == nil && !self.restored }
        } catch {
            warning = "会话没有全部保存，下次会接着存：\(error.localizedDescription)"
            loadCatalog()
        }
    }

    func searchTalks(_ query: String) async -> [String: Int] { await conversations.searchTalks(query) }
    func savedTurns(of entry: CatalogEntry) -> [SavedTurn] { conversations.savedTurns(of: entry) }
    func directTurns(in project: String) async -> [ToolTurn] { await conversations.directTurns(in: project) }

    private func editCatalog(_ edit: ConversationCatalog.Edit) {
        guard !locked else { return }
        do { try conversations.apply(edit) }
        catch { warning = error.localizedDescription; loadCatalog() }
    }

    func choose(_ entries: [CatalogEntry], _ chosen: Bool) { editCatalog(.selection(entries.map(\.id), chosen)) }
    func setOwner(_ owner: String?, of entry: CatalogEntry) { editCatalog(.owner(entry.id, owner)) }
    func setProject(_ project: String?, of entry: CatalogEntry) { editCatalog(.project(entry.id, project)) }

    /// Commits distilled, redacted resources in one transaction. Full turns stay
    /// in the conversation index; agents receive only topic-matched summaries.
    func shareResources(_ items: [TeamResource]) -> String {
        guard live, !locked else { return "当前不可保存共享资料。" }
        do {
            let count = business.resources?.count ?? 0
            var next = business
            let allowed = items.filter { item in
                next.level(.talks, for: item.duty) != .none &&
                    (item.sessionID.map { next.excludedSessions?.contains($0) != true } ?? true)
            }
            let skipped = items.count - allowed.count
            try next.shareResources(allowed)
            if next != business { try updateBusiness { $0 = next } }
            return "新增 \(max(0, (next.resources?.count ?? 0) - count)) 条，跳过 \(skipped) 条受限资料。重复资料不重复投递，已停用项保持停用。"
        } catch { return "共享资料没有保存，\(error.localizedDescription)" }
    }

    func timeline(in project: String) async -> [TimelineEntry] {
        let direct = await directTurns(in: project), team = workspace
        guard !Task.isCancelled else { return [] }
        return await Task.detached(priority: .userInitiated) { team.timeline(in: project, direct: direct) }.value
    }

    func openMemory(_ project: String? = nil) {
        if project != nil { infoTab = "notes" }
        expandedRole = nil
        memoryProject = project ?? memoryProject ?? workspace.memoryProjects.first
        navigate(to: .memory)
    }

    /// Every change the user makes to the shared records goes through here.
    func curate(_ change: (inout Workspace) throws -> Void) {
        guard canEditTeam else { return }
        do { try commit { try change(&$0.projects) } }
        catch { warning = error.localizedDescription }
    }
}

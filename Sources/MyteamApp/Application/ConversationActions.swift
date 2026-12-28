import MyteamConversations
import Foundation
import MyteamCore

extension AppStore {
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

    /// Commits distilled, redacted extracts as shared memories in one transaction. Full turns stay
    /// in the conversation index; members are given only the extracts that bear on their task.
    func shareResources(_ items: [TeamResource]) -> String {
        guard live, !locked else { return "当前不可保存共享记忆。" }
        let allowed = items.filter { item in
            business.level(.talks, for: item.duty) != .none && (item.sessionID.map { business.excludedSessions?.contains($0) != true } ?? true)
        }
        var added = 0
        do { try commit { added = $0.projects.share(allowed) } }
        catch { return "共享记忆没有保存，\(error.localizedDescription)" }
        return "新增 \(added) 条共享记忆，跳过 \(items.count - allowed.count) 条受限内容。重复内容只存一份，已归档的保持归档。"
    }

    func timeline(in project: String) async -> [TimelineEntry] {
        let direct = await directTurns(in: project), team = workspace
        guard !Task.isCancelled else { return [] }
        return await Task.detached(priority: .userInitiated) { team.timeline(in: project, direct: direct) }.value
    }

    func openMemory(_ project: String? = nil) {
        if project != nil { infoTab = "notes" }
        employees.expandedRole = nil
        employees.memoryProject = project ?? employees.memoryProject ?? workspace.memoryProjects.first
        navigate(to: .memory)
    }

    /// Every change the user makes to the shared records goes through here.
    func curate(_ change: (inout Workspace) throws -> Void) {
        guard canEditTeam else { return }
        do { try commit { try change(&$0.projects) } }
        catch { warning = error.localizedDescription }
    }
}

extension AppStore {
    func previewImport() async throws -> FirstImport {
        guard usesLocalFile, canEditTeam else { throw ClientError("请先打开可编辑的本机团队。") }
        async let scan: Set<String> = Task.detached(priority: .utility) {
            try MacProjectFiles.discovered(home: FileManager.default.homeDirectoryForCurrentUser)
        }.value
        try await conversations.sync(atMostEvery: 30) { self.canEditTeam && self.moving == nil && !self.restored }
        let local = try await scan
        var guest = Set<String>(), notes = [String]()
        if let cage = CageRuntime.locate() {
            do {
                guest = try await cage.importRoots()
                notes.append(guest.isEmpty ? "Cage 未共享工程。" : "确认后读取 Cage 当前账号在所选共享工程的最近问答。")
            } catch { notes.append(error.localizedDescription) }
        } else { notes.append("未安装 Cage，可稍后补导。") }
        if !catalogUnread.isEmpty { notes.append("部分会话无法读取，请检查工具权限。") }
        let sessions = catalog, excluded = business.excludedSessions ?? []
        let listed = local.union(boundProjects).union(sharedProjects)
        return await Task.detached(priority: .utility) { [guest, notes] in
            FirstImport(roots: listed, sessions: sessions, excluded: excluded, guest: guest, notice: notes.joined(separator: " "))
        }.value
    }

    func finishImport(_ preview: FirstImport, selected: Set<String>) async throws -> String {
        guard canEditTeam, usesLocalFile, moving == nil, !restored else { throw ClientError("当前无法导入。") }
        let roots = sharedProjects.intersection(selected)
        let guest = preview.guest.intersection(roots)
        var data: Data?, warning = ""
        if !guest.isEmpty, let cage = CageRuntime.locate() {
            do { data = try await cage.importHistory(guest) }
            catch { warning = " Cage 读取失败，可重试。\(error.localizedDescription)" }
        }
        guard canEditTeam, moving == nil, !restored, roots.isSubset(of: sharedProjects) else { throw ClientError("项目授权已变化，请重新扫描。") }
        guard let db = database else { throw ClientError("团队库未打开。") }
        let excluded = business.excludedSessions ?? []
        let (notes, skipped) = try await Task.detached(priority: .utility) { [data] in
            let skipped = try data.map { try CageHistory.save($0, roots: guest, database: db, excluded: excluded) } ?? 0
            return (try FirstImport.notes(database: db, projects: roots, excluded: excluded), skipped)
        }.value
        guard canEditTeam, moving == nil, !restored, roots.isSubset(of: sharedProjects) else { throw ClientError("导入中断，请重新检查项目。") }
        if data != nil { loadCatalog() }
        let count = try commit { archive in
            archive.projects.importNotes(notes, excluded: archive.business?.excludedSessions ?? [])
        }
        if skipped > 0 { warning += " Cage 跳过 \(skipped) 条敏感或过长的记录。" }
        return "已共享 \(roots.count) 个项目，新增 \(count) 条记忆。" + warning
    }
}

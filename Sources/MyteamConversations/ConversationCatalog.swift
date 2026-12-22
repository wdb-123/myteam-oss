import Foundation
import Observation
import MyteamCore

/// Tracks one workbench's index and scan progress, independent of chat and navigation.
@MainActor @Observable
package final class ConversationCatalog {
    private let database: TeamDatabase?
    private let includeLocalHistory: Bool
    private let scanner: SessionCatalog
    @ObservationIgnored private var cleaned = Set<String>()
    @ObservationIgnored private var currentScan: Task<Void, Error>?

    package init(database: TeamDatabase?, includeLocalHistory: Bool, scanner: SessionCatalog = SessionCatalog()) {
        self.scanner = scanner
        self.database = database
        self.includeLocalHistory = includeLocalHistory
    }

    package private(set) var activity = DailyBrief.ProjectActivity()
    package private(set) var catalog: [CatalogEntry] = [] {
        didSet { activity = DailyBrief.ProjectActivity(catalog) }
    }
    package private(set) var catalogBusy = false
    package private(set) var catalogUnread: Set<Engine> = []
    /// On Codex's own list, but not readable.
    package private(set) var catalogMissing = 0
    /// How many of the conversations that have something new are read.
    package private(set) var catalogProgress: (done: Int, total: Int)?
    package private(set) var catalogChecked: Date?
    private enum Found { case talk(ToolSession, [SavedTurn]), progress(Int, Int) }

    @ObservationIgnored private var catalogRevision = 0
    /// Ignore a background read that raced with an edit or an incremental scan.
    package func refresh() async throws -> Bool {
        guard let database, !catalogBusy else { return false }
        let revision = catalogRevision
        let fresh = try await Task.detached(priority: .userInitiated) { try database.catalog() }.value
        guard !Task.isCancelled, revision == catalogRevision, !catalogBusy else { return false }
        if fresh != catalog { catalog = fresh }
        return true
    }

    package func load() throws {
        guard let database else { return }
        catalogRevision += 1
        catalog = try database.catalog()
    }

    /// Keeps the text of the user's own conversations in all three tools, so that a clean-up there loses nothing.
    /// Reading happens in the background; each conversation is stored as soon as it has been read.
    package func sync(atMostEvery pause: TimeInterval, canWrite: @escaping @MainActor () -> Bool) async throws {
        guard includeLocalHistory, let database, canWrite(), !Task.isCancelled else { return }
        // A task dispatched at launch joins the scan instead of reading an empty index.
        if let currentScan { return try await currentScan.value }
        if let catalogChecked, Date().timeIntervalSince(catalogChecked) < pause { return }
        let task = Task { try await self.scan(database, canWrite: canWrite) }
        currentScan = task
        defer { currentScan = nil }
        try await task.value
    }

    private func scan(_ database: TeamDatabase, canWrite: @MainActor () -> Bool) async throws {
        guard canWrite() else { return }
        catalogBusy = true
        defer { (catalogBusy, catalogProgress) = (false, nil) }
        if catalog.isEmpty { try load() }
        let known = catalog.map(\.session)
        let (found, pipe) = AsyncStream.makeStream(of: Found.self)
        let kept = SavedTalks(database.file)
        let scanner = self.scanner
        let reading = Task.detached(priority: .utility) {
            let result = scanner.scan(known: known, keep: { pipe.yield(.talk($0, $1)) }, saved: kept.turns, progress: { pipe.yield(.progress($0, $1)) })
            pipe.finish()
            return result
        }
        defer { reading.cancel() }
        // Clean old rows once, even when the original tool is no longer installed.
        // Do not mark missing sources as current or grant access to them.
        for old in known where !old.upToDate && !cleaned.contains(old.id) {
            guard !Task.isCancelled, canWrite() else { return }
            try await Task.detached(priority: .utility) { try database.tidy(old.id) }.value
            cleaned.insert(old.id)
        }
        var shown = Date()
        var changed = false
        for await item in found {
            guard !Task.isCancelled, canWrite() else { return }
            switch item {
            case .talk(let session, let turns):
                try await Task.detached(priority: .utility) { try database.keep(session, turns) }.value
                changed = true
            case .progress(let done, let total): catalogProgress = (done, total)
            }
            // The numbers on the page grow along.
            if Date().timeIntervalSince(shown) > 3 { try load(); shown = Date() }
        }
        let (sessions, unread, missing, parts) = await reading.value
        guard !Task.isCancelled, canWrite() else { return }
        if changed || catalogChecked == nil {
            try database.unite(parts)
            let projects = await Task.detached(priority: .utility) { kept.projects(sessions) }.value
            guard !Task.isCancelled, canWrite() else { return }
            try database.guess(projects)
            try load()
        }
        (catalogUnread, catalogMissing) = (unread, missing)
        catalogChecked = Date()
    }

    package enum Edit {
        case selection([String], Bool)
        case owner(String, String?)
        case project(String, String?)
    }

    package func apply(_ edit: Edit) throws {
        guard let database else { return }
        switch edit {
        case let .selection(ids, chosen): try database.choose(ids, chosen)
        case let .owner(id, owner): try database.assign(id, owner: owner)
        case let .project(id, project): try database.assign(id, project: project)
        }
        try load()
    }

    package func searchTalks(_ query: String) async -> [String: Int] {
        guard let file = database?.file else { return [:] }
        return await Task.detached(priority: .userInitiated) { SavedTalks(file).search(query) }.value
    }

    package func branchTranscript(of entry: CatalogEntry) async throws -> BranchTranscript {
        guard let database else { return BranchTranscript(local: []) }
        let resolve = includeLocalHistory && entry.session.engine == .codex
        let reading = Task.detached(priority: .userInitiated) {
            let turns = try database.savedTurns(of: entry.id)
            if resolve { return try ToolHistory.shared.codexBranch(id: entry.session.session, local: turns) }
            return BranchTranscript(local: turns)
        }
        return try await withTaskCancellationHandler { try await reading.value } onCancel: { reading.cancel() }
    }

    package func savedTurns(of entry: CatalogEntry) -> [SavedTurn] { (try? database?.savedTurns(of: entry.id)) ?? [] }

    /// What the user did in Codex, Cursor and Claude Code themselves, plus what came along from another computer.
    /// Session files are large, so they are read in the background.
    package func directTurns(in project: String) async -> [ToolTurn] {
        let database = self.database
        let moved = await Task.detached(priority: .userInitiated) { (try? database?.movedTurns(in: project)) ?? [] }.value
        guard !Task.isCancelled else { return [] }
        guard includeLocalHistory, let database else { return moved }
        let talks = SavedTalks(database.file)
        return await Task.detached(priority: .utility) { ToolHistory.merge([moved, ToolHistory.shared.turns(in: project, saved: talks.turns)]) }.value
    }

}

import Observation
import Foundation
import MyteamCore

/// A transfer never replaces the open database. Only open(_:) adopts a staged snapshot.
@MainActor @Observable
package final class TeamTransfer {
    private let database: TeamDatabase?
    private let includeLocalHistory: Bool
    package private(set) var moving: String?
    package private(set) var restored = false

    package init(database: TeamDatabase?, includeLocalHistory: Bool) {
        self.database = database
        self.includeLocalHistory = includeLocalHistory
    }

    package static func open(_ storage: URL, starterTeam: Bool = false) throws -> (TeamDatabase, Archive) {
        try Migration.adoptPending(for: storage)
        let database = try TeamDatabase(url: storage)
        let folder = storage.deletingLastPathComponent()
        let legacy = ["workspace-v2.json", "workspace-v1.json"]
            .map { folder.appendingPathComponent($0) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
        return (database, try database.load(legacy: legacy, starterTeam: starterTeam))
    }

    package func backup(to url: URL) throws {
        guard let database else { throw ClientError("未打开团队数据库。") }
        try database.backup(to: url)
    }

    package func pack(to url: URL, workspace: Workspace, business: Business,
                      directTurns: (String) async -> [ToolTurn]) async throws -> (Migration.Summary, Bool) {
        guard let database, moving == nil else { throw ClientError("现在无法打包。") }
        moving = "正在打包…"
        defer { moving = nil }
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("myteam-team-\(UUID().uuidString).sqlite3")
        defer { try? FileManager.default.removeItem(at: copy) }
        try backup(to: copy)
        var projects: [String: [ToolTurn]] = [:]
        for path in Set(workspace.roles.values.compactMap(\.directory) + workspace.memoryProjects) where FileManager.default.fileExists(atPath: path) {
            projects[path] = await directTurns(path)
        }
        // The Codex conversations members grew out of may belong to another folder.
        for member in workspace.roles.values where includeLocalHistory {
            guard let path = member.directory, let known = projects[path], let source = member.linkedSource else { continue }
            projects[path] = await Task.detached(priority: .utility) { ToolHistory.merge([known, ToolHistory.shared.turns(codexSession: source)]) }.value
        }
        let content = projects, vault = try database.hasVault
        let media = (business.campaigns ?? []).flatMap { $0.assets ?? [] }, routines = business.routines ?? []
        let result = try await Task.detached(priority: .utility) { try Migration.pack(team: copy, projects: content, media: media, routines: routines, to: url) }.value
        return (result, vault)
    }

    package func restore(_ package: URL, into folder: URL) async throws -> Migration.Summary {
        guard let database, moving == nil else { throw ClientError("现在无法恢复。") }
        moving = "正在恢复…"
        defer { moving = nil }
        let waiting = Migration.pending(for: database.file)
        let staging = waiting.deletingLastPathComponent().appendingPathComponent(".myteam-restoring-\(UUID()).sqlite3")
        let fm = FileManager.default
        defer { try? fm.removeItem(at: staging) }
        let result = try await Migration.restore(package, into: folder, database: staging)
        // A failed second import must leave the first pending team intact.
        if fm.fileExists(atPath: waiting.path) {
            _ = try fm.replaceItemAt(waiting, withItemAt: staging)
        } else {
            try fm.moveItem(at: staging, to: waiting)
        }
        restored = true
        return result
    }
}

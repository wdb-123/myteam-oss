import Foundation
import MyteamCore

struct LocalProjectRequest: Identifiable {
    let id = UUID()
    let member: Role
    var query = ""
}

/// Only the application service has a database connection. The view receives
/// a value and whether conversation evidence was available.
struct ProjectCatalog: Sendable {
    private let database: TeamDatabase?
    init(database: TeamDatabase?) { self.database = database }

    func scan(home: URL, extra: [URL], sessions: [CatalogEntry], team: Workspace,
              book: Business) async throws -> (LocalProjectIndex, Bool) {
        let events = team.events
        let working = team.roles.values.compactMap(\.directory)
        let job = Task.detached(priority: .utility) {
            var inventory = try LocalProjectIndex.scan(home: home, extra: extra, working: working, sessions: sessions, business: book)
            guard let database else { return (inventory, false) }
            do {
                try inventory.crossCheck(database: database, catalog: sessions, events: events, business: book)
                return (inventory, true)
            } catch is CancellationError { throw CancellationError() }
            catch { return (inventory, false) }
        }
        return try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
    }

    func discover(sessions: [CatalogEntry], events: [GroupEvent], book: Business) async throws -> ProductDiscovery {
        guard let database else { throw ClientError("请在真实工作台打开项目。") }
        let task = Task.detached(priority: .utility) {
            try ProductDiscovery(database: database, catalog: sessions, events: events, business: book)
        }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }
}

extension DemoStore {
    func discoverProducts() async throws -> ProductDiscovery {
        try await projectCatalog.discover(sessions: catalog, events: workspace.events, book: business)
    }

    func scanLocalProjects(extra: [URL]) async throws -> (LocalProjectIndex, Bool) {
        await keepConversations(atMostEvery: 30)
        while catalogBusy { try await Task.sleep(for: .milliseconds(150)) }
        try Task.checkCancellation()
        return try await projectCatalog.scan(home: searchHome, extra: extra, sessions: catalog, team: workspace, book: business)
    }
}

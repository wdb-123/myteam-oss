import MyteamMigration
import Foundation
import MyteamCore

/// Keeps AppStore's UI-facing mutations separate from database scheduling.
///
/// Calls are ordered by `tail`, while the actual SQLite transaction runs on the
/// DatabaseWriteQueue actor. A failed write locks further edits so the in-memory
/// archive cannot continue drifting away from the durable copy.
@MainActor
final class StorePersistence {
    let database: TeamDatabase
    private var failed = false
    private let queue: DatabaseWriteQueue
    private var tail: Task<Void, Never>?
    private(set) var durable: Archive

    init(storage: URL) throws {
        (database, durable) = try TeamTransfer.open(storage, starterTeam: storage == AppStore.localFile)
        queue = DatabaseWriteQueue(database: database)
    }

    func enqueue(_ state: Archive, adding files: [ChatFile] = [], onFailure: @escaping (Error, Archive) -> Void) {
        let previous = tail
        tail = Task { [queue] in
            await previous?.value
            // These snapshots were derived from the failed state. Only reopening
            // the store can establish a new durable baseline.
            guard !failed else { return }
            do {
                try await queue.save(state, adding: files)
                durable = state
            } catch {
                failed = true
                onFailure(error, durable)
            }
        }
    }

    func flush() async {
        await tail?.value
    }
}

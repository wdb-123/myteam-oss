import Foundation

/// Serializes database snapshots away from the main actor.
///
/// A snapshot contains the complete in-memory archive, so intermediate snapshots
/// may be queued safely. TeamDatabase keeps its own revision and append-only checks
/// while this actor guarantees that saves reach it in order.
public actor DatabaseWriteQueue {
    private let database: TeamDatabase

    public init(database: TeamDatabase) {
        self.database = database
    }

    public func save(_ state: Archive, adding files: [ChatFile] = []) throws {
        try database.save(state, adding: files)
    }
}

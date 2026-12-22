import Foundation
import MyteamCore

func checkWriteLock() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("myteam-write-lock-" + UUID().uuidString).path
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("myteam-lock-root-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let first = try await ProjectWriteLock.acquire(directory: directory, timeout: .seconds(1), root: root)
    do {
        _ = try await ProjectWriteLock.acquire(directory: directory, timeout: .milliseconds(150), root: root)
        fatalError("a second writer acquired the same project lock")
    } catch is CancellationError {
        fatalError("lock check was cancelled")
    } catch {
        // The second process must wait until the first owner releases the lock.
    }
    first.release()
    let second = try await ProjectWriteLock.acquire(directory: directory, timeout: .seconds(1), root: root)
    second.release()
    print("PASS: project write lock")
}

@MainActor func checkDatabaseWriteQueue() async throws {
    let folder = try makeDatabaseTestFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("team.sqlite3")
    let database = try TeamDatabase(url: file)
    var state = try database.load()
    state.projectDraft = "后台保存检查"
    var form = EmployeeForm()
    form.name = "队列成员"
    form.job = "开发"
    _ = try state.projects.upsert(form)
    let queue = DatabaseWriteQueue(database: database)
    try await queue.save(state)
    let loaded = try database.load()
    expect(loaded.projectDraft == "后台保存检查", "database write queue persists an ordered snapshot")
    var invalid = state
    invalid.projects = Workspace(live: true)
    do {
        try await queue.save(invalid)
        fatalError("an invalid background snapshot was accepted")
    } catch {
        // The queue remains usable after a failed snapshot.
    }
    state.projectDraft = "失败后恢复"
    try await queue.save(state)
    let recovered = try database.load()
    expect(recovered.projectDraft == "失败后恢复", "background queue recovers after a failed snapshot")
    print("PASS: background database write queue")
}

@MainActor func checkDatabaseConcurrency() throws {
    let folder = try makeDatabaseTestFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("team.sqlite3")
    let first = try TeamDatabase(url: file)
    let second = try TeamDatabase(url: file)
    var left = try first.load(), right = try second.load()
    left.projectDraft = "窗口一"
    try first.save(left)
    right.projectDraft = "窗口二"
    do {
        try second.save(right)
        fatalError("a stale window overwrote a newer snapshot")
    } catch {
        // The stale writer must reload before retrying.
    }
    right = try second.load()
    expect(right.projectDraft == "窗口一", "a stale window observes the newer snapshot")
    right.projectDraft = "窗口二"
    try second.save(right)
    let final = try first.load()
    expect(final.projectDraft == "窗口二", "a reloaded window can save after conflict")
    print("PASS: multi-window database concurrency")
}

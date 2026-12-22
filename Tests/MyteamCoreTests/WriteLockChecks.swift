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

/// One message mentions two members, e.g. "@HR-大黄 @CTO-耿鬼 你们好啊".
/// A greeting must not take the project write lock, so neither member can fail on it.
func checkParallelMentionAccess() {
    let members = Array(Role.allCases.prefix(2))
    for member in members {
        guard Assignment(role: member, instruction: "你们好啊").isSmallTalk,
              Assignment(role: member, instruction: "@HR-大黄 @CTO-耿鬼 你们好啊 👋").isSmallTalk,
              Assignment(role: member, instruction: "谢谢，辛苦了！").isSmallTalk else {
            fatalError("a greeting to several members would ask for the project write lock")
        }
        for work in ["你好，帮我修一下登录页的 bug", "早点把首页改成深色", "把 README 写好", "在吗？把测试跑一下"] {
            guard !Assignment(role: member, instruction: work).isSmallTalk else { fatalError("real work ran read-only: \(work)") }
        }
    }
    print("PASS: greeting several members needs no project write lock")
}

/// Two members who both write the same project: the second queues, then runs.
func checkQueuedProjectWriters() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("myteam-write-queue-" + UUID().uuidString).path
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("myteam-lock-root-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let first = try await ProjectWriteLock.acquire(directory: directory, owner: "HR-大黄", timeout: .seconds(1), root: root)
    final class Heard: @unchecked Sendable { var holder: String?; var asked = false }
    let heard = Heard()
    let second = Task {
        try await ProjectWriteLock.acquire(directory: directory, owner: "CTO-耿鬼", timeout: .seconds(10), root: root) {
            heard.asked = true
            heard.holder = $0
        }
    }
    try await Task.sleep(for: .milliseconds(800))
    guard heard.asked, heard.holder == "HR-大黄" else { fatalError("the queued writer did not learn who holds the project") }
    first.release()
    let lock = try await second.value
    do {
        _ = try await ProjectWriteLock.acquire(directory: directory, owner: "秘书", timeout: .milliseconds(300), root: root)
        fatalError("a third writer acquired a held project lock")
    } catch let error as ClientError {
        guard error.localizedDescription.contains("CTO-耿鬼"), error.localizedDescription.contains("重试") else {
            fatalError("the busy message does not say who writes or what to do: \(error.localizedDescription)")
        }
    }
    lock.release()
    print("PASS: second project writer queues instead of failing")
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

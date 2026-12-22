import MyteamConversations
import Foundation
import MyteamCore

extension LaunchMyteam {
    @MainActor static func verifyPersistence(in directory: URL) async {
        let url = directory.appendingPathComponent("queue-failure.sqlite3")
        let session = try! StorePersistence(storage: url)
        var good = session.durable
        good.projectDraft = "已保存"
        var form = EmployeeForm()
        form.name = "测试成员"
        form.job = "开发"
        _ = try! good.projects.upsert(form)
        var invalid = good
        invalid.projects = Workspace(live: true)
        var later = good
        later.projectDraft = "不应写入"
        var failures = 0
        session.enqueue(good) { _, _ in fatalError("first write failed") }
        session.enqueue(invalid) { _, durable in
            failures += 1
            precondition(durable.projectDraft == good.projectDraft)
        }
        session.enqueue(later) { _, _ in fatalError("queued write was attempted after failure") }
        await session.flush()
        let reopened = try! StorePersistence(storage: url)
        precondition(failures == 1 && reopened.durable.projectDraft == good.projectDraft)
        let index = ConversationCatalog(database: reopened.database, includeLocalHistory: false)
        try! index.load()
        try! await index.sync(atMostEvery: 0) { false }
        precondition(index.catalog.isEmpty && !index.catalogBusy)
        print("PASS: failed snapshots stop later writes, reopening reads the last commit")
    }
}

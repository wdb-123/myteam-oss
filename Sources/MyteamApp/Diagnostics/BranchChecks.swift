import Foundation
import MyteamCore
import MyteamChat
import MyteamConversations

/// Exercise the slash palette, real dispatch/queue, CLI adapters and SQLite
/// together. No tool account, network, or user conversation is involved.
@MainActor enum BranchChecks {
    static func run(_ root: URL) async throws {
        let dir = root.appendingPathComponent("branch").resolvingSymlinksInPath()
        let url = dir.appendingPathComponent("team.sqlite3")
        let db = try TeamDatabase(url: url)
        try checkAncestry(dir)
        for engine in Engine.allCases {
            let session = try JSONDecoder().decode(ToolSession.self, from: JSONSerialization.data(withJSONObject: [
                "engine": engine.rawValue, "session": UUID().uuidString, "title": "source-\(engine.rawValue)",
                "folder": dir.path, "remote": false, "changed": 1, "exchanges": 3,
                "topics": [], "secret": false, "glimpse": [], "stamp": "r5 test"
            ]))
            try db.keep(session, [
                SavedTurn(key: "a", user: "password: dummy999", reply: "goal-\(engine.rawValue)", date: nil),
                SavedTurn(key: "b", user: "second", reply: "selected-answer", date: nil),
                SavedTurn(key: "c", user: "future-question", reply: "future-answer", date: nil)
            ])
        }
        let tool = dir.appendingPathComponent("mock")
        let before = UUID()
        func endpoint(_ id: UUID) throws {
            let value = id.uuidString.lowercased()
            let script = """
            #!/bin/sh
            set -eu
            printf '%s\\n' "$@" >> '\(dir.path)/\(value).args'
            cat >> '\(dir.path)/\(value).prompt'
            while [ "$#" -gt 0 ]; do
                if [ "$1" = --output-last-message ]; then
                    echo 'done-\(value)' > "$2"
                    echo '{"type":"thread.started","thread_id":"\(value)"}'
                    exit 0
                fi
                shift
            done
            echo '{"type":"result","subtype":"success","is_error":false,"session_id":"\(value)","result":"done-\(value)"}'
            """
            try script.write(to: tool, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        }
        func configure(_ store: AppStore) {
            store.locate = { _ in tool }
            store.signedIn = { _ in true }
            store.status = Dictionary(uniqueKeysWithValues: Engine.allCases.map { ($0, "已登录") })
        }
        func settle(_ store: AppStore, _ thread: UUID) async {
            for _ in 0..<300 where store.running { try? await Task.sleep(for: .milliseconds(25)) }
            precondition(store.workspace.runs.last?.outcome == .completed && store.workspace.runs.last?.thread == thread,
                         store.warning ?? "branch execution failed")
        }
        func read(_ thread: UUID, _ ext: String) throws -> String {
            try String(contentsOf: dir.appendingPathComponent(thread.uuidString.lowercased() + "." + ext), encoding: .utf8)
        }
        let store = AppStore(storage: url)
        configure(store)
        store.loadCatalog()
        var form = EmployeeForm()
        form.name = "接手测试"
        form.job = "开发"
        form.directory = dir.path
        let role = try store.saveEmployee(form)
        store.filterGroup(role)
        try endpoint(before)
        store.draft = "original-only"
        store.send()
        await settle(store, before)
        let original = store.workspace.groupEvents(for: role).map(\.id)
        precondition(store.inbox.pending == [.init(original.last!, .member(role.id))])
        store.filterGroup(nil)
        store.openMemberMessages(role)
        precondition(store.groupFilter == role && store.chat.unreadTarget == original.last!)
        store.inbox.read(original.last!)
        precondition(store.inbox.pending.isEmpty)
        precondition(store.catalog.count == 3)
        for entry in store.catalog {
            let transcript = try await store.conversations.branchTranscript(of: entry)
            let seed = transcript.history(through: 2)!
            for engine in Engine.allCases {
                let id = UUID()
                try endpoint(id)
                store.draft = "继续方案 /bra"
                precondition(store.handlePaletteKey(.confirm))
                store.draft += entry.session.title
                precondition(store.handlePaletteKey(.down) && store.handlePaletteKey(.confirm))
                guard let request = store.chat.branchRequest, case .catalog(let selected) = request.source,
                      selected.id == entry.id else { preconditionFailure("keyboard selected wrong branch") }
                store.beginBranch(request, through: 2, history: seed, role: role, choice: ModelChoice(engine: engine))
                precondition(store.draft == "继续方案" && store.draftReferences.isEmpty)
                store.send()
                store.draft = "followup-only"
                store.send()
                await settle(store, id)
                let args = try read(id, "args").lowercased()
                let prompt = try read(id, "prompt")
                precondition(args.components(separatedBy: id.uuidString.lowercased()).count == 2 && !args.contains(before.uuidString.lowercased()))
                precondition(prompt.contains("goal-" + entry.session.engine.rawValue) && prompt.contains("followup-only"))
                precondition(prompt.components(separatedBy: "selected-answer").count == 2)
                precondition(!prompt.contains("dummy999") && !prompt.contains("future-") && !prompt.contains("original-only"))
                precondition(store.workspace.roles[role]?.thread == before && store.workspace.groupEvents(for: role).map(\.id) == original)
                let branch = store.chat.activeBranch!
                let messages = store.workspace.branchEvents(branch.id)
                precondition(messages.count == 6)
                let replies = messages.filter { $0.run != nil }
                precondition(replies.count == 2 && store.inbox.pending == replies.map { .init($0.id, .branch(branch.id)) })
                store.filterGroup(nil)
                store.openUnread(store.inbox.pending[0])
                precondition(store.chat.activeBranch?.id == branch.id && store.chat.unreadTarget == replies[0].id)
                store.inbox.readAll()
                guard let firstReply = messages.compactMap(\.run).first else { preconditionFailure("missing branch reply") }
                let nested = store.workspace.branchTurns(through: firstReply)
                precondition(nested.count == 3 && nested.last?.user == "继续方案")
                store.leaveBranch()
            }
        }
        await store.waitForSaves()
        try await checkUnread(try db.load())
        let reopened = AppStore(storage: url)
        configure(reopened)
        precondition(reopened.workspace.chatBranches.count == 9)
        let last = reopened.workspace.chatBranches.first!
        let thread = reopened.workspace.runs.last!.thread!
        precondition(reopened.resumeBranch(last))
        reopened.draft = "after-reopen"
        reopened.send()
        await settle(reopened, thread)
        let args = try read(thread, "args")
        precondition(args.lowercased().components(separatedBy: thread.uuidString.lowercased()).count == 3)
        reopened.leaveBranch()
        try endpoint(before)
        reopened.draft = "back-to-original"
        reopened.send()
        await settle(reopened, before)
        let main = try read(before, "prompt")
        precondition(!main.contains("followup-only") && !main.contains("selected-answer"))
        let long = SavedTurn(key: "long", user: "start", reply: String(repeating: "长", count: 50000) + "last-word", date: nil)
        let clipped = BranchHistory([long][...])!
        precondition(clipped.clipped && clipped.exchanges.last!.reply.hasSuffix("last-word"))
        await reopened.waitForSaves()
        print("PASS: /branch 3 × 3 CLI handoffs, cutoff, redaction, queue, nested fork, restart and original thread")
    }
}


@MainActor private func checkUnread(_ state: Archive) async throws {
    let name = "myteam.inbox.test." + UUID().uuidString
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }
    let inbox = MessageInbox(defaults: defaults)
    var sounds = 0
    inbox.notify = { _, play in if play { sounds += 1 } }
    inbox.restore(from: state)
    precondition(inbox.pending.isEmpty && inbox.sound)
    let events = state.projects.events
    let earlier = ChatHistory.throughTarget(events, target: events[3].id, limit: 6)
    precondition(earlier.count == 4 && earlier.last?.id == events[3].id)
    precondition(ChatHistory.throughTarget(events, target: events.last?.id, limit: 6).count == events.count)
    let items = state.projects.events.compactMap { MessageInbox.Receipt($0) }
    let a = items[0], b = items[1]
    inbox.receive(a)
    inbox.receive(a)
    inbox.receive(b)
    precondition(inbox.pending == [a, b])
    inbox.read(a.id)
    try await Task.sleep(for: .milliseconds(1050))
    precondition(sounds == 1)
    inbox.sound = false
    inbox.receive(.init(UUID(), .group))
    let restored = MessageInbox(defaults: defaults)
    restored.restore(from: state)
    precondition(!restored.sound && restored.pending == [b])
    restored.notify = { _, play in if play { sounds += 1 } }
    restored.sound = true
    restored.receive(a)
    restored.read(a.id)
    try await Task.sleep(for: .milliseconds(1050))
    precondition(sounds == 1, "an older unread item must not trigger a new reminder")
    restored.readAll()
    precondition(restored.pending.isEmpty)
    print("PASS: unread routing, deduplication, muted and coalesced alerts, visible reply, restart")
}

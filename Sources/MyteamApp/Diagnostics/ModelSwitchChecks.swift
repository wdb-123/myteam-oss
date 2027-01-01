import Foundation
import MyteamCore

/// Fake CLI endpoints exercise the real discovery, adapter and queue paths without using an account.
@MainActor enum ModelSwitchChecks {
    static func run(_ root: URL) async {
        let dir = root.appendingPathComponent("models").resolvingSymlinksInPath()
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func script(_ name: String, _ body: String) -> URL {
            let file = dir.appendingPathComponent(name)
            try! ("#!/bin/sh\nset -eu\n" + body + "\n").write(to: file, atomically: true, encoding: .utf8)
            try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
            return file
        }
        let codexList = script("list-codex", #"""
        read -r init
        echo '{"id":1,"result":{}}'
        read -r ready
        read -r request
        echo "$request" | grep -q 'model.*list'
        echo '{"id":2,"result":{"data":[{"model":"A","inputModalities":["text"]},{"model":"H","hidden":true}],"nextCursor":"next"}}'
        read -r more
        echo "$more" | grep -q 'next'
        echo '{"id":3,"result":{"data":[{"model":"D"},{"model":"A"}]}}'
        """#)
        let cursorList = script("list-cursor", #"""
        test "$1" = --list-models
        printf 'Models\nauto - Auto (current, default)\nB - Beta\nB - Duplicate\n--flag - Invalid\ncomposer-2.5 - Composer 2.5\ncursor-grok-4.6-high - Grok 4.6\ncursor-grok-4.6-low - Grok 4.6 Low\ngrok-4.7-high - Grok 4.7\n'
        """#)
        let claudeList = script("list-claude", #"""
        read -r request
        echo "$request" | grep -q 'initialize'
        echo '{"type":"control_response","response":{"request_id":"models","response":{"models":[{"value":"default"},{"value":"C","resolvedModel":"Gamma"}]}}}'
        """#)
        let directory = ModelDirectory()
        let lists: [Engine: URL] = [.codex: codexList, .cursor: cursorList, .claude: claudeList]
        await directory.refresh { lists[$0] }
        precondition(directory.loading.isEmpty && directory.errors.isEmpty)
        let a = directory.rows[.codex] ?? []
        let b = directory.rows[.cursor] ?? []
        let c = directory.rows[.claude] ?? []
        precondition(a.map(\.id) == ["A", "D"] && a.first?.acceptsImages == false)
        precondition(b.count == 6 && b.first?.name == "Auto" && b.first?.isDefault == true && b.first?.isCurrent == true)
        precondition(c.map(\.id) == ["default", "C"] && c.last?.name == "Gamma")
        let groups = CursorModelGroups(b)
        precondition(groups.automatic.map(\.id) == ["auto"])
        precondition(Set(groups.featured.map(\.id)) == ["composer-2.5", "cursor-grok-4.6-high"])
        precondition(groups.variants.map(\.id) == ["cursor-grok-4.6-low"])
        precondition(groups.others.map(\.id) == ["B", "grok-4.7-high"])
        let failed = script("failed", "exit 1")
        await directory.refresh(force: true) { $0 == .cursor ? failed : lists[$0] }
        precondition(directory.loading.isEmpty && directory.errors.count == 1 && directory.errors[.cursor] != nil)
        precondition(directory.rows[.cursor] == b && directory.rows[.codex] == a && directory.rows[.claude] == c)
        await directory.refresh { lists[$0] }
        precondition(directory.errors.isEmpty && directory.rows[.cursor] == b)
        print("PASS: concurrent model directories, Cursor defaults and families, isolated errors and retry")

        let thread = UUID().uuidString.lowercased()
        func tool(_ name: String, _ response: String) -> URL {
            script(name, """
            printf '%s\\n' "$@" > '\(dir.path)/\(name).args'
            cat > '\(dir.path)/\(name).prompt'
            \(response)
            """)
        }
        func read(_ name: String) -> String {
            (try? String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)) ?? ""
        }
        func result(_ text: String) -> String {
            "echo '{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":false,\"session_id\":\"\(UUID().uuidString.lowercased())\",\"result\":\"\(text)\"}'"
        }
        let codex = tool("codex", """
        while [ "$#" -gt 0 ]; do
            if [ "$1" = --output-last-message ]; then echo 'alpha-101' > "$2"; fi
            shift
        done
        echo '{"type":"thread.started","thread_id":"\(thread)"}'
        """)
        let tools: [Engine: URL] = [.codex: codex, .cursor: tool("cursor", result("beta-202")), .claude: tool("claude", result("gamma-303"))]
        let store = AppStore(storage: dir.appendingPathComponent("models.sqlite3"))
        store.locate = { tools[$0] }
        store.signedIn = { _ in true }
        store.status = [.codex: "已登录", .cursor: "已登录", .claude: "已登录"]
        var form = EmployeeForm()
        form.name = "模型测试"
        form.job = "开发"
        form.directory = dir.path
        form.access = .workspaceWrite
        let member = try! store.saveEmployee(form)
        store.filterGroup(member)
        func send(_ engine: Engine, _ id: String) {
            store.chooseModel(ModelChoice(engine: engine, id: id))
            store.draft = "记录测试 \(id)"
            store.send()
        }
        func settle(_ engine: Engine) async {
            for _ in 0..<300 where store.running { try? await Task.sleep(for: .milliseconds(40)) }
            precondition(store.workspace.runs.last?.engine == engine && store.workspace.runs.last?.outcome == .completed, engine.rawValue)
        }
        send(.codex, "A")
        send(.cursor, "B")
        await settle(.cursor)
        precondition(read("codex.args").contains("--model\nA\n"))
        // A tool picked in chat works with the member's own access: this member may write, so Cursor is not put in ask mode.
        precondition(read("cursor.args").contains("--model\nB\n") && !read("cursor.args").contains("--mode\nask\n") && read("cursor.args").contains("--force"))
        precondition(!read("cursor.args").contains(thread) && read("cursor.prompt").contains("alpha-101"))
        precondition(read("codex.args").contains(#"web_search="live""#))
        precondition(read("cursor.prompt").contains("按问题自行判断是否需要联网"))
        send(.claude, "C")
        await settle(.claude)
        precondition(read("claude.args").contains("--allowedTools\nWebSearch,WebFetch"))
        precondition(read("claude.prompt").contains("按问题自行判断是否需要联网"))
        precondition(read("claude.args").contains("--model\nC\n") && read("claude.args").contains("--permission-mode\nacceptEdits\n"))
        precondition(read("claude.prompt").contains("beta-202") && !read("claude.args").contains("--resume"))
        send(.codex, "D")
        await settle(.codex)
        precondition(read("codex.args").contains("--model\nD\n") && read("codex.args").contains(thread))
        precondition(read("codex.prompt").contains("gamma-303") && read("codex.prompt").contains("beta-202"))
        precondition(store.workspace.roles[member]?.engine == .codex && store.workspace.roles[member]?.access == .workspaceWrite)
        store.filterGroup(nil)
        precondition(store.chatModel == nil)
        store.filterGroup(member)
        precondition(store.chatModel?.id == "D")
        store.status[.claude] = "未登录"
        send(.claude, "C")
        precondition(!store.running && !store.draft.isEmpty && store.workspace.runs.count == 4)
        precondition(store.plan?.selecting(.codex) != nil, "offline selection must offer a one-time alternative")
        store.plan = nil // Return to the composer without sending.
        store.chooseModel(nil)
        store.send()
        await settle(.codex)
        precondition(!read("codex.args").contains("--model"))
        print("PASS: model catalogs, queued selections, Codex → Cursor → Claude → Codex with the member's own access, login and defaults")
    }
}

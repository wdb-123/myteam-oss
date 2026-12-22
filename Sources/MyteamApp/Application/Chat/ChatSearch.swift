import Foundation
import MyteamChat
import MyteamCore

extension DemoStore {
    var searching: String? { chat.searching }

    private func recordLookup(_ question: String, answer: String, hits: [SearchHit], sentAt: Date) throws {
        try commit { $0.projects.recordSearch(question, answer: answer, hits: hits, sentAt: sentAt) }
        if let event = workspace.events.last, let receipt = MessageInbox.Receipt(event) { inbox.receive(receipt) }
    }

    /// A typed keyword is a discovery request, not permission to send every
    /// match to an agent. Selecting a result attaches its exact identity.
    func findCommand(_ text: String) {
        let roster = workspace.employees
        let mention = SecretaryRouter(roster: roster, secretary: workspace.secretary).mention(in: text)
        let body = mention?.body ?? text
        guard let mark = body.range(of: "/find") else { return }
        let tail = String(body[mark.upperBound...]).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
        // Accept both the explicit `| instruction` form and the natural phrase
        // the user uses in chat: `/find xxxx 你去这里找找`.
        let explicitParts = tail.components(separatedBy: CharacterSet(charactersIn: "|；;→")).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let parts: [String]
        if explicitParts.count > 1 {
            parts = explicitParts
        } else if let marker = tail.range(of: "你去这里") ?? tail.range(of: "去这里") {
            let queryPart = String(tail[..<marker.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let instructionPart = String(tail[marker.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            parts = [queryPart, instructionPart.isEmpty ? "读取找到的原始上下文并继续处理用户任务。" : instructionPart]
        } else {
            parts = explicitParts
        }
        let query = parts.first ?? ""
        guard !query.isEmpty else { warning = "用法：/find 关键词，然后选择需要参考的对话。"; return }
        findConversations(query)
        // Preserve the intended recipient and task after explicit search.
        let instruction = parts.dropFirst().joined(separator: "；")
        draft = [mention.map { "@\($0.name)" } ?? "", instruction].filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Local slash command: list project/session locations without dispatching.
    func findConversations(_ query: String) {
        guard live, !locked, attachments.isEmpty else { return }
        guard !query.isEmpty else { warning = "用法：/find 关键词，例如 /find WireGuard 或 /find GPU。"; return }
        if catalog.isEmpty { loadCatalog() }
        let entries = catalog
        let sentAt = Date()
        chat.searching = "/find " + query
        draft = ""
        chat.search = Task { @MainActor in
            let counts = await searchTalks(query)
            guard !Task.isCancelled, live else { return }
            let found = entries.filter { item in
                counts[item.id] != nil || item.session.title.localizedCaseInsensitiveContains(query) ||
                    item.session.folder.localizedCaseInsensitiveContains(query) || item.session.glimpse.joined(separator: "\n").localizedCaseInsensitiveContains(query)
            }.prefix(20)
            let hits = found.map { item in
                SearchHit(source: "共享会话库", title: item.session.title,
                          text: "项目路径：\(item.project ?? item.guess ?? item.session.folder)\n会话工具：\(item.session.engine.rawValue) · 已保存 \(item.kept) 轮\n原文命中：\(counts[item.id] ?? 0) 处",
                          date: item.session.changed, conversation: ConversationReference(item))
            }
            let answer = hits.isEmpty ? "没有找到包含「\(query)」的项目会话。" : "找到 \(hits.count) 个项目会话。点“带进下一个任务”添加精确会话引用。"
            chat.searching = nil
            try? recordLookup("/find " + query, answer: answer, hits: hits, sentAt: sentAt)
        }
    }

    /// Addressed to nobody or to the secretary, and clearly about something that was said or decided before.
    func isLookup(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard live, attachments.isEmpty, groupFilter == nil, text != asTask, searching == nil else { return false }
        return SearchQuery.asks(question(text)) && SearchQuery(question(text), secretary: workspace.secretary) != nil
    }

    func question(_ text: String) -> String {
        guard text.first == "@" || text.first == "＠" else { return text }
        for name in workspace.secretary.callNames where text.dropFirst().hasPrefix(name) {
            return text.dropFirst(name.count + 1).trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ":：,，")))
        }
        return text
    }

    /// Runs on this Mac: the team's records first, then local Codex, Claude Code and Cursor conversations.
    func lookUp(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard live, !locked, searching == nil else { return }
        guard let query = SearchQuery(question(text), secretary: workspace.secretary) else { warning = "请写上要找的关键词，例如：报价、登录页。"; return }
        let sentAt = Date()
        chat.searching = text
        draft = ""
        navigate(to: .desk)
        let (team, people, home) = (workspace, customers, searchHome)
        chat.search = Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) { await TeamSearch.run(query, in: team, customers: people, home: home) }.value
            chat.searching = nil
            guard !Task.isCancelled, live else { return }
            let scope = "已查 Myteam 的记录，以及本机 \(result.checked) 段 Codex、Claude Code 和 Cursor 对话"
                + (result.checked < result.total ? "（较早的 \(result.total - result.checked) 段没来得及查）" : "") + "。"
            let words = query.terms.prefix(3).joined(separator: "、")
            let answer = result.hits.isEmpty
                ? "没找到「\(words)」。\(scope)换个关键词再试；网页版 ChatGPT 的对话不在本机，查不到。"
                : "找到 \(result.hits.count) 条，最相关的在前。\(scope)"
            do { try recordLookup(text, answer: answer, hits: result.hits, sentAt: sentAt) }
            catch { draft = text }
        }
    }

    /// The question was a task after all: back to the composer, and no lookup next time.
    func reconsider(_ text: String) {
        guard draft.isEmpty else { warning = "请先处理输入框里的草稿。"; return }
        asTask = text
        draft = text
    }

    /// Quote a finding in the next task. The user still chooses who receives it.
    func quote(_ hit: SearchHit) {
        if let reference = hit.conversation { addReference(reference); return }
        let source = "参考（\(hit.source) · \(hit.title)）：\(hit.text)"
        draft = draft.isEmpty ? "\n\n" + source : draft + "\n\n" + source
    }
}

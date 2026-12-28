import Foundation

extension Workspace {
    @discardableResult
    public mutating func bind(_ role: Role, to path: String?) -> Bool {
        guard live, let state = roles[role], state.current == nil else { return false }
        if state.directory != path {
            roles[role]?.rebind(to: path)
            roles[role]?.retry = nil
            roles[role]?.history.append(path.map { "绑定项目：\($0)" } ?? "已解绑项目")
            refreshTopics(for:role)
        }
        return true
    }

    public enum DirectoryChoice { case requireMatch, keepProject, useSource }

    @discardableResult
    public mutating func link(_ thread: HistoryThread, to role: Role, directoryChoice: DirectoryChoice = .requireMatch) -> Bool {
        guard live, let state = roles[role], !state.isCached, state.engine.supportsLinkedHistory,
              state.current == nil, state.pending.isEmpty else { return false }
        let changeRoot = state.directory != thread.directory && directoryChoice == .useSource
        if !changeRoot && (state.linkedSource == thread.id || state.thread == thread.id) { return true }
        if state.directory == nil || changeRoot {
            guard bind(role, to: thread.directory) else { return false }
        } else if state.directory != thread.directory && directoryChoice == .requireMatch {
            return false
        }
        if let prior = state.thread {
            roles[role]?.history.append("旧员工会话（保留）：\(prior.uuidString.lowercased())")
        }
        roles[role]?.startOver(at: events.count)
        roles[role]?.linkedSource = thread.id
        roles[role]?.retry = nil
        roles[role]?.history.append("关联 Codex · \(thread.id.uuidString.lowercased())\n原对话目录：\(thread.directory)\n项目工作目录：\(state.directory ?? thread.directory)")
        return true
    }
}

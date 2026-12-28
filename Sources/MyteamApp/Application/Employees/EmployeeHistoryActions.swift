import Foundation
import MyteamCore

extension AppStore {
    var historyRole: Role? {
        get { history.historyRole }
        set { history.historyRole = newValue }
    }
    var showHistory: Bool {
        get { history.showHistory }
        set { history.showHistory = newValue }
    }
    var selectedHistory: UUID? { history.selectedHistory }
    var threads: [HistoryThread] {
        get { history.threads }
        set { history.threads = newValue }
    }
    var selectedThread: HistoryThread? { history.selectedThread }
    var messages: [HistoryMessage] { history.messages }
    var older: String? { history.older }
    var historyError: String? { history.historyError }
    var referenceErrors: [UUID: String] { history.referenceErrors }
    var loadingHistory: Bool { history.loadingHistory }

    func browse(_ role: Role? = nil, source: Bool = false) {
        employees.expandedRole = nil
        history.browse(role, source: source, in: workspace)
        Task { await refreshHistory() }
    }

    func refreshHistory(select id: UUID? = nil, loadOlder: Bool = false) async {
        await history.refresh(select: id, loadOlder: loadOlder, team: { workspace }, save: { save() })
    }

    var historyDirectory: String? { history.historyDirectory(in: workspace) }
    func source(for state: RoleState) -> HistoryThread? { history.source(for: state) }
    func resolveSource(_ state: RoleState) async { await history.resolveSource(state) }
    func context(for state: RoleState) throws -> ProjectContext { try history.context(for: state) }

    func link(_ thread: HistoryThread, to role: Role, directoryChoice: Workspace.DirectoryChoice = .requireMatch) {
        guard canEditTeam, thread == selectedThread, plan == nil, !loadingHistory, historyError == nil,
              (try? commit { $0.projects.link(thread, to: role, directoryChoice: directoryChoice) }) == true else {
            warning = "会话或员工状态已变化，请刷新后重试。未更改关联。"
            return
        }
        history.didLink(thread, to: role)
        fileRole = role
        fileID = nil
    }

    func checkSync(_ role: Role) async {
        guard live, let state = workspace.roles[role]?.seat(on: .codex), !state.isCached, state.current == nil,
              let source = state.linkedSource, let branch = state.thread else { return }
        func applicable() -> Bool {
            let current = workspace.roles[role]?.seat(on: .codex)
            return !Task.isCancelled && current?.linkedSource == source && current?.thread == branch &&
                current?.syncedTurn == state.syncedTurn && current?.current == nil
        }
        do {
            let sync = try await CodexHistory.delta(source:source,branch:branch,checkpoint:state.syncedTurn)
            guard applicable() else { return }
            let count = sync.messages.count
            runCoordinator.syncStatus[role] = (count == 0 ? "已对齐" : "发送时补入 \(count) 条") + (sync.unfinished ? " · 有未完成轮次" : "")
        } catch {
            if applicable() { runCoordinator.syncStatus[role] = "同步待检查" }
        }
    }
}

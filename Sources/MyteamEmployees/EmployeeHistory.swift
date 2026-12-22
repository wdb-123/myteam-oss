import Foundation
import Observation
import MyteamCore

/// History requests can finish after another employee or thread has been
/// selected. Only the latest request may publish a page.
@MainActor @Observable
package final class EmployeeHistory {
    package init() {}

    package var showHistory = false
    package var selectedHistory: UUID?
    package var historyRole: Role?
    package var threads: [HistoryThread] = []
    private var references: [UUID: HistoryThread] = [:]
    package private(set) var referenceErrors: [UUID: String] = [:]
    package private(set) var messages: [HistoryMessage] = []
    package private(set) var older: String?
    package private(set) var historyError: String?
    package private(set) var loadingHistory = false
    private var requestID = UUID()
    package var selectedThread: HistoryThread? { threads.first { $0.id == selectedHistory } }

    package func didLink(_ thread: HistoryThread, to role: Role) {
        references[thread.id] = thread
        historyRole = role
    }

    package func browse(_ role: Role?, source: Bool, in workspace: Workspace) {
        historyRole = role
        showHistory = true
        if let role, let state = workspace.roles[role] {
            selectedHistory = source ? state.linkedSource : (state.thread ?? state.linkedSource)
            messages = []
            older = nil
        }
    }

    package func refresh(select id: UUID?, loadOlder: Bool, team: () -> Workspace, save: () -> Void) async {
        guard team().live, showHistory else { return }
        let token = UUID()
        requestID = token
        loadingHistory = true
        historyError = nil
        defer { if token == requestID { loadingHistory = false } }
        do {
            if id == nil && !loadOlder {
                let result = try await CodexHistory.list()
                guard token == requestID, !Task.isCancelled else { return }
                threads = result
            }
            let wanted = id ?? selectedHistory
            let directory = historyDirectory(in: team())
            let candidate = wanted.map { key in threads.first { $0.id == key } } ??
                threads.first { directory == nil || directory == $0.directory }
            guard let candidate, directory == nil || directory == candidate.directory else {
                historyError = wanted == nil ? "此目录暂无本机会话" : "原会话已归档、不可用或目录不匹配。请重新选择。"
                return
            }
            if candidate.id != selectedHistory {
                messages = []
                older = nil
                selectedHistory = candidate.id
            }
            let page = try await CodexHistory.read(candidate.id, cursor: loadOlder ? older : nil)
            guard token == requestID, !Task.isCancelled, showHistory, team().live else { return }
            if loadOlder {
                let existing = Set(messages.map(\.id))
                messages = page.messages.filter { !existing.contains($0.id) } + messages
            } else { messages = page.messages }
            older = page.next
            save()
        } catch {
            if token == requestID && !Task.isCancelled { historyError = error.localizedDescription }
        }
    }

    // History is grouped by the source conversation, not the employee's execution root.
    package func historyDirectory(in workspace: Workspace) -> String? {
        guard let role = historyRole, let state = workspace.roles[role] else { return selectedThread?.directory }
        if let selectedThread, selectedThread.id == state.linkedSource || selectedThread.id == state.thread {
            return selectedThread.directory
        }
        return state.directory
    }

    package func source(for state: RoleState) -> HistoryThread? {
        guard let id = state.linkedSource else { return nil }
        return threads.first { $0.id == id } ?? references[id]
    }

    package func resolveSource(_ state: RoleState) async {
        guard let id = state.linkedSource, source(for: state) == nil else { return }
        referenceErrors[id] = nil
        do {
            let ref = try await CodexHistory.reference(id)
            if !Task.isCancelled { references[id] = ref }
        } catch {
            if !Task.isCancelled { referenceErrors[id] = "原对话不可用，请刷新 Codex 会话或重新关联。" }
        }
    }

    package func context(for state: RoleState) throws -> ProjectContext {
        try ProjectContext(state: state, source: source(for: state))
    }

}

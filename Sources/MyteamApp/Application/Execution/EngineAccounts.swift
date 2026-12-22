import MyteamSettings
import Foundation
import MyteamCore

extension DemoStore {
    var membersWithoutBackup: [Role] { active.filter { workspace.roles[$0]?.engine != .claude && workspace.roles[$0]?.backups.isEmpty != false } }

    func setNote(_ note: CursorNote?, key:String) {
        guard key == cursorNoteKey, status[.cursor] == "已登录" else { return }
        cursorNote = note
        settings.saveNote(note, for: key)
    }

    func checkLogin() async {
        guard live, !checking else { return }
        checking = true
        defer { checking = false }
        async let codex = Engine.codex.status()
        async let cursor = Engine.cursor.loginState()
        async let claude = Engine.claude.status()
        for role in active {
            if let state = workspace.roles[role], state.linkedSource != nil {
                await resolveSource(state)
            }
        }
        guard !Task.isCancelled else { return }
        status[.codex] = await codex
        quota = nil
        async let limits = Self.limitsIfSignedIn(status[.codex])
        let account = await cursor
        status[.cursor] = account.label
        status[.claude] = await claude
        if account.label != "已登录" || cursorNoteKey != account.noteKey { balances.invalidate(.cursor) }
        if status[.claude] != "已登录" { balances.invalidate(.claude) }
        cursorNoteKey = account.noteKey
        cursorNote = account.noteKey.flatMap { settings.note(for: $0) }
        quota = await limits
        runCoordinator.updateQuota(quota)
        lastCheck = Date()
    }

    private static func limitsIfSignedIn(_ state:String?) async -> CodexUsage? {
        guard state == "已登录" else { return nil }
        return try? await CodexUsage.fetch()
    }
}

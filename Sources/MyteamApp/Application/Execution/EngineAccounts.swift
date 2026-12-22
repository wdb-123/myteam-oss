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

    func checkLogin(includeQuota: Bool = true) async {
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
        balances.recordLogin(status[.codex] ?? "未确认", engine: .codex)
        async let limits: Void = refreshCodexQuota(includeQuota: includeQuota)
        let account = await cursor
        status[.cursor] = account.label
        status[.claude] = await claude
        if account.label == "已登录", cursorNoteKey != account.noteKey { balances.invalidate(.cursor) }
        balances.recordLogin(account.label, engine: .cursor)
        balances.recordLogin(status[.claude] ?? "未确认", engine: .claude)
        if account.label == "已登录" || balances.confirmed[.cursor] == nil {
            cursorNoteKey = account.noteKey
            cursorNote = account.noteKey.flatMap { settings.note(for: $0) }
        }
        await limits
        lastCheck = Date()
    }

    func refreshCodexQuota(includeQuota: Bool = true, read: () async throws -> CodexUsage = CodexUsage.fetch) async {
        guard status[.codex] == "已登录" else {
            if balances.confirmed[.codex] == nil { quota = nil }
            codexQuotaError = quota == nil ? nil : "本次未确认登录"
            return
        }
        guard includeQuota else { return }
        do {
            let reading = try await read()
            guard !Task.isCancelled, status[.codex] == "已登录" else { return }
            quota = reading
            codexQuotaError = nil
            runCoordinator.updateQuota(reading)
        } catch {
            guard !Task.isCancelled else { return }
            let failure = error as? CodexUsage.ReadFailure
            if failure == .unauthorized || status[.codex] != "已登录" { quota = nil }
            codexQuotaError = failure?.errorDescription ?? (error as? ClientError)?.errorDescription
                ?? "暂时读不到 Codex 额度，请重新检查"
        }
    }
}

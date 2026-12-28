import MyteamSettings
import Foundation
import MyteamCore

extension AppStore {
    var membersWithoutBackup: [Role] { active.filter { workspace.roles[$0]?.engine != .claude && workspace.roles[$0]?.backups.isEmpty != false } }

    func setNote(_ note: CursorNote?, key:String) {
        guard key == cursorNoteKey, status[.cursor] == "已登录" else { return }
        cursorNote = note
        settings.saveNote(note, for: key)
    }

    func checkLogin(includeQuota: Bool = true, includePlans: Bool = false, force: Bool = false) async {
        guard live, !checking else { return }
        checking = true
        balances.checkingLogin = Set(Engine.allCases)
        defer { checking = false; balances.checkingLogin.removeAll() }
        async let codex: Void = checkEngine(.codex, readQuota: includeQuota, force: force)
        async let cursor: Void = checkEngine(.cursor, readQuota: includePlans, force: force)
        async let cage: Void = checkEngine(.claude, readQuota: includePlans, force: force)
        for role in active {
            if let state = workspace.roles[role], state.linkedSource != nil {
                await resolveSource(state)
            }
        }
        _ = await (codex, cursor, cage)
        if !Task.isCancelled { lastCheck = Date() }
    }

    private func checkEngine(_ engine: Engine, readQuota: Bool, force: Bool) async {
        let account = await engine.loginState()
        guard !Task.isCancelled else { return }
        balances.checkingLogin.remove(engine)
        status[engine] = account.label
        if engine == .cursor, account.label == "已登录", cursorNoteKey != account.noteKey {
            balances.invalidate(.cursor)
        }
        balances.recordLogin(account.label, engine: engine)
        if engine == .cursor, account.label == "已登录" || balances.confirmed[.cursor] == nil {
            cursorNoteKey = account.noteKey
            cursorNote = account.noteKey.flatMap { settings.note(for: $0) }
        }
        if engine == .codex {
            await refreshCodexQuota(includeQuota: readQuota)
        } else if readQuota {
            await loadPlan(engine, force: force)
        }
    }

    func refreshCodexQuota(includeQuota: Bool = true, read: () async throws -> CodexUsage = CodexUsage.fetch) async {
        guard status[.codex] == "已登录" else {
            if balances.confirmed[.codex] == nil { quota = nil }
            codexQuotaError = quota == nil ? nil : "本次未确认登录"
            return
        }
        guard includeQuota, !balances.readingCodex else { return }
        balances.readingCodex = true
        defer { balances.readingCodex = false }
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

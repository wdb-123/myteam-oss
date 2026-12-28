import Foundation
import Observation
import MyteamCore

/// Quota requests run only from the status popover, never on a timer or on dispatch.
@MainActor @Observable final class PlanBalances {
    private(set) var reports: [Engine: PlanQuota] = [:]
    private(set) var errors: [Engine: String] = [:]
    private(set) var loading: Set<Engine> = []
    private(set) var confirmed: [Engine: Date] = [:]
    private var checked: [Engine: Date] = [:]
    var checkingLogin: Set<Engine> = []
    var readingCodex = false
    private var generation: [Engine: Int] = [:]

    func preview() {
        reports[.cursor] = try? CursorQuota.parse("Usage    Resets Jan 17\nIncluded  25% used\nAuto  10% used\nAPI  64% used\nOn-Demand Disabled")
        let time = Int(Date().timeIntervalSince1970)
        let data = Data(#"{"protocol":1,"status":"completed","version":"0.2.7","data":{"accounts":[{"number":2,"id":"demo","status":"ready","enabled":true,"usage_status":"reported","quota":{"observed_at":\#(time),"five_hour":{"used_percentage":7,"resets_at":\#(time + 10800)},"seven_day":{"used_percentage":43,"resets_at":\#(time + 300000)}}}]}}"#.utf8)
        reports[.claude] = try? CageRuntime.quotaSnapshot(data, roster: "").report
    }

    func invalidate(_ engine: Engine) {
        generation[engine, default: 0] += 1
        reports[engine] = nil
        checked[engine] = nil
        errors[engine] = nil
        confirmed[engine] = nil
    }

    // Preserve display history on inconclusive checks, never use it to authorize work.
    func recordLogin(_ label: String, engine: Engine) {
        switch label {
        case "已登录":
            if confirmed[engine] == nil { checked[engine] = nil }
            confirmed[engine] = Date()
        case "未确认", "检测超时", "无法启动":
            reports[engine]?.cached = true
        default: invalidate(engine)
        }
    }

    func needsLoad(_ engine: Engine, force: Bool, now: Date = Date()) -> Bool {
        guard !loading.contains(engine) else { return false }
        guard !force, let last = checked[engine] else { return true }
        // Never retry continuously on a bad network. A manual check bypasses the cooldown.
        if reports[engine]?.outdated(at: now) != false || errors[engine] != nil {
            return !(0..<60).contains(now.timeIntervalSince(last))
        }
        return engine == .cursor && now.timeIntervalSince(last) >= 300
    }

    func load(_ engine: Engine, force: Bool, read: () async throws -> PlanQuota) async {
        guard needsLoad(engine, force: force) else { return }
        let version = generation[engine]
        loading.insert(engine)
        defer { loading.remove(engine) }
        do {
            let report = try await read()
            guard !Task.isCancelled, version == generation[engine] else { return }
            reports[engine] = report
            errors[engine] = report.outdated(at: Date()) ? "未取得新额度，仅显示上次读数。" : nil
        } catch {
            guard !Task.isCancelled, version == generation[engine] else { return }
            reports[engine]?.cached = true
            errors[engine] = (error as? ClientError)?.errorDescription ?? "暂时读不到额度，请稍后重新检查"
        }
        checked[engine] = Date()
    }
}

extension AppStore {
    func loadPlan(_ engine: Engine, force: Bool) async {
        let localOnly = engine == .claude && status[engine] == CageRuntime.State.offlineLabel
        guard usesLocalFile, !AgentClient.offlineFixture, status[engine] == "已登录" || localOnly,
              engine == .cursor || engine == .claude else { return }
        await balances.load(engine, force: force) {
            if engine == .cursor { return try await CursorQuota.fetch() }
            guard let cage = CageRuntime.locate() else { throw ClientError("请先配置 Cage") }
            return try await cage.planQuota(refresh: force, localOnly: localOnly)
        }
    }

    func openAIStatus(now: Date = Date()) async {
        guard live, usesLocalFile, !AgentClient.offlineFixture, !checking else { return }
        let age = lastCheck.map { now.timeIntervalSince($0) } ?? .infinity
        let uncertain = Engine.allCases.contains {
            switch health($0) {
            case .unknown, .previous, .blocked: true
            default: false
            }
        }
        let codexStale = status[.codex] == "已登录" && (quota?.outdated(at: now) != false || codexQuotaError != nil)
        if age < 0 || age >= 900 || (age >= 60 && (uncertain || codexStale)) {
            await checkLogin(includePlans: true)
            return
        }
        async let cursor: Void = loadPlan(.cursor, force: false)
        async let cage: Void = loadPlan(.claude, force: false)
        _ = await (cursor, cage)
    }
}

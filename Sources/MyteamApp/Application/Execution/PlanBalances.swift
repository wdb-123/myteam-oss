import Foundation
import Observation
import MyteamCore

/// Quota requests run only from the status popover, never on a timer or on dispatch.
@MainActor @Observable final class PlanBalances {
    private(set) var reports: [Engine: PlanQuota] = [:]
    private(set) var errors: [Engine: String] = [:]
    private(set) var loading: Set<Engine> = []
    private var checked: [Engine: Date] = [:]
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
    }

    func load(_ engine: Engine, force: Bool) async {
        guard !loading.contains(engine) else { return }
        // Account selection can change outside Myteam. Re-read the local Cage
        // roster when reopening the popover, without refreshing its subscription.
        if !force, engine == .cursor, let last = checked[engine], Date().timeIntervalSince(last) < 300 { return }
        let version = generation[engine]
        loading.insert(engine)
        defer { loading.remove(engine) }
        do {
            let report: PlanQuota
            switch engine {
            case .cursor: report = try await CursorQuota.fetch()
            case .claude:
                guard let cage = CageRuntime.locate() else { throw ClientError("请先配置 Cage") }
                report = try await cage.planQuota(refresh: force)
            case .codex: return
            }
            guard !Task.isCancelled, version == generation[engine] else { return }
            reports[engine] = report
            errors[engine] = nil
        } catch {
            guard !Task.isCancelled, version == generation[engine] else { return }
            reports[engine] = nil
            errors[engine] = (error as? ClientError)?.errorDescription ?? "暂时读不到额度，请稍后重新检查"
        }
        checked[engine] = Date()
    }
}

extension DemoStore {
    func refreshPlanBalances(force: Bool) async {
        guard usesLocalFile, !AgentClient.offlineFixture else { return }
        await withTaskGroup(of: Void.self) { group in
            for engine in [Engine.cursor, .claude] where status[engine] == "已登录" {
                group.addTask { [balances] in await balances.load(engine, force: force) }
            }
        }
    }
}

import Foundation
import Observation
import MyteamCore

/// Quota requests run only from the status popover, never on a timer or on dispatch.
@MainActor @Observable final class PlanBalances {
    private(set) var reports: [Engine: PlanQuota] = [:]
    private(set) var errors: [Engine: String] = [:]
    private(set) var loading: Set<Engine> = []
    private(set) var confirmed: [Engine: Date] = [:]
    private var checked: Set<Engine> = []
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
        checked.remove(engine)
        errors[engine] = nil
        confirmed[engine] = nil
    }

    // Preserve display history on inconclusive checks, never use it to authorize work.
    func recordLogin(_ label: String, engine: Engine) {
        switch label {
        case "已登录": confirmed[engine] = Date()
        case "未确认", "检测超时", "无法启动":
            reports[engine]?.cached = true
        default: invalidate(engine)
        }
    }

    func needsLoad(_ engine: Engine, force: Bool) -> Bool {
        !loading.contains(engine) && (force || !checked.contains(engine))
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
            errors[engine] = nil
        } catch {
            guard !Task.isCancelled, version == generation[engine] else { return }
            reports[engine]?.cached = true
            errors[engine] = (error as? ClientError)?.errorDescription ?? "暂时读不到额度，请稍后重新检查"
        }
        checked.insert(engine)
    }
}

extension DemoStore {
    func refreshPlanBalances(force: Bool) async {
        guard usesLocalFile, !AgentClient.offlineFixture else { return }
        await withTaskGroup(of: Void.self) { group in
            for engine in [Engine.cursor, .claude] where status[engine] == "已登录" {
                group.addTask { [balances] in
                    await balances.load(engine, force: force) {
                        if engine == .cursor { return try await CursorQuota.fetch() }
                        guard let cage = CageRuntime.locate() else { throw ClientError("请先配置 Cage") }
                        return try await cage.planQuota(refresh: force)
                    }
                }
            }
        }
    }
}

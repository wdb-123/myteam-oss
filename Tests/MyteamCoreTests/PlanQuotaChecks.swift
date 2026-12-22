import Foundation
import MyteamCore

@MainActor func checkPlanQuotas() throws {
    let now = Date(timeIntervalSince1970: 10_000)
    let codex = try CodexUsage.parse(Data(#"{"rateLimits":{"primary":{"usedPercent":95,"resetsAt":10060},"secondary":{"usedPercent":48,"resetsAt":12000}}}"#.utf8), now: now)
    expect(codex.activeWindows(at: now.addingTimeInterval(60))?.windows.map(\.remaining) == ["52%"], "drop reset Codex window from last reading")
    expect(codex.outdated(at: now.addingTimeInterval(900)) && codex.activeWindows(at: now.addingTimeInterval(2000)) == nil, "expire old Codex readings")
    expect(CodexUsage.ReadFailure.server("429 Too Many Requests connection") == .limited, "respect Codex throttling")
    expect(CodexUsage.ReadFailure.server("error sending request") == .temporary, "distinguish transport failures")
    expect(CursorQuota.hasUsageCommand("  → /usage    Show plan and on-demand usage\r\n"), "only confirm built-in usage")
    expect(!CursorQuota.hasUsageCommand("/usage\nShow plan and on-demand usage"), "do not submit unmatched text")
    expect(!CursorQuota.hasUsageCommand(" /usage     Show plan and on-demand usage"), "must be selected")
    let screen = "Usage   Pro   Resets Jan 17\n Included  ▓▓ \u{1B}[31m5% used\u{1B}[0m\n   Auto    3% used\n API    99.5% used\n On-Demand   Disabled"
    let plan = try CursorQuota.parse(screen, now: now)
    expect(plan.meters.map(\.remaining) == [95,97,0.5] && plan.detail == "1月17日重置 (UTC)", "independent Cursor plan pools")
    expect(plan.warning(at: now)?.contains("API") == true && plan.warning(at: now.addingTimeInterval(901)) == nil, "avoid stale warnings")
    expect((try? CursorQuota.parse("On-Demand $2.50")) == nil, "do not invent quotas from costs")
    let response = Data(#"{"protocol":1,"status":"completed","version":"0.2.7","data":{"accounts":[{"number":1,"id":"a","status":"ready","enabled":true},{"number":2,"id":"b","status":"ready","enabled":true,"usage_status":"reported","quota":{"observed_at":9900,"five_hour":{"used_percentage":3,"resets_at":12000},"seven_day":{"used_percentage":0,"resets_at":65000}}}]}}"#.utf8)
    let pinned = "#2 b sample ready [CLI]"
    let test = try CageRuntime.quotaSnapshot(response, roster: pinned, now: now)
    expect(test.id == "b" && test.report?.meters.map(\.remaining) == [97,100], "read pinned Cage account and preserve real zero usage")
    expect((try? CageRuntime.quotaSnapshot(response, roster: "", now: now)) == nil, "do not guess a subscription")
    let later = try CageRuntime.quotaSnapshot(response, roster: pinned, now: now.addingTimeInterval(2000))
    expect(later.report?.meters.count == 1 && later.report?.outdated(at: now.addingTimeInterval(2000)) == true, "drop expired windows")
}

import Foundation
import MyteamCore

@MainActor func checkPlanQuotas() throws {
    let now = Date(timeIntervalSince1970: 10_000)
    let caps = Data(#"{"protocol":1,"version":"0.2.7","status":"completed","data":{"commands":["doctor"],"operations":[{"name":"status"},{"name":"account.status"},{"name":"environment.start"}]}}"#.utf8)
    let doctor = #"{"protocol":1,"version":"0.2.7","status":"completed","data":{"checks":[{"code":"host_virtualization_ready","status":"ok"},{"code":"config_valid","status":"ok"},{"code":"account_unlocked","status":"ok"},{"code":"network_not_ready","status":"blocked"}],"environment":{"local_vm_storage":true,"storage_missing":false,"vm_running":true,"ready":true,"network_open":false}}}"#
    let offline = try CageRuntime.interpret(capabilities: caps, doctor: Data(doctor.utf8))
    expect(offline.loginLabel == CageRuntime.State.offlineLabel && !offline.online, "Cage closed network is not logout")
    let locked = doctor.replacingOccurrences(of: #""account_unlocked","status":"ok""#, with: #""account_locked","status":"blocked""#)
    let lockedState = try CageRuntime.interpret(capabilities: caps, doctor: Data(locked.utf8))
    expect(lockedState.loginLabel == "请解锁 Cage", "locked Cage never qualifies for offline quota")
    expect(Engine.cursor.loginTimeout > .seconds(17) && Engine.codex.loginTimeout == .seconds(8), "allow slow Cursor status without delaying Codex")
    expect(CursorQuota.readyForMenu("Cursor Agent\n Ask (shift+tab to cycle)"), "recognize Cursor ask mode without shortcuts footer")
    expect(!CursorQuota.readyForMenu("Cursor Agent"), "do not treat splash as ready")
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
    expect(!CageRuntime.needsQuotaRefresh(test.report, force: false, now: now), "reuse current Cage reading")
    expect(CageRuntime.needsQuotaRefresh(test.report, force: true, now: now), "manual Cage refresh")
    expect(CageRuntime.needsQuotaRefresh(nil, force: false, now: now), "missing Cage reading")
    expect(CageRuntime.needsQuotaRefresh(test.report, force: false, now: now.addingTimeInterval(800)), "refresh 15-minute-old Cage reading")
    expect(test.id == "b" && test.report?.meters.map(\.remaining) == [97,100], "read pinned Cage account and preserve real zero usage")
    expect((try? CageRuntime.quotaSnapshot(response, roster: "", now: now)) == nil, "do not guess a subscription")
    let later = try CageRuntime.quotaSnapshot(response, roster: pinned, now: now.addingTimeInterval(2000))
    expect(later.report?.meters.count == 1 && later.report?.outdated(at: now.addingTimeInterval(2000)) == true, "drop expired windows")
}

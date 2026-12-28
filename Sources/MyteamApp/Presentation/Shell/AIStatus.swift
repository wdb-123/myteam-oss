import MyteamSettings
import AppKit
import SwiftUI
import MyteamCore

/// Can this tool work right now, and if not, what should the user do?
enum AIHealth: Equatable {
    case checking, ready, low(String), empty, signedOut, missing, unknown, previous, blocked(String)

    var label: String {
        switch self {
        case .checking: "检查中"
        case .ready: "可用"
        case .low(let left): left
        case .empty: "额度用完"
        case .signedOut: "需要登录"
        case .missing: "未安装"
        case .unknown: "状态未知"
        case .previous: "上次已登录"
        case .blocked(let reason): reason
        }
    }
    var usable: Bool {
        switch self {
        case .ready, .low: true
        default: false
        }
    }
    var color: Color {
        switch self {
        case .ready: Color(red: 0.21, green: 0.47, blue: 0.29)
        case .checking: Palette.rule
        default: Color(red: 0.78, green: 0.36, blue: 0.08)
        }
    }
}

extension AppStore {
    func health(_ engine: Engine) -> AIHealth {
        switch status[engine] {
        case nil: return .checking
        case "未安装": return .missing
        case "未登录": return .signedOut
        case "已登录": break
        case let reason? where engine == .claude && reason != "未确认": return .blocked(reason)
        default: return balances.confirmed[engine] == nil ? .unknown : .previous
        }
        if isExhausted(engine) { return .empty }
        if let warning = balances.reports[engine]?.warning(at: Date()) { return .low(warning) }
        if engine == .codex, codexQuotaError == nil, let quota, !quota.outdated(at: Date()) {
            let spare = quota.credits.map { $0 == "不限" || (Double($0) ?? 0) > 0 } ?? false
            if !spare, let tight = quota.windows.max(by: { $0.usedPercent < $1.usedPercent }) {
                if tight.usedPercent >= 100 { return .empty }
                if tight.usedPercent >= 85 { return .low("额度只剩 \(tight.remaining)") }
            }
        }
        return .ready
    }

    func members(preferring engine: Engine) -> [Role] { active.filter { workspace.roles[$0]?.engine == engine } }
    func members(backedBy engine: Engine) -> [Role] {
        active.filter { workspace.roles[$0]?.backups.contains { $0.engine == engine } == true }
    }

    /// One sentence for the toolbar: the first problem that affects a member, otherwise how many tools can work.
    var aiSummary: (text: String, color: Color) {
        let all = Engine.allCases.map { ($0, health($0)) }
        if all.allSatisfy({ $0.1 == .checking }) { return ("正在检查 AI", AIHealth.checking.color) }
        let problems = all.filter { engine, state in
            state != .ready && state != .checking && !(members(preferring: engine).isEmpty && members(backedBy: engine).isEmpty)
        }
        if let (engine, state) = problems.first {
            return ("\(engine.rawValue) \(state.label)" + (problems.count > 1 ? " 等 \(problems.count) 项" : ""), state.color)
        }
        let count = all.filter { $0.1.usable }.count
        return count == 0 ? ("没有可用的 AI", AIHealth.empty.color) : ("\(count) 个 AI 可用", AIHealth.ready.color)
    }
}

/// Single entry for all accounts.
struct AIStatusButton: View {
    let store: AppStore
    @State private var opened = false

    var body: some View {
        let summary = store.aiSummary
        Button { opened = true } label: {
            HStack(spacing: 6) {
                Circle().fill(summary.color).frame(width: 8, height: 8)
                Text(summary.text).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
            }
        }
        .help("查看每个 AI 能不能用、还剩多少额度")
        .popover(isPresented: $opened, arrowEdge: .bottom) {
            AIStatusPanel(store: store) { opened = false }
        }
    }
}

struct AIStatusPanel: View {
    let store: AppStore
    let close: () -> Void
    @State private var noting = false
    @State private var entry = ""

    var body: some View {
        let maxContent = min(600, max(240, (NSScreen.main?.visibleFrame.height ?? 800) - 205))
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("AI 状态").font(.headline)
                if let checked = store.lastCheck {
                    Text(checked.formatted(date: .omitted, time: .shortened) + " 检查")
                        .font(.caption).foregroundStyle(Palette.fine)
                }
                Spacer()
                Button("连接设置") {
                    close()
                    Task { try? await Task.sleep(for: .milliseconds(250)); store.showSetup = true }
                }.controlSize(.small)
                let busy = store.checking || !store.balances.loading.isEmpty
                Button(busy ? "检查中…" : "重新检查") {
                    Task { await store.checkLogin(includePlans: true, force: true) }
                }.controlSize(.small).disabled(busy)
            }
            ViewThatFits(in: .vertical) {
                content.fixedSize(horizontal: false, vertical: true)
                ScrollView { content }.frame(height: maxContent)
            }.frame(maxHeight: maxContent)
        }
        .font(.system(size: 13)).foregroundStyle(Palette.ink).padding(16)
        .frame(width: 402)
        .fixedSize(horizontal: false, vertical: true).background(Palette.paper)
        .onChange(of: store.checking, initial: true) { _, checking in
            // A popover is transient. Closing it must not discard an in-flight reading.
            if !checking { Task { await store.openAIStatus() } }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Engine.allCases, id: \.self) { engine in
                Divider()
                row(engine)
            }
            Divider()
            TeamEngineSwitch(store: store)
            let missing = store.membersWithoutBackup
            if !missing.isEmpty {
                Divider()
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "lightbulb").foregroundStyle(Palette.fine)
                    Text("\(names(missing)) 还没设置备用 AI，额度用完时会停工。").fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button("去设置") {
                        close()
                        // Let the popover go before a sheet takes its place.
                        Task { try? await Task.sleep(for: .milliseconds(250)); store.employees.editing = store.form(for: missing[0]) }
                    }.controlSize(.small).disabled(store.workspace.roles[missing[0]]?.current != nil)
                }
            }
        }
    }

    private func names(_ roles: [Role]) -> String {
        roles.prefix(3).map(\.title).joined(separator: "、") + (roles.count > 3 ? " 等 \(roles.count) 人" : "")
    }

    private func row(_ engine: Engine) -> some View {
        let health = store.health(engine)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Circle().fill(health.color).frame(width: 8, height: 8)
                Text(engine.displayName).fontWeight(.semibold)
                Text(store.balances.checkingLogin.contains(engine) ? "检查连接中…" : health.label)
                    .foregroundStyle(health.color)
                Spacer()
                if engine != .claude && store.status[engine] == "已登录" { Link("官网看额度 ↗", destination: usageURL(engine)).font(.callout) }
            }
            Text(duty(engine)).font(.callout).foregroundStyle(Palette.fine)
            if engine == .claude && store.status[engine] != "已登录" && health != .previous {
                if health == .blocked(CageRuntime.State.offlineLabel) { planDetails(engine) }
                if health != .checking {
                    Button("检查虚拟环境") { close(); store.openDesktop() }.controlSize(.small)
                }
            } else { details(engine, health) }
        }
    }

    private func duty(_ engine: Engine) -> String {
        let main = store.members(preferring: engine), spare = store.members(backedBy: engine)
        let parts = [main.isEmpty ? nil : "\(names(main)) 在用", spare.isEmpty ? nil : "\(names(spare)) 的备用"].compactMap { $0 }
        return parts.isEmpty ? "暂时没有成员使用" : parts.joined(separator: "，")
    }

    @ViewBuilder private func details(_ engine: Engine, _ health: AIHealth) -> some View {
        switch health {
        case .signedOut, .missing:
            HStack {
                Text(health == .missing ? "这台 Mac 还没装。" : "登录后就能用。").font(.callout)
                ToolFix(store: store, engine: engine)
            }
            if let note = store.setupNotes[engine] { Text(note).font(.callout).foregroundStyle(.red) }
        case .unknown:
            Text("没能确认登录状态（\(store.status[engine] ?? "")），请稍后重新检查。").font(.callout)
        case .checking, .blocked: EmptyView()
        case .ready, .low, .empty, .previous:
            if health == .previous, let time = store.balances.confirmed[engine] {
                Text("本次未能确认，最近登录检查通过于 " + time.formatted(Self.stamp))
                    .font(.caption).foregroundStyle(Palette.fine)
            }
            if engine == .codex, let quota = store.quota {
                let stale = store.codexQuotaError != nil || quota.outdated(at: Date()) || health == .previous
                ForEach(Array(quota.windows.enumerated()), id: \.offset) { _, window in
                    HStack(spacing: 8) {
                        Text(period(window)).frame(width: 72, alignment: .leading)
                        ProgressView(value: max(0, 100 - window.usedPercent), total: 100).tint(stale ? Palette.fine : health.color)
                        Text("剩 \(window.remaining)").monospacedDigit().frame(width: 76, alignment: .trailing)
                    }.font(.callout)
                    if let reset = window.resetsAt {
                        Text("\(Date(timeIntervalSince1970: reset).formatted(Self.stamp)) 恢复").font(.caption).foregroundStyle(Palette.fine)
                    }
                }
                if let credits = quota.credits, credits == "不限" || (Double(credits) ?? 0) > 0 {
                    Text("用完后还可使用额外购买的点数：\(credits)").font(.callout)
                }
                HStack {
                    if store.balances.readingCodex { Text("更新中…") }
                    else if let error = store.codexQuotaError { Text(error) }
                    Spacer(minLength: 0)
                    Text((stale || store.balances.readingCodex ? "上次读数 " : "更新于 ") + quota.checked.formatted(Self.stamp))
                        .fixedSize()
                }.font(.caption).foregroundStyle(stale ? AIHealth.empty.color : Palette.fine)
            } else if health == .previous && store.balances.reports[engine] == nil {
                EmptyView()
            } else if engine == .codex {
                Text(store.balances.readingCodex ? "正在读取剩余额度…" : store.codexQuotaError ?? "请重新检查剩余额度。").font(.callout)
            } else {
                if health == .empty, let until = store.exhausted[engine] {
                    Text("\(until.formatted(Self.stamp)) 后会再试一次。").font(.callout)
                }
                planDetails(engine)
            }
        }
    }

    @ViewBuilder private func planDetails(_ engine: Engine) -> some View {
        let loading = store.balances.loading.contains(engine)
        if let report = store.balances.reports[engine] {
            let old = report.outdated(at: Date())
            ForEach(report.meters.filter { ($0.reset ?? .distantFuture) > Date() }, id: \.name) { meter in
                HStack(spacing: 8) {
                    Text(meter.name).frame(width: 72, alignment: .leading)
                    ProgressView(value: meter.remaining, total: 100)
                        .tint(old ? Palette.fine : (meter.used >= 85 ? AIHealth.empty.color : AIHealth.ready.color))
                    Text("剩 \(meter.label)").monospacedDigit().frame(width: 76, alignment: .trailing)
                }.font(.callout)
                if let reset = meter.reset {
                    Text("\(reset.formatted(Self.stamp)) 重置").font(.caption).foregroundStyle(Palette.fine)
                }
            }
            HStack(spacing: 6) {
                if let detail = report.detail { Text(detail) }
                Spacer(minLength: 0)
                Text(loading ? "更新中…" : (old ? "上次读数 " : "更新于 ") + report.observed.formatted(Self.stamp))
            }.font(.caption).foregroundStyle(old ? AIHealth.empty.color : Palette.fine)
            if let error = store.balances.errors[engine], !loading {
                Text(error).font(.caption).foregroundStyle(Palette.fine)
            }
        } else if loading || store.balances.checkingLogin.contains(engine) {
            Text("正在读取剩余额度…").font(.callout).foregroundStyle(Palette.fine)
        } else {
            Text(store.balances.errors[engine] ?? "暂时读不到额度，请重新检查").font(.callout).foregroundStyle(Palette.fine)
            if engine == .cursor { cursorNote }
        }
    }

    /// Preserve existing account-specific notes when the CLI cannot provide usage.
    @ViewBuilder private var cursorNote: some View {
        HStack(spacing: 6) {
            if let note = store.cursorNote {
                Text("你在 \(note.recorded.formatted(Self.stamp)) 记的：剩 \(note.percent)%")
            }
            if let key = store.cursorNoteKey, !noting {
                Button(store.cursorNote == nil ? "手动记一下" : "修改") {
                    entry = store.cursorNote.map { String($0.percent) } ?? ""
                    noting = true
                }.buttonStyle(.link)
                if store.cursorNote != nil { Button("清除") { store.setNote(nil, key: key) }.buttonStyle(.link) }
            }
        }.font(.callout).foregroundStyle(Palette.fine)
        if noting, let key = store.cursorNoteKey {
            HStack(spacing: 6) {
                Text("还剩")
                TextField("0–100", text: $entry).frame(width: 60).textFieldStyle(.roundedBorder)
                Text("%")
                Button("保存") {
                    if let value = Int(entry), (0...100).contains(value) {
                        store.setNote(CursorNote(percent: value, recorded: Date()), key: key)
                        noting = false
                    }
                }.disabled(!(Int(entry).map { (0...100).contains($0) } ?? false))
                Button("取消") { noting = false }
            }.font(.callout).controlSize(.small)
        }
    }

    private func period(_ window: UsageWindow) -> String {
        guard let minutes = window.windowDurationMins, minutes > 0 else { return "当前额度" }
        if minutes == 10080 { return "每周额度" }
        if minutes % 1440 == 0 { return "\(minutes / 1440) 天额度" }
        return minutes % 60 == 0 ? "\(minutes / 60) 小时额度" : "\(minutes) 分钟额度"
    }

    private func usageURL(_ engine: Engine) -> URL {
        let address = switch engine {
        case .claude: "https://claude.ai/settings/usage"
        case .cursor: "https://cursor.com/dashboard/usage"
        case .codex: "https://chatgpt.com/codex/settings/usage"
        }
        return URL(string: address)!
    }

    private static let stamp = Date.FormatStyle(locale: Locale(identifier: "zh_CN")).month().day().hour().minute()
}

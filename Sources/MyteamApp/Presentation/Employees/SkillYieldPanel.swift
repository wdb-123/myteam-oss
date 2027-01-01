import SwiftUI
import MyteamCore

struct SkillYieldPanel: View {
    let store: AppStore
    let projectID: UUID?
    init(store: AppStore, projectID: UUID? = nil) {
        self.store = store
        self.projectID = projectID
        _review = State(initialValue: projectID == nil)
    }
    @Environment(\.dismiss) private var dismiss
    @State private var selected: SkillRun?
    @State private var review: Bool
    @State private var memory = false
    @State private var duty = ""
    private var history: [SkillRun] {
        (store.business.skillRuns ?? []).filter { projectID == nil || $0.projectID == projectID }
    }
    private var entries: [SkillRun] {
        history.reversed().filter { $0.review == review && (duty.isEmpty || $0.duty == duty) }
    }

    private func projectLabel(_ entry: SkillRun) -> String? {
        guard let id = entry.projectID, let work = entry.work else { return nil }
        let who = store.workspace.employees.first { $0.id == entry.member }?.shortName ?? entry.duty
        let title = store.projects.first { $0.id == id }?.title ?? "历史项目"
        return [title, work.name, who].joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("技能用量与收益").scaledFont(.title3.bold())
                Spacer()
                Picker("岗位", selection: $duty) {
                    Text("全部岗位").tag("")
                    ForEach(Set(history.map(\.duty) + (store.business.memoryRuns ?? []).map(\.duty)).sorted(), id: \.self) { Text($0).tag($0) }
                }.labelsHidden().frame(width: 135)
                Toggle("记忆用量", isOn: $memory).toggleStyle(.button)
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if memory {
                let rows = store.business.memoryReport(members: store.workspace.employees, duty: duty, project: projectID)
                Text("近 28 天 · 最近 1,000 次内成功的单次员工任务。Token 是整次任务的用量。命中表示搜到会话，不代表结论有效。").foregroundStyle(Palette.fine)
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if rows.isEmpty { Text("还没有可统计的任务。") }
                        ForEach(rows.indices, id: \.self) { i in
                            Text(verbatim: rows[i]).frame(maxWidth: .infinity, alignment: .leading).card(0.75)
                        }
                    }.padding(2)
                }
            } else {
                skillDetails
            }
        }.scaledFont(.system(size: 13)).padding(18).frame(width: 660, height: 525)
        .background(Palette.canvas).foregroundStyle(Palette.ink)
        .sheet(item: $selected) { SkillYieldEditor(store: store, item: $0) }
    }

    @ViewBuilder private var skillDetails: some View {
        if let projectID {
            Text(store.projects.first { $0.id == projectID }?.title ?? "项目任务").scaledFont(.headline)
        } else {
            Picker("记录", selection: $review) {
            Text("HR 对照评测").tag(true)
            Text("实际任务与收益").tag(false)
            }.pickerStyle(.segmented)
        }
        if review {
            let totals = entries.compactMap { $0.comparison?.total ?? $0.usage?.total }
            Text("可计量 \(totals.count) / \(entries.count) 轮　共 \(totals.reduce(0,+)) token").bold()
            Text("模拟评分只用于筛选。无退步时，提分且单位产出不降，或同分节省至少 10% 才送审。").foregroundStyle(Palette.fine)
        } else {
            let stats = SkillReturn(entries)
            Text("实际任务 \(stats.count) 次　已计量 \(stats.measured) 次，共 \(stats.measuredTokens) token　收益可核算 \(stats.confirmed) 次").bold()
            Text("已核算 \(stats.yuan.formatted()) 元 / \(stats.tokens) token　每千 token \(stats.perThousand.map { $0.formatted(.number.precision(.fractionLength(2))) + " 元" } ?? "待核实")")
            Text("按技能组合与版本汇总。未确认收益或用量缺失的任务不计入比率。无收益请明确填 0。").foregroundStyle(Palette.fine)
        }
        Divider()
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if entries.isEmpty { Text("还没有记录。新任务完成后会显示在这里。").foregroundStyle(Palette.fine) }
                if !review {
                    if let focus = SkillReturn.priorities(entries, now: Date()).first {
                        Text("建议优先复测 \(focus.duty) · \(focus.label)。近 28 天每千 token 净收益下降或非正，涉及 \(focus.tokens) 个已核算 token。")
                            .foregroundStyle(Palette.fine)
                    }
                    let groups = Dictionary(grouping: entries) { $0.duty + " · " + $0.label + " · " + $0.model }
                    ForEach(groups.keys.sorted(), id: \.self) { key in
                        let stats = SkillReturn(groups[key] ?? [])
                        HStack {
                            Text(key).lineLimit(2)
                            Spacer()
                            Text("\(stats.measuredTokens) token · \(stats.confirmed)/\(stats.count) 次 · " + (stats.perThousand.map { $0.formatted(.number.precision(.fractionLength(2))) + " 元/千 token" } ?? "待核实"))
                        }.scaledFont(.caption)
                    }
                }
                ForEach(entries) { entry in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(entry.date.formatted(date: .numeric, time: .shortened) + " · " + entry.model).scaledFont(.caption).foregroundStyle(Palette.fine)
                        if let test = entry.comparison {
                            Text("\(test.duty) · \(test.name)　\(test.baseline)/8 → \(test.trial)/8").bold()
                            Text(test.recommendation)
                            Text(test.report.replacingOccurrences(of: "## Token 用量\n", with: "")).scaledFont(.caption).textSelection(.enabled)
                        } else {
                            HStack {
                                Text(entry.duty + " · " + entry.label).bold()
                                Spacer()
                                if !entry.review {
                                    Button(entry.yuan.map { $0.formatted() + " 元 · 修改" } ?? "登记收益") { selected = entry }
                                }
                            }
                            if let text = projectLabel(entry) { Text(text).scaledFont(.caption) }
                            if let record = store.workspace.runs.last(where: { $0.id == entry.id }) {
                                Text(record.instruction).lineLimit(2)
                            }
                            Text(entry.usage.map { $0.detail + " token" } ?? (entry.review ? "未进行完整对照" : "用量未知")).scaledFont(.caption)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).card(0.75)
                }
            }.padding(1)
        }
    }
}

private struct SkillYieldEditor: View {
    let store: AppStore
    let item: SkillRun
    @Environment(\.dismiss) private var dismiss
    @State private var amount = ""
    @State private var proof = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("登记实际收益 · " + item.label).bold()
            Text("填已核实的新增毛利或实际节省额，扣除相关支出。允许负数。同一收益只归入一次。")
            TextField("净收益（元）", text: $amount)
            TextField("凭据编号或核算依据，不填客户隐私", text: $proof)
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                if item.yuan != nil { Button("撤销登记") { save(nil) } }
                Spacer()
                Button("取消") { dismiss() }
                Button("保存") {
                    guard amount.wholeMatch(of: /-?[0-9]{1,12}(\.[0-9]{1,2})?/) != nil,
                          let value = Decimal(string: amount, locale: Locale(identifier: "en_US_POSIX")) else {
                        error = "请填写金额，最多两位小数。"
                        return
                    }
                    save(value)
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(18).frame(width: 420)
        .onAppear {
            amount = item.yuan.map { NSDecimalNumber(decimal: $0).stringValue } ?? ""
            proof = item.evidence ?? ""
        }
    }

    private func save(_ value: Decimal?) {
        do {
            try store.updateBusiness { try $0.confirmYield(item.id, yuan: value, evidence: proof) }
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

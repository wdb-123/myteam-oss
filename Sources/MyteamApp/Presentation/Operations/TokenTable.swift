import SwiftUI
import MyteamCore

/// Opened from Settings, so usage stays at hand while the operations page is hidden.
struct TokenSheet: View {
    let store: AppStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Token 用量").scaledFont(.title2.bold())
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            TokenTable(store: store)
        }.padding(20).frame(width: 860, height: 600).foregroundStyle(Palette.ink).background(Palette.paper)
    }
}

/// One row per employee. Drill-down uses the receipt's run ID, never a chat search.
struct TokenTable: View {
    let store: AppStore
    @State private var days = 7
    @State private var tool: Engine?
    @State private var selected: String?
    @State private var highest = true

    var body: some View {
        let calls = store.tokenBook.recent(days: days).filter { tool == nil || tool == $0.engine }
        let team = store.tokenMembers(calls)
        let summary = TokenSummary(calls)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(selected == nil ? "员工统计表" : "调用明细").scaledFont(.headline)
                Spacer()
                Picker("日期", selection: $days) {
                    Text("今天").tag(1)
                    Text("近 7 天").tag(7)
                    Text("近 30 天").tag(30)
                    Text("全部").tag(0)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Picker("工具", selection: $tool) {
                    Text("全部工具").tag(Engine?.none)
                    ForEach(Engine.allCases, id: \.self) { engine in
                        Text(engine.displayName).tag(Optional(engine))
                    }
                }.labelsHidden().frame(width: 135)
            }
            Text(calls.isEmpty ? "此时段暂无调用" : "全员 \(calls.count) 次调用 · " + summary.label)
                .scaledFont(.callout.weight(.medium)).monospacedDigit().textSelection(.enabled)
            if let member = team.first(where: { $0.id == selected }) {
                details(member)
            } else {
                ScrollView([.horizontal, .vertical]) {
                    VStack(spacing: 0) {
                        values(["员工", "调用", "未知", "输入", "其中缓存", "输出", "总 Token"])
                            .scaledFont(.caption).foregroundStyle(Palette.fine)
                        ForEach(team) { person in
                            Divider()
                            Button { selected = person.id } label: {
                                let sum = person.sum
                                let known = sum.count > sum.unknown
                                values([person.name, String(sum.count), String(sum.unknown),
                                        known ? sum.input.formatted() : "—", known ? sum.cached?.formatted() ?? "—" : "—",
                                        known ? sum.output.formatted() : "—", known ? sum.total.formatted() : "—"])
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain).help("查看\(person.name)的每次调用")
                        }
                    }.padding(.horizontal, 4)
                }.defaultScrollAnchor(.topLeading)
            }
            Text("总量 = 输入 + 输出。输入含缓存读取，未知用量不计入合计。各平台计费规则不同。")
                .scaledFont(.caption).foregroundStyle(Palette.fine)
        }.foregroundStyle(Palette.ink).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func values(_ columns: [String]) -> some View {
        HStack(spacing: 8) {
            ForEach(columns.indices, id: \.self) { i in
                Text(verbatim: columns[i]).lineLimit(1).truncationMode(.tail).help(columns[i])
                    .fontWeight(i == 6 ? .semibold : .regular)
                    .frame(width: [150, 48, 46, 106, 105, 87, 112][i], alignment: i == 0 ? .leading : .trailing)
            }
        }.monospacedDigit().padding(.vertical, 9)
    }

    private func details(_ person: AppStore.TokenMember) -> some View {
        let sorted = person.calls.sorted { a,b in
            let lhs = a.usage?.total ?? -1, rhs = b.usage?.total ?? -1
            return highest && lhs != rhs ? lhs > rhs : a.date > b.date
        }
        let titles = Dictionary(store.workspace.runs.map { ($0.id, $0.instruction) }, uniquingKeysWith: { a, _ in a })
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button { selected = nil } label: { Label("全员", systemImage: "chevron.left") }.buttonStyle(.link)
                Text(person.name).scaledFont(.headline)
                Spacer()
                Picker("排序", selection: $highest) {
                    Text("消耗最高").tag(true)
                    Text("最新").tag(false)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
            }
            Text(sorted.isEmpty ? "此时段暂无调用" : "\(sorted.count) 次调用 · " + person.sum.label).scaledFont(.callout)
            ScrollView([.horizontal, .vertical]) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    values(["时间", "状态", "工具", "输入", "其中缓存", "输出", "总 Token"])
                        .scaledFont(.caption).foregroundStyle(Palette.fine)
                    ForEach(sorted) { row in
                        Divider()
                        let time = row.date.formatted(.dateTime.month(.twoDigits).day().hour().minute().second())
                        let tool = row.engine == .claude ? "Cage" : row.engine.rawValue
                        let usage = row.usage
                        values([time, row.failed ? "中断" : "完成", tool,
                                usage?.input.formatted() ?? "—", usage?.cached?.formatted() ?? "—",
                                usage?.output.formatted() ?? "—", usage?.total.formatted() ?? "未知"])
                        let task = titles[row.message].map { TokenReceipt.taskTitle($0) } ?? row.activity
                        Text(verbatim: (row.model.map { $0 + "  ·  " } ?? "") + task)
                            .scaledFont(.callout).foregroundStyle(Palette.fine).lineLimit(1)
                            .frame(width: 702, alignment: .leading).padding(.bottom, 9).help(task)
                    }
                }.textSelection(.enabled).padding(.horizontal, 4)
            }.defaultScrollAnchor(.topLeading)
        }
    }
}

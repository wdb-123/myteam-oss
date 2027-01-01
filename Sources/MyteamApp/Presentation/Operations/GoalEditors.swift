import SwiftUI
import MyteamCore

func input(_ amount: Decimal?) -> String {
    amount.map { NSDecimalNumber(decimal:$0).stringValue } ?? ""
}

struct AccountsEditor: View {
    let store: AppStore
    let key: String
    @Environment(\.dismiss) private var dismiss
    @State private var target: String
    @State private var revenue: String
    @State private var costs: String
    @State private var source: String
    @State private var lines: [CostLine]
    @State private var error: String?

    private struct CostLine: Identifiable {
        let id = UUID()
        var name = ""
        var amount = ""
    }
    private var linesTotal: Decimal? {
        let amounts = lines.map { (try? readNumber($0.amount)) ?? nil }
        return amounts.contains { $0 == nil } ? nil : amounts.compactMap { $0 }.reduce(0, +)
    }

    init(store: AppStore, key: String, month: OperatingMonth) {
        self.store = store
        self.key = key
        _target = State(initialValue:input(month.target))
        _revenue = State(initialValue:input(month.revenue))
        _costs = State(initialValue:input(month.costs))
        _source = State(initialValue:month.source)
        _lines = State(initialValue:month.costBreakdown.map { CostLine(name:$0.name,amount:input($0.amount)) })
    }

    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Text("\(key) · 团队经营（元）").scaledFont(.title2.bold())
            Text("按同一月度口径录入。个人验收额、获客额和节省工时不再累计到收入。").foregroundStyle(Palette.fine)
            Form {
                TextField("月度利润目标",text:$target,prompt:Text("目标经营结余"))
                TextField("已确认收入",text:$revenue,prompt:Text("不含尚未履约的意向订单"))
                if lines.isEmpty {
                    TextField("全部经营成本",text:$costs,prompt:Text("含交付、人力、模型、推广等"))
                } else {
                    LabeledContent("全部经营成本",value:linesTotal.map { number($0) } ?? "请补全明细金额")
                }
                TextField("来源与截至日期",text:$source,prompt:Text("如：截至月末的财务汇总表"))
            }
            HStack {
                Text("成本明细").fontWeight(.semibold)
                Spacer()
                Button("加一条") { lines.append(CostLine(amount:lines.isEmpty ? costs : "")) }
            }
            if !lines.isEmpty {
                ScrollView {
                    VStack(spacing:6) {
                        ForEach($lines) { $line in
                            HStack {
                                TextField("名称",text:$line.name,prompt:Text("如：Codex 月费、投流、人力"))
                                TextField("金额",text:$line.amount).frame(width:100)
                                Button {
                                    if lines.count == 1 { costs = line.amount }
                                    lines.removeAll { $0.id == line.id }
                                } label: { Image(systemName:"minus.circle") }.buttonStyle(.plain).help("删除这条").accessibilityLabel("删除这条成本")
                            }.labelsHidden()
                        }
                    }.padding(2)
                }.frame(height:min(150,CGFloat(lines.count) * 30 + 4))
            }
            Text("空白代表未知。经营结余为管理口径，不等于现金流或税后净利润。").scaledFont(.callout)
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    do {
                        var month = store.operatingMonth(key)
                        month.target = try readNumber(target)
                        month.revenue = try readNumber(revenue)
                        if lines.isEmpty {
                            month.costs = try readNumber(costs)
                            month.costItems = nil
                        } else {
                            month.costItems = try lines.map { line in
                                guard let amount = try readNumber(line.amount) else { throw ClientError("请填写「\(line.name)」的金额。") }
                                return CostItem(line.name.trimmingCharacters(in:.whitespacesAndNewlines),amount)
                            }
                            month.costs = linesTotal
                        }
                        month.source = source
                        try store.saveMonth(month,key:key)
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
            }
        }.textFieldStyle(.roundedBorder).padding(22).frame(width:490).background(Palette.paper)
    }
}

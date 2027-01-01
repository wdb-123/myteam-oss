import SwiftUI
import MyteamCore

let moneyGreen = Color(red:0.19,green:0.40,blue:0.25)

func number(_ value: Decimal?) -> String {
    value?.formatted(.number.precision(.fractionLength(0...2))) ?? "未录入"
}

func money(_ value: Decimal) -> String { (value < 0 ? "−¥" : "¥") + number(abs(value)) }

func readNumber(_ text: String) throws -> Decimal? {
    let value = text.trimmingCharacters(in:.whitespacesAndNewlines)
    if value.isEmpty { return nil }
    guard value.range(of:#"^[0-9]{1,14}(\.[0-9]{1,2})?$"#,options:.regularExpression) != nil,
          let amount = Decimal(string:value,locale:Locale(identifier:"en_US_POSIX")) else {
        throw ClientError("请填非负数字，最多两位小数，不带单位或千分号。")
    }
    return amount
}

func percent(_ value: Decimal?) -> String? { value.map { "\($0.formatted(.number.precision(.fractionLength(0...1))))%" } }
func dayText(_ date: Date) -> String { date.formatted(Date.FormatStyle(locale: Locale(identifier: "zh_CN")).month().day()) }

/// Finance first, then what drives it. Members are not scored here.
struct OperationsPanel: View {
    enum Section: String, CaseIterable { case overview = "总览", tokens = "Token", channels = "获客渠道", products = "产品", supply = "供应与生产", voice = "售后与需求" }

    let store: AppStore
    let compose: (String) -> Void
    /// The classic look names the page in its own tab.
    var titled = true
    @Binding var section: Section
    @State private var date = Date()
    @State private var editingAccounts = false
    @State private var sheet: Editor?

    private enum Editor: Identifiable {
        case product(Product), purchase(Purchase), batch(Batch), issue(Issue)
        var id: UUID {
            switch self {
            case .product(let item): item.id
            case .purchase(let item): item.id
            case .batch(let item): item.id
            case .issue(let item): item.id
            }
        }
    }

    private var period: String { AppStore.period(date) }

    var body: some View {
        let month = store.operatingMonth(period)
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                if titled { Text("运营中心").scaledFont(.system(size: 18, weight: .bold)) }
                Picker("板块", selection: $section) { ForEach(Section.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                    .labelsHidden().pickerStyle(.segmented).frame(maxWidth: 550)
                Spacer(minLength: 0)
            }
            if section == .tokens {
                Divider()
                if store.activePage == .books { TokenTable(store: store) }
            } else {
                let book = store.business
                let figures = BusinessFigures(book, customers: store.customers)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        switch section {
                        case .tokens: EmptyView()
                        case .overview:
                            if period == AppStore.period() { GoalBar(store: store) }
                            overview(month, book, figures)
                        case .channels: channels(figures)
                        case .products: products(book, figures)
                        case .supply: supply(book, figures)
                        case .voice: voice(book, figures)
                        }
                    }.padding(1).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .sheet(isPresented: $editingAccounts) { AccountsEditor(store: store, key: period, month: month) }
        .sheet(item: $sheet) { item in
            switch item {
            case .product(let value): ProductEditor(store: store, item: value)
            case .purchase(let value): PurchaseEditor(store: store, item: value)
            case .batch(let value): BatchEditor(store: store, item: value)
            case .issue(let value): IssueEditor(store: store, item: value)
            }
        }
    }

    // MARK: Overview

    @ViewBuilder private func overview(_ month: OperatingMonth, _ book: Business, _ figures: BusinessFigures) -> some View {
        let people = CustomerFigures(store.customers)
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text("财务").scaledFont(.system(size: 15, weight: .semibold))
                Spacer()
                monthButton(-1)
                Button(period) { date = Date() }.buttonStyle(.plain).monospacedDigit().help("回到本月")
                monthButton(1)
                Button("更新数据") { editingAccounts = true }.buttonStyle(SoftButton())
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 122), spacing: 12, alignment: .topLeading)], spacing: 12) {
                figure("经营结余", month.balance.map(money), color: month.balance.map { $0 < 0 ? alertOrange : moneyGreen }, size: 26)
                figure("确认收入", month.revenue.map(money), size: 20)
                figure("经营成本", month.costs.map(money), size: 20)
                figure("利润率", percent(month.balance.flatMap { balance in month.revenue.flatMap { $0 > 0 ? balance / $0 * 100 : nil } }), size: 20)
                figure("利润目标", month.target.map(money), size: 20)
                figure("还差收入", month.gap.map { money(max($0, 0)) }, size: 20)
            }
            let lines = month.costBreakdown.sorted { $0.amount > $1.amount }
            if !lines.isEmpty, let total = month.costs, total > 0 {
                Divider()
                ForEach(lines) { line in
                    HStack(spacing: 12) {
                        Text(line.name).lineLimit(1).frame(width: 130, alignment: .leading)
                        ProgressView(value: min(1, max(0, NSDecimalNumber(decimal: line.amount / total).doubleValue))).tint(Palette.fine)
                        Text(money(line.amount)).monospacedDigit().frame(width: 100, alignment: .trailing)
                    }
                }
            }
        }.card(0.75)
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 14)], spacing: 14) {
            area("获客", .channels, [("付费客户", "\(people.paying) 家"), ("获客成本", people.acquisitionCost.map(money)), ("复购率", people.repeatRate.map { "\($0)%" })])
            area("产品与创新", .products, [("在售产品", "\(book.products.filter { $0.stage == .selling }.count) 个"), ("新产品收入占比", percent(figures.newProductShare)), ("已交付需求", "\(figures.demandsDelivered) 项")])
            area("供应与生产", .supply, [("准时交付率", percent(figures.onTime)), ("比预算", figures.overBudget.map(difference)), ("良品率", percent(figures.yield))])
            area("售后与需求", .voice, [("待处理售后", "\(figures.openService) 个"), ("待修 Bug", "\(figures.openBugs) 个"), ("待评估需求", "\(figures.openDemands) 个")])
        }
    }

    private func difference(_ value: Decimal) -> String { value > 0 ? "超 \(money(value))" : value < 0 ? "省 \(money(-value))" : "持平" }

    private func area(_ title: String, _ target: Section, _ items: [(String, String?)]) -> some View {
        Button { section = target } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack { Text(title).scaledFont(.system(size: 15, weight: .semibold)); Spacer(); Image(systemName: "chevron.right").scaledFont(.system(size: 11)).foregroundStyle(Palette.fine) }
                HStack(alignment: .top) { ForEach(items, id: \.0) { figure($0.0, $0.1, size: 18) } }
            }.card().contentShape(Rectangle())
        }.buttonStyle(.plain).help("查看\(title)")
    }

    private func monthButton(_ delta: Int) -> some View {
        Button { date = Calendar(identifier: .gregorian).date(byAdding: .month, value: delta, to: date) ?? date } label: { Image(systemName: delta < 0 ? "chevron.left" : "chevron.right") }
            .buttonStyle(.plain).help(delta < 0 ? "上月" : "下月").accessibilityLabel(delta < 0 ? "上月" : "下月")
    }

    private func figure(_ label: String, _ value: String?, color: Color? = nil, size: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).scaledFont(.system(size: 12)).foregroundStyle(Palette.fine)
            Text(value ?? "暂无").scaledFont(.system(size: value == nil ? 14 : size, weight: .semibold)).monospacedDigit()
                .foregroundStyle(value == nil ? Palette.fine : color ?? Palette.ink).lineLimit(1).minimumScaleFactor(0.6).frame(height: size + 6)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Lists

    private func title(_ text: String, _ note: String = "", add: String? = nil, action: @escaping () -> Void = {}) -> some View {
        HStack {
            Text(text).scaledFont(.system(size: 15, weight: .semibold))
            Text(note).foregroundStyle(Palette.fine).lineLimit(1)
            Spacer()
            if let add { Button("＋ \(add)", action: action).buttonStyle(SoftButton()) }
        }
    }

    private func table(_ head: [String], _ rows: [(id: String, cells: [String?], open: (() -> Void)?)], empty: String) -> some View {
        VStack(spacing: 0) {
            if rows.isEmpty {
                Text(empty).foregroundStyle(Palette.fine).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
            } else {
                ScrollView(.horizontal) {
                    VStack(spacing: 0) {
                        cells(head.map(Optional.some)).scaledFont(.caption).foregroundStyle(Palette.fine).padding(.bottom, 6)
                        ForEach(rows, id: \.id) { row in
                            Divider()
                            if let open = row.open { Button(action: open) { cells(row.cells).frame(height: 36).contentShape(Rectangle()) }.buttonStyle(.plain).help("编辑") }
                            else { cells(row.cells).frame(height: 36) }
                        }
                    }.containerRelativeFrame(.horizontal) { length, _ in max(length, CGFloat(head.count) * 104) }
                }.fixedSize(horizontal: false, vertical: true)

            }
        }.card()
    }

    private func cells(_ items: [String?]) -> some View {
        HStack(spacing: 12) {
            ForEach(items.indices, id: \.self) { i in
                Text(items[i] ?? "暂无").foregroundStyle(items[i] == nil ? Palette.fine : Palette.ink).lineLimit(1).monospacedDigit()
                    .fontWeight(i == 0 ? .medium : .regular).frame(maxWidth: .infinity, alignment: i == 0 ? .leading : .trailing)
            }
        }
    }

    @ViewBuilder private func channels(_ figures: BusinessFigures) -> some View {
        title("获客渠道", "按客户的「来源」统计", add: "客户") { store.navigate(to: .customers) }
        table(["渠道", "客户", "付费", "收款", "获客成本", "渠道回报率"], figures.channels.map { item in
            (item.id, [item.id, "\(item.customers)", "\(item.paying)", money(item.received), item.cost.map(money), percent(item.returnRate)], { store.navigate(to: .customers) })
        }, empty: "还没有客户。在「客户」里填写来源后，这里会比较每个渠道。")
        Text("回报率 =（收款 − 获客成本）÷ 获客成本，未扣除交付成本。渠道里有客户没填成本时显示「暂无」。").scaledFont(.callout).foregroundStyle(Palette.fine)
    }

    @ViewBuilder private func products(_ book: Business, _ figures: BusinessFigures) -> some View {
        title("产品", "创新看新产品带来多少收入", add: "产品") { sheet = .product(Product()) }
        HStack { figure("近一年新产品收入占比", percent(figures.newProductShare), size: 20); figure("已交付的客户需求", "\(figures.demandsDelivered) 项", size: 20); figure("待评估需求", "\(figures.openDemands) 项", size: 20) }.card()
        table(["产品", "阶段", "累计收入", "累计投入", "收益率", "单件成本", "单件毛利率"], book.products.map { item in
            (item.id.uuidString, [item.name, item.stage.rawValue, item.revenue.map(money), item.spent.map(money), percent(item.returnRate), item.unitCost.map(money), percent(item.unitMargin)], { sheet = .product(item) })
        }, empty: "还没有产品。添加后可以记录收入、投入和 BOM 表。")
        Text("收益率 =（累计收入 − 累计投入）÷ 累计投入。单件成本来自 BOM 表，物料缺数量或单价时不计算。").scaledFont(.callout).foregroundStyle(Palette.fine)
    }

    @ViewBuilder private func supply(_ book: Business, _ figures: BusinessFigures) -> some View {
        HStack { figure("准时交付率", percent(figures.onTime), size: 20); figure("逾期未到", "\(figures.overdue) 单", color: figures.overdue > 0 ? alertOrange : nil, size: 20); figure("采购成本比预算", figures.overBudget.map(difference), size: 20); figure("良品率", percent(figures.yield), size: 20) }.card()
        title("采购", add: "采购单") { sheet = .purchase(Purchase()) }
        table(["物料", "供应商", "金额", "预算", "约定交期", "状态"], book.purchases.sorted { $0.due > $1.due }.map { item in
            (item.id.uuidString, [item.item, item.supplier, item.amount.map(money), item.budget.map(money), dayText(item.due), state(item)], { sheet = .purchase(item) })
        }, empty: "还没有采购单。")
        title("供应商")
        table(["供应商", "采购单", "金额", "准时交付率"], figures.suppliers.map { item in (item.id, [item.id, "\(item.orders)", money(item.amount), percent(item.onTime)], nil) }, empty: "录入采购单后自动汇总。")
        title("生产", add: "批次") { sheet = .batch(Batch()) }
        table(["批次", "产品", "计划", "完成", "良品", "交期", "状态"], book.batches.sorted { $0.due > $1.due }.map { item in
            (item.id.uuidString, [item.name, book.products.first { $0.id == item.product }?.name ?? "未指定", item.planned.map { number($0) }, item.made.map { number($0) }, item.good.map { number($0) }, dayText(item.due),
                                  item.finished == nil ? item.late() ? "已逾期" : "生产中" : item.late() ? "延迟完成" : "准时完成"], { sheet = .batch(item) })
        }, empty: "还没有生产批次。")
    }

    private func state(_ item: Purchase) -> String {
        switch (item.arrived != nil, item.onTime()) {
        case (true, true): "准时到货"
        case (true, _): "延迟到货"
        case (false, false): "已逾期"
        default: "未到货"
        }
    }

    @ViewBuilder private func voice(_ book: Business, _ figures: BusinessFigures) -> some View {
        title("售后与需求", "一个客户问题，可以变成话术、Bug 或产品需求", add: "记录问题") { sheet = .issue(Issue()) }
        if book.issues.isEmpty { Text("还没有记录。客户问了什么、卡在哪里，都先记在这里。").foregroundStyle(Palette.fine).card() }
        let open = book.issues.filter { $0.closed == nil }, closed = book.issues.filter { $0.closed != nil }
        ForEach(open.reversed()) { issue($0, book) }
        if !closed.isEmpty {
            title("已处理 \(closed.count)")
            ForEach(closed.reversed()) { issue($0, book) }
        }
    }

    private func issue(_ item: Issue, _ book: Business) -> some View {
        let product = book.products.first { $0.id == item.product }?.name
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(item.kind.rawValue).scaledFont(.caption.weight(.semibold)).padding(.horizontal, 7).padding(.vertical, 2).background(Palette.tan, in: Capsule())
                Text(item.text).fontWeight(.medium).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Text([item.customer, product ?? "", dayText(item.created)].filter { !$0.isEmpty }.joined(separator: " · ")).scaledFont(.caption).foregroundStyle(Palette.fine).lineLimit(1)
            }
            if !item.reply.isEmpty { Text("话术：\(item.reply)").foregroundStyle(Palette.fine).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            HStack(spacing: 8) {
                if item.closed == nil {
                    if item.kind == .bug {
                        Button("派给研发") { hand(item, product, to: "研发", "修复 Bug") }.buttonStyle(SoftButton()).help("把任务填进输入框，由你发送")
                    } else if item.kind == .demand {
                        Button("派给研发评估") { hand(item, product, to: "研发", "评估产品需求，给出价值、工作量和建议") }.buttonStyle(SoftButton()).help("把任务填进输入框，由你发送")
                    } else {
                        Button("写话术") { hand(item, product, to: "销售", "写售后话术") }.buttonStyle(SoftButton()).help("把任务填进输入框，由你发送")
                    }
                }
                Spacer()
                if item.closed == nil {
                    Menu("更多") {
                        Button("编辑") { sheet = .issue(item) }
                        if item.kind == .bug || item.kind == .demand {
                            Button("写话术") { hand(item, product, to: "销售", "写售后话术") }
                        }
                        if item.kind != .bug { Button("转成 Bug") { change(item) { $0.kind = .bug } } }
                        if item.kind != .demand { Button("转成需求") { change(item) { $0.kind = .demand } } }
                    }.menuStyle(.borderlessButton).fixedSize()
                } else {
                    Button("编辑") { sheet = .issue(item) }.buttonStyle(.link)
                }
                Button(item.closed == nil ? item.kind == .demand ? "标记已交付" : "标记已解决" : "重新打开") { change(item) { $0.closed = $0.closed == nil ? Date() : nil } }.buttonStyle(.link)
            }
        }.card()
    }

    private func change(_ item: Issue, _ edit: (inout Issue) -> Void) {
        do { try store.updateBusiness { book in if let i = book.issues.firstIndex(where: { $0.id == item.id }) { edit(&book.issues[i]) } } }
        catch { store.warning = error.localizedDescription }
    }

    /// Only fills the composer. The customer's name stays out of the prompt.
    private func hand(_ item: Issue, _ product: String?, to duty: String, _ work: String) {
        guard let member = store.active.first(where: { $0.duty == duty }) else { store.warning = "还没有\(duty)成员，请先新增。"; return }
        compose("@\(member.title) \(work)。客户原话：\(item.text)。\(product.map { "产品：\($0)。" } ?? "")先给我看，不要联系客户。")
    }
}

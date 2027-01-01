import SwiftUI
import MyteamCore

/// Keeps what was typed. Text that is not a valid amount becomes −1, which validation rejects on save.
private struct AmountField: View {
    let title: String
    @Binding var value: Decimal?
    @State private var text: String
    init(_ title: String, _ value: Binding<Decimal?>) {
        self.title = title
        _value = value
        _text = State(initialValue: input(value.wrappedValue))
    }
    var body: some View {
        TextField(title, text: $text, prompt: Text("未知请留空"))
            .onChange(of: text) { _, new in do { value = try readNumber(new) } catch { value = -1 } }
    }
}

struct OptionalDate: View {
    let title: String
    @Binding var date: Date?
    var body: some View {
        HStack {
            Toggle(title, isOn: Binding(get: { date != nil }, set: { date = $0 ? Date() : nil }))
            if let value = date { DatePicker("", selection: Binding(get: { value }, set: { date = $0 }), displayedComponents: .date).labelsHidden() }
        }
    }
}

/// Shared frame: title, fields, error, delete, cancel and save.
private struct RecordSheet<Fields: View>: View {
    let title: String
    let store: AppStore
    /// Nil for a new record.
    let remove: ((inout Business) -> Void)?
    let apply: (inout Business) -> Void
    @ViewBuilder let fields: () -> Fields
    @State private var error: String?
    @State private var removing = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).scaledFont(.title2.bold())
            fields()
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                if let remove {
                    Button("删除", role: .destructive) { removing = true }
                        .confirmationDialog("删除这条记录？此操作不能撤销。", isPresented: $removing) { Button("删除", role: .destructive) { save(remove) } }
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") { save(apply) }.keyboardShortcut(.defaultAction)
            }
        }.textFieldStyle(.roundedBorder).padding(22).frame(width: 560).foregroundStyle(Palette.ink).background(Palette.paper)
    }

    private func save(_ change: (inout Business) -> Void) {
        do { try store.updateBusiness(change); dismiss() } catch { self.error = error.localizedDescription }
    }
}

private func put<T: Identifiable>(_ item: T, in list: inout [T]) {
    if let i = list.firstIndex(where: { $0.id == item.id }) { list[i] = item } else { list.append(item) }
}

private struct ProductPicker: View {
    let store: AppStore
    @Binding var product: UUID?
    var body: some View {
        Picker("产品", selection: $product) {
            Text("未指定").tag(UUID?.none)
            ForEach(store.business.products) { Text($0.name).tag(Optional($0.id)) }
        }
    }
}

struct ProductEditor: View {
    let store: AppStore
    @State var item: Product

    var body: some View {
        let known = store.business.products.contains { $0.id == item.id }
        RecordSheet(title: known ? item.name : "添加产品", store: store, remove: known ? { book in
            book.products.removeAll { $0.id == item.id }
            for i in book.issues.indices where book.issues[i].product == item.id { book.issues[i].product = nil }
            for i in book.batches.indices where book.batches[i].product == item.id { book.batches[i].product = nil }
        } : nil, apply: { put(item, in: &$0.products) }) {
            Form {
                TextField("产品名称", text: $item.name)
                Picker("阶段", selection: $item.stage) { ForEach(Product.Stage.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
                OptionalDate(title: "已上市", date: $item.launched)
                AmountField("累计收入（元）", $item.revenue)
                AmountField("累计投入（元）", $item.spent)
                AmountField("单件售价（元）", $item.price)
            }
            HStack {
                Text("BOM 表").fontWeight(.semibold)
                Text(item.unitCost.map { "单件成本 \(money($0))" } ?? "").foregroundStyle(Palette.fine)
                Spacer()
                Button("＋ 物料") { item.parts.append(Product.Part()) }.buttonStyle(SoftButton())
            }
            if let source = item.materialSource {
                Text(source).scaledFont(.caption).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
            }
            if !item.parts.isEmpty {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach($item.parts) { $part in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    TextField("物料", text: $part.name, prompt: Text("物料"))
                                    AmountField("数量", $part.quantity).frame(width: 80).help("单件用量")
                                    AmountField("单价", $part.price).frame(width: 80).help("单价（元）")
                                    TextField("供应商", text: $part.supplier, prompt: Text("供应商"))
                                    Button { item.parts.removeAll { $0.id == part.id } } label: { Image(systemName: "minus.circle") }.buttonStyle(.plain).help("移除").accessibilityLabel("移除物料")
                                }
                                if item.fileID != nil || part.specification != nil || item.materialSource != nil {
                                    HStack {
                                        TextField("规格与组成", text: Binding(get: { part.specification ?? "" }, set: { part.specification = $0 }))
                                        TextField("单位", text: Binding(get: { part.unit ?? "" }, set: { part.unit = $0 })).frame(width: 58)
                                    }
                                }
                            }
                        }
                    }
                }.frame(height: min(200, CGFloat(item.parts.count) * (item.fileID == nil && item.materialSource == nil ? 32 : 64) + 6))
                Text(item.fileID == nil ? "物料、单件用量、单价（元）、供应商" : "物料、清单数量、单价（元）、供应商。下方可填规格与单位。").scaledFont(.caption).foregroundStyle(Palette.fine)
            }
        }
    }
}

struct PurchaseEditor: View {
    let store: AppStore
    @State var item: Purchase
    var body: some View {
        let known = store.business.purchases.contains { $0.id == item.id }
        RecordSheet(title: known ? "采购单" : "添加采购单", store: store, remove: known ? { $0.purchases.removeAll { $0.id == item.id } } : nil,
                    apply: { put(item, in: &$0.purchases) }) {
            Form {
                TextField("物料", text: $item.item, prompt: Text("如：主控芯片 500 片"))
                TextField("供应商", text: $item.supplier)
                AmountField("金额（元）", $item.amount)
                AmountField("预算（元）", $item.budget)
                DatePicker("约定交期", selection: $item.due, displayedComponents: .date)
                OptionalDate(title: "已到货", date: $item.arrived)
            }
            Text("只记录采购，不会自动计入经营成本。").scaledFont(.callout).foregroundStyle(Palette.fine)
        }
    }
}

struct BatchEditor: View {
    let store: AppStore
    @State var item: Batch
    var body: some View {
        let known = store.business.batches.contains { $0.id == item.id }
        RecordSheet(title: known ? "生产批次" : "添加生产批次", store: store, remove: known ? { $0.batches.removeAll { $0.id == item.id } } : nil,
                    apply: { put(item, in: &$0.batches) }) {
            Form {
                TextField("批次", text: $item.name, prompt: Text("如：12 月第一批"))
                ProductPicker(store: store, product: $item.product)
                AmountField("计划数量", $item.planned)
                AmountField("完成数量", $item.made)
                AmountField("良品数量", $item.good)
                DatePicker("交期", selection: $item.due, displayedComponents: .date)
                OptionalDate(title: "已完成", date: $item.finished)
            }
        }
    }
}

struct IssueEditor: View {
    let store: AppStore
    @State var item: Issue
    var body: some View {
        let known = store.business.issues.contains { $0.id == item.id }
        RecordSheet(title: known ? "编辑问题" : "记录问题", store: store, remove: known ? { $0.issues.removeAll { $0.id == item.id } } : nil,
                    apply: { put(item, in: &$0.issues) }) {
            Form {
                TextField("客户原话", text: $item.text, axis: .vertical).lineLimit(3...6)
                Picker("类型", selection: $item.kind) { ForEach(Issue.Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
                TextField("客户", text: $item.customer)
                ProductPicker(store: store, product: $item.product)
                TextField("确认后的话术", text: $item.reply, prompt: Text("下次遇到同样的问题直接用"), axis: .vertical).lineLimit(2...5)
            }
            Text("派活时，客户原话和产品名会发给对应的 AI，「客户」一栏不会。").scaledFont(.callout).foregroundStyle(Palette.fine)
        }
    }
}

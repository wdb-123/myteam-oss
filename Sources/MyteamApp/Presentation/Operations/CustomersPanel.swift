import SwiftUI
import MyteamCore

struct CustomersPanel: View {
    let store: AppStore
    @State private var selected: UUID?
    @State private var editing: Customer?
    @State private var note = ""
    @State private var removing = false

    var body: some View {
        let radar = store.navigation.showingRadar
        VStack(spacing: 10) {
            let waiting = store.radar.open.count
            Picker("客户", selection: Binding(get: { store.navigation.showingRadar }, set: { store.navigation.showingRadar = $0 })) {
                Text("客户").tag(false)
                Text(waiting > 0 ? "雷达 \(waiting)" : "雷达").tag(true)
            }.labelsHidden().pickerStyle(.segmented).fixedSize()
            if radar {
                RadarPanel(store: store) { id in selected = id; note = ""; store.navigation.showingRadar = false }
            } else {
                customersBody
            }
        }
    }

    @ViewBuilder private var customersBody: some View {
        let customers = store.customers
        let counts = customers.reduce(into: [Customer.Stage: Int]()) { $0[$1.stage, default: 0] += 1 }
        let current = customers.first { $0.id == selected } ?? customers.first
        GeometryReader { area in
            let compact = area.size.width < 760
            let layout = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                                 : AnyLayout(HStackLayout(alignment: .top, spacing: 16))
            layout {
                if current != nil {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            if compact {
                                Menu("切换客户") {
                                    ForEach(customers) { item in
                                        Button(item.name + " · " + item.stage.rawValue) { selected = item.id; note = "" }
                                    }
                                }.fixedSize()
                            } else {
                                Text("客户").scaledFont(.system(size: 18, weight: .bold))
                            }
                            Spacer()
                            Button("＋ 添加") { editing = Customer() }.buttonStyle(SoftButton())
                        }
                        HStack {
                            ForEach(Customer.Stage.allCases, id: \.self) { stage in
                                VStack(spacing: 1) {
                                    Text("\(counts[stage, default: 0])").scaledFont(.system(size: 17, weight: .semibold)).monospacedDigit()
                                    Text(stage.rawValue).scaledFont(.caption).foregroundStyle(Palette.fine)
                                }.frame(maxWidth: .infinity)
                            }
                        }
                        if !compact {
                            ScrollView {
                                LazyVStack(spacing: 2) { ForEach(customers) { item in row(item, selected: item.id == current?.id) } }.padding(1)
                            }
                        }
                    }.frame(width: compact ? nil : 250)
                    Divider()
                }
                if let current {
                    detail(current, stacked: area.size.width - (compact ? 0 : 283) < 570).id(current.id)
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("还没有客户").scaledFont(.system(size: 17, weight: .semibold))
                        Text("从第一个可能付钱的人开始记。线索、报价、成交、复购都记在同一个客户名下，秘书会据此建议下一步，由你决定。")
                            .foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
                        Button("添加第一个客户") { editing = Customer() }.buttonStyle(SoftButton(strong: true))
                    }.frame(maxWidth: 420, maxHeight: .infinity).frame(maxWidth: .infinity)
                }
            }
        }
        .sheet(item: $editing) { item in CustomerEditor(store: store, customer: item) { selected = $0 } }
    }

    private func row(_ item: Customer, selected: Bool) -> some View {
        Button { self.selected = item.id; note = "" } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack { Text(item.name).fontWeight(.semibold).lineLimit(1); Spacer(); Text(item.due() ? "该跟进" : item.stage.rawValue).scaledFont(.caption).foregroundStyle(item.due() ? alertOrange : Palette.fine) }
                Text(item.next.isEmpty ? item.need.isEmpty ? "还没记录需求" : item.need : item.next).foregroundStyle(Palette.fine).lineLimit(1)
            }.padding(10).contentShape(Rectangle())
                .background(selected ? Palette.paper : .clear, in: RoundedRectangle(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).stroke(selected ? Palette.rule : .clear) }
        }.buttonStyle(.plain)
    }

    private func detail(_ item: Customer, stacked: Bool) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 10) {
                    Text(item.name).scaledFont(.system(size: 18, weight: .bold)).lineLimit(1)
                    Text(item.stage.rawValue + (item.stage == .won ? item.accepted ? " · 已验收" : " · 待验收" : "")).foregroundStyle(Palette.fine)
                    Spacer()
                    Button("编辑") { editing = item }.buttonStyle(SoftButton())
                    Menu {
                        Button("删除客户…", role: .destructive) { removing = true }
                    } label: {
                        Label("客户操作", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                    }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("客户操作")
                        .confirmationDialog("删除「\(item.name)」的全部记录？此操作不能撤销。", isPresented: $removing) {
                            Button("删除", role: .destructive) { store.removeCustomer(item) }
                        }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("下一步").scaledFont(.caption).foregroundStyle(Palette.fine)
                    Text(item.next.isEmpty ? "还没定，点「编辑」填写" : item.next).scaledFont(.system(size: 15, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                    if let date = item.followUp { Text("跟进日期 \(projectDay(date))" + (item.due() ? " · 该跟进了" : "")).foregroundStyle(item.due() ? alertOrange : Palette.fine) }
                }.card(0.75)
                let details = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 20))
                                      : AnyLayout(HStackLayout(alignment: .top, spacing: 26))
                details {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("客户要解决的问题").fontWeight(.semibold)
                        Text(item.need.isEmpty ? "还没记录" : item.need).foregroundStyle(item.need.isEmpty ? Palette.fine : Palette.ink).textSelection(.enabled)
                        if !item.source.isEmpty { Text("来源：\(item.source)").foregroundStyle(Palette.fine) }
                        if let link = item.link.flatMap(URL.init(string:)), link.scheme == "https" { Link("打开原文", destination: link).help(link.absoluteString) }
                        Text("进展").fontWeight(.semibold).padding(.top, 10)
                        HStack {
                            TextField("记一条进展，例如：客户确认预算", text: $note).textFieldStyle(.roundedBorder).onSubmit { add(to: item) }
                            Button("记录") { add(to: item) }.disabled(note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                        ForEach(item.notes.reversed()) { line in
                            VStack(alignment: .leading, spacing: 1) {
                                Text(line.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                                Text(line.date.formatted(Date.FormatStyle(locale: Locale(identifier: "zh_CN")).month().day().hour().minute())).scaledFont(.caption).foregroundStyle(Palette.fine)
                            }.padding(.top, 4)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("这个客户赚了多少").fontWeight(.semibold).padding(.bottom, 8)
                        amount("已收款", item.received)
                        amount("获客成本", item.acquisition, minus: true)
                        amount("交付成本", item.delivery, minus: true)
                        amount("毛利", item.margin, bold: true)
                        Text("只反映这个客户，不会自动计入运营中心。").scaledFont(.caption).foregroundStyle(Palette.fine).padding(.top, 6)
                    }.frame(width: stacked ? nil : 230)
                }
            }.padding(2)
        }.frame(maxWidth: .infinity)
    }

    private func amount(_ label: String, _ value: Decimal?, minus: Bool = false, bold: Bool = false) -> some View {
        VStack(spacing: 0) {
            Divider()
            HStack {
                Text(label)
                Spacer()
                Text(value.map { "\(minus || $0 < 0 ? "−" : "")¥\(number(abs($0)))" } ?? "未录入").monospacedDigit()
                    .foregroundStyle(value == nil ? Palette.fine : bold ? (value! < 0 ? alertOrange : moneyGreen) : Palette.ink)
            }.fontWeight(bold ? .semibold : .regular).frame(height: 34)
        }
    }

    private func add(to item: Customer) {
        guard !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        var copy = item
        copy.record(note)
        do { try store.saveCustomer(copy); note = "" } catch { store.warning = error.localizedDescription }
    }
}

private struct CustomerEditor: View {
    let store: AppStore
    let saved: (UUID) -> Void
    @State private var customer: Customer
    @State private var received: String
    @State private var acquisition: String
    @State private var delivery: String
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    init(store: AppStore, customer: Customer, saved: @escaping (UUID) -> Void) {
        self.store = store
        self.saved = saved
        _customer = State(initialValue: customer)
        _received = State(initialValue: input(customer.received))
        _acquisition = State(initialValue: input(customer.acquisition))
        _delivery = State(initialValue: input(customer.delivery))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(customer.name.isEmpty ? "添加客户" : customer.name).scaledFont(.title2.bold())
            Form {
                TextField("客户名称", text: $customer.name)
                Picker("阶段", selection: $customer.stage) { ForEach(Customer.Stage.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
                TextField("来源", text: $customer.source, prompt: Text("如：朋友介绍、社群、文章"))
                TextField("要解决的问题", text: $customer.need, axis: .vertical).lineLimit(2...4)
                TextField("下一步", text: $customer.next, prompt: Text("如：周五前发报价"))
                OptionalDate(title: "提醒跟进", date: $customer.followUp)
                if !store.projects.isEmpty {
                    Picker("来自项目", selection: $customer.project) {
                        Text("无").tag(UUID?.none)
                        ForEach(store.projects) { Text($0.title).tag(Optional($0.id)) }
                    }
                }
                if customer.stage == .won || customer.stage == .repeating {
                    TextField("已收款（元）", text: $received)
                    Toggle("客户已验收", isOn: $customer.accepted)
                }
                TextField("获客成本（元）", text: $acquisition, prompt: Text("未知请留空"))
                TextField("交付成本（元）", text: $delivery, prompt: Text("未知请留空"))
            }
            Text("资料只存在这台 Mac。派活时，名称和要解决的问题会随任务发给对应的 AI。").scaledFont(.callout).foregroundStyle(Palette.fine)
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    do {
                        customer.received = try readNumber(received)
                        customer.acquisition = try readNumber(acquisition)
                        customer.delivery = try readNumber(delivery)
                        try store.saveCustomer(customer)
                        saved(customer.id)
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
            }
        }.textFieldStyle(.roundedBorder).padding(22).frame(width: 520).foregroundStyle(Palette.ink).background(Palette.paper)
    }
}

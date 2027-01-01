import SwiftUI
import MyteamCore

/// The user's own record of who will pay what. Members never fill it in.
struct CommitmentPanel: View {
    let store: AppStore
    let item: Initiative
    @State private var editing = false
    @State private var open = false
    @State private var customer: UUID?
    @State private var name = ""
    @State private var level = Initiative.Commitment.Level.committed
    @State private var amount = ""
    @State private var decider = ""
    @State private var due = Calendar.current.date(byAdding: .day, value: 14, to: Date()) ?? Date()
    @State private var proof = ""
    @State private var problem = ""

    var body: some View {
        let list = item.commitments ?? []
        // Stays open only while it is the thing holding the project up.
        let shown = open || editing || item.awaitsCommitment
        VStack(alignment: .leading, spacing: 9) {
            Button { open.toggle() } label: {
                HStack(spacing: 6) {
                    if !item.awaitsCommitment { Image(systemName: shown ? "chevron.down" : "chevron.right").scaledFont(.caption).foregroundStyle(Palette.fine) }
                    Text("付费承诺").scaledFont(.headline)
                    if !shown { Text(list.isEmpty ? "还没有具体承诺" : "\(list.count) 条").foregroundStyle(Palette.fine) }
                    Spacer()
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(item.awaitsCommitment)
            if shown {
            if item.awaitsCommitment {
                Text("找需求已交回。还没有人说出愿意付多少，团队暂不做计划、评估和开发。")
                    .foregroundStyle(alertOrange).fixedSize(horizontal: false, vertical: true)
                Text("先联系提出需求的人，问清金额、谁拍板、什么时候要。记录一条「具体承诺」或「已收定金」后自动接着做。")
                    .foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
            } else if !item.funded {
                Text("还没有具体承诺。口头愿意不算。").foregroundStyle(Palette.fine)
            }
            if let claim = item.strategy.claim, !item.funded {
                Text("员工调研里提到，未经你确认：" + claim).foregroundStyle(Palette.fine)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(list) { entry in
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title(entry)).fontWeight(.medium).foregroundStyle(entry.opensWork ? moneyGreen : Palette.ink)
                        Text(detail(entry)).foregroundStyle(Palette.fine).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Button("撤回") { store.projectSession.decide(item.id) { $0.withdrawCommitment(entry.id) } }.buttonStyle(.link)
                        .help("撤回后不再派出后续步骤，正在进行的步骤会做完")
                }
            }
            if editing { form } else {
                Button("记录付费承诺…") { problem = ""; editing = true }.buttonStyle(SoftButton(strong: item.awaitsCommitment))
            }
            }
        }.card(0.75)
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("客户", selection: $customer) {
                Text("新客户").tag(UUID?.none)
                ForEach(store.customers) { Text($0.name).tag(UUID?.some($0.id)) }
            }
            if customer == nil { TextField("客户名称", text: $name) }
            Picker("程度", selection: $level) {
                ForEach(Initiative.Commitment.Level.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            Text(hint).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
            TextField(level == .verbal ? "金额（元，没谈到可留空）" : "对方答应的金额（元）", text: $amount)
            TextField("对方谁拍板付款", text: $decider)
            if level != .verbal { DatePicker("对方要求的交付日期", selection: $due, displayedComponents: .date) }
            TextField("凭证在哪里：聊天记录、合同或转账截图的位置", text: $proof, axis: .vertical).lineLimit(1...3)
            if !problem.isEmpty { Text(problem).foregroundStyle(alertOrange) }
            HStack {
                Button("保存") { save() }.buttonStyle(SoftButton(strong: true))
                Button("取消") { editing = false }.buttonStyle(.link)
            }
        }.textFieldStyle(.roundedBorder)
    }

    private var hint: String {
        switch level {
        case .verbal: "只说「做出来会买」。可以记下来继续追问，不会放行后续步骤。"
        case .committed: "对方说出了金额、拍板人和要货时间。放行计划和评估。"
        case .deposit: "钱已到账。需要先在客户页给这位客户记录已收金额。"
        }
    }

    private func save() {
        do {
            let existing = store.customers.first { $0.id == customer }
            var buyer = existing ?? Customer()
            if existing == nil {
                (buyer.name, buyer.need, buyer.source, buyer.project) = (name.trimmingCharacters(in: .whitespacesAndNewlines), item.title, "项目", item.id)
            }
            let text = amount.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "")
            let figure = text.isEmpty ? nil : Decimal(string: text, locale: Locale(identifier: "en_US_POSIX"))
            guard text.isEmpty || figure != nil else { throw ClientError("金额请只填数字。") }
            let entry = try Initiative.Commitment(customer: buyer, level: level, amount: figure, decider: decider,
                                                  due: level == .verbal ? nil : due, proof: proof)
            if existing == nil { try store.saveCustomer(buyer) }
            store.projectSession.decide(item.id) { $0.record(entry) }
            (editing, name, amount, decider, proof, problem) = (false, "", "", "", "", "")
        } catch { problem = error.localizedDescription }
    }

    private func title(_ entry: Initiative.Commitment) -> String {
        let buyer = store.customers.first { $0.id == entry.customer }?.name ?? "客户档案已删除"
        return [entry.level.rawValue, entry.amount.map { "¥\($0)" }, buyer].compactMap { $0 }.joined(separator: " · ")
    }

    private func detail(_ entry: Initiative.Commitment) -> String {
        [entry.decider.isEmpty ? nil : "拍板人 " + entry.decider, entry.due.map { "要求 " + Routine.day($0) + " 交付" },
         entry.proof.isEmpty ? nil : "凭证 " + entry.proof, "记录于 " + Routine.day(entry.recorded)]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

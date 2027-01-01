import SwiftUI
import MyteamCore

/// Local evidence is shown only to the operator. No transcript is attached to a launch.
struct ProductEvidence: View {
    let signals: [ProductSignal]
    @State private var limit = 6
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("相关请求 · \(signals.count)").scaledFont(.headline)
            Text("包含按会话目录匹配的线索，日期为原消息时间。请求不代表已完成。")
                .scaledFont(.caption).foregroundStyle(Palette.fine)
            ForEach(signals.prefix(limit)) { signal in
                Divider()
                HStack {
                    Text(signal.tool).fontWeight(.medium)
                    Text(signal.action)
                    Text(signal.byReply ? "回复辅助匹配" : signal.byFolder ? "按会话归类" : "直接提及")
                    Spacer()
                    Text(signal.date?.formatted(date: .numeric, time: .shortened) ?? "时间未知")
                }.scaledFont(.caption).foregroundStyle(Palette.fine)
                Text(verbatim: signal.excerpt).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            if limit < signals.count { Button("查看更多请求") { limit += 12 }.buttonStyle(SoftButton()) }
        }.card()
    }
}

struct ProductInbox: View {
    let store: AppStore
    let scan: ProductDiscovery
    let busy: Bool
    let refresh: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var ignored = false
    @State private var selection: String?
    @State private var error = ""

    var body: some View {
        let book = store.business
        let list = ignored ? scan.findings.filter { book.ignoredProjects?.contains($0.id) == true } : scan.pending(in: book)
        let current = list.first { $0.id == selection } ?? list.first
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("从对话发现项目").scaledFont(.title2.bold())
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("刷新对话", action: refresh).disabled(busy || store.catalogBusy)
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("本机已索引 \(scan.sessions) 个会话 · \(scan.turns) 轮对话 · Myteam 用户消息 \(scan.messages) 条")
            Text("按你发出的请求和项目标签归类。收录只建档，不派单、不共享原文。").foregroundStyle(Palette.fine)
            if store.catalogMissing > 0 || !store.catalogUnread.isEmpty {
                Text("部分会话未读到，Codex 缺失 \(store.catalogMissing) 个。\(store.catalogUnread.map(\.rawValue).joined(separator: "、"))").foregroundStyle(alertOrange)
            }
            if !error.isEmpty { Text(error).foregroundStyle(alertOrange) }
            Divider()
            HStack(alignment: .top, spacing: 15) {
                VStack(alignment: .leading) {
                    Picker("筛选", selection: $ignored) {
                        Text("待核对").tag(false)
                        Text("已忽略").tag(true)
                    }.labelsHidden().pickerStyle(.segmented)
                    ScrollView {
                        ForEach(list) { item in
                            Button { selection = item.id } label: {
                                Text(item.name).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(10).background(item.id == current?.id ? Palette.paper : .clear, in: RoundedRectangle(cornerRadius: 8))
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }.frame(width: 182)
                Divider()
                if let current {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            if !ignored {
                                ProductForm(store: store, finding: current) { id in
                                    store.showProject(id)
                                    dismiss()
                                }
                            }
                            Button(ignored ? "恢复到待核对" : "忽略这个候选") {
                                do {
                                    try store.updateBusiness { book in
                                        var hidden = Set(book.ignoredProjects ?? [])
                                        if ignored { hidden.remove(current.id) } else { hidden.insert(current.id) }
                                        book.ignoredProjects = hidden.sorted()
                                    }
                                } catch { self.error = error.localizedDescription }
                            }.buttonStyle(.link)
                            ProductEvidence(signals: current.signals)
                        }.padding(3)
                    }.id(current.id)
                } else {
                    Text(ignored ? "暂无已忽略项目" : "暂无需要核对的项目").frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }.padding(20).frame(width: 780, height: 570).foregroundStyle(Palette.ink).background(Palette.canvas)
    }
}

private struct ProductForm: View {
    let store: AppStore
    let finding: ProductFinding
    let saved: (UUID) -> Void
    @State private var name: String
    @State private var summary = ""
    @State private var error = ""

    init(store: AppStore, finding: ProductFinding, saved: @escaping (UUID) -> Void) {
        self.store = store
        self.finding = finding
        self.saved = saved
        _name = State(initialValue: finding.name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("产品名称", text: $name).textFieldStyle(.roundedBorder)
            TextField("产品目标和当前进展（可选）", text: $summary, axis: .vertical).lineLimit(2...5).textFieldStyle(.roundedBorder)
            HStack {
                Button("收录到项目") {
                    do {
                        var id: UUID?
                        try store.updateBusiness { book in
                            let file = try book.collectProject(name, summary: summary, keys: [finding.id])
                            id = book.projectFiles?.first { $0.id == file }?.initiative ?? file
                        }
                        if let id { saved(id) }
                    } catch { self.error = error.localizedDescription }
                }.buttonStyle(SoftButton(strong: true))
                Text("同名会归到已有项目").scaledFont(.caption).foregroundStyle(Palette.fine)
            }
            if !error.isEmpty { Text(error).foregroundStyle(alertOrange) }
        }
    }
}

struct ProductFileDetail: View {
    let store: AppStore
    let file: ProductFile
    let scan: ProductDiscovery
    @State private var removing = false
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text(file.name).scaledFont(.title2.bold())
                    Text("已收录").foregroundStyle(Palette.fine)
                    Spacer()
                    Button("取消收录") { removing = true }.buttonStyle(.link)
                        .confirmationDialog("只移除项目档案，保留原始对话和产品物料？", isPresented: $removing) {
                            Button("移除档案", role: .destructive) {
                                do {
                                    try store.updateBusiness { book in
                                        book.projectFiles?.removeAll { $0.id == file.id }
                                        for i in book.products.indices where book.products[i].fileID == file.id {
                                            book.products[i].fileID = nil
                                        }
                                    }
                                }
                                catch { store.warning = error.localizedDescription }
                            }
                        }
                    Button("预览团队分工") {
                        store.prepareProject([file.name, file.summary].filter { !$0.isEmpty }.joined(separator: "\n"), fileID: file.id)
                    }.buttonStyle(SoftButton(strong: true))
                }
                if !file.summary.isEmpty { Text(file.summary).textSelection(.enabled) }
                Text("已保留项目档案。确认分工后才会把填写的项目说明发给团队。").foregroundStyle(Palette.fine)
                ProjectLocations(file: file)
                ProjectMaterials(store: store, file: file)
                ProductEvidence(signals: scan.evidence(for: file.keys))
            }.padding(3)
        }.frame(maxWidth: .infinity)
    }
}

struct ProjectMaterials: View {
    let store: AppStore
    let file: ProductFile
    @State private var editing: Product?

    var body: some View {
        let product = store.business.product(for: file)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("物料清单").scaledFont(.headline)
                if let product {
                    Text("\(product.parts.count) 项").foregroundStyle(Palette.fine)
                    Text(product.unitCost.map { "合计 " + money($0) } ?? "成本待核对").foregroundStyle(Palette.fine)
                }
                Spacer()
                Button(product == nil ? "添加清单" : "编辑物料") {
                    if var product { product.fileID = file.id; editing = product }
                    else {
                        var draft = Product()
                        draft.name = file.name
                        draft.fileID = file.id
                        draft.parts = [Product.Part()]
                        editing = draft
                    }
                }.buttonStyle(SoftButton())
            }
            if let source = product?.materialSource {
                Text(source).scaledFont(.caption).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(product?.parts ?? []) { part in
                Divider()
                HStack(alignment: .firstTextBaseline) {
                    Text(part.name).fontWeight(.medium)
                    Spacer()
                    Text(number(part.quantity) + (part.unit ?? "")).monospacedDigit()
                    Text(part.price.map { "单价 " + money($0) } ?? "单价待核").foregroundStyle(Palette.fine)
                }
                if let spec = part.specification, !spec.isEmpty {
                    Text(spec).scaledFont(.callout).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
                }
            }
        }.card().sheet(item: $editing) { ProductEditor(store: store, item: $0) }
    }
}

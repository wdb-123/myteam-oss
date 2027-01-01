import SwiftUI
import MyteamCore

struct ResearchPermission: View {
    @Binding var enabled: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("允许本轮「找需求」及重试只读搜索公开网页", isOn: $enabled)
            Text(enabled ? "由 Codex 或 Claude Code 查用户原帖、竞品和定价。仅本步骤可搜索，不发帖、不联系客户。" : "仅分析已有资料。可提供脱敏访谈和带来源的原文。")
                .foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct ResearchSupplement: View {
    @State private var publicResearch = false
    let store: AppStore
    let item: Initiative
    @State private var notes = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("调研待补充").scaledFont(.headline)
            ResearchPermission(enabled: $publicResearch)
            TextField("补充资料或项目内的调研文件路径", text: $notes, axis: .vertical).lineLimit(2...6)
            Button("补充后重新调研与评审") {
                store.projectSession.decide(item.id) {
                    if $0.stage == .deciding { $0.reassessDemand(notes, publicResearch: publicResearch) }
                    else { $0.supplementResearch(notes, publicResearch: publicResearch) }
                }
            }
                .disabled(notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || notes.count > 8000)
        }.card()
    }
}

struct ProductApproval: View {
    let store: AppStore
    let item: Initiative
    @State private var records: [String:String] = [:]
    @State private var checked = Set<String>()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("产品与宣发审核").scaledFont(.headline)
            if let proof = item.materials, item.materialsApproved {
                Text("本轮材料已确认，未自动发布。")
                ForEach(Initiative.MaterialReview.items, id: \.self) { label in
                    Text(label + " · " + (proof.records[label] ?? "")).textSelection(.enabled)
                }
            } else if let review = item.reviewID {
                Text("逐项核对原件，记录路径、链接或版本与结论。请确认演示和实测使用同一版本。")
                    .foregroundStyle(Palette.fine)
                DisclosureGroup("查看立项策略与调研依据") {
                    MarkdownReply(item.steps.first(where: { $0.work == .proposal })?.result ?? "请补核旧项目策略。", directory: nil).equatable()
                    MarkdownReply(item.steps.first(where: { $0.work == .research })?.result ?? "旧项目缺少调研记录，请手动核对原始材料。", directory: nil).equatable()
                }
                ForEach(Initiative.MaterialReview.items, id: \.self) { label in
                    HStack {
                        Toggle(label, isOn: Binding(get: { checked.contains(label) }, set: { on in
                            if on { checked.insert(label) } else { checked.remove(label) }
                        })).toggleStyle(.checkbox)
                        TextField("材料与结论", text: Binding(get: { records[label] ?? "" }, set: {
                            records[label] = $0
                            checked.remove(label)
                        }))
                    }
                }
                Button("确认本轮材料 · 不发布") {
                    store.projectSession.decide(item.id) { _ = $0.approveMaterials(review, records: records) }
                }.buttonStyle(SoftButton(strong: true))
                 .disabled(!ready(review))
            }
        }.card()
    }
    private func ready(_ review: UUID) -> Bool {
        var copy = item
        return checked.count == Initiative.MaterialReview.items.count && copy.approveMaterials(review, records: records)
    }
}

struct DiscoveryLesson: View {
    let store: AppStore
    let item: Initiative
    @State private var lesson = ""
    @State private var status = ""

    var body: some View {
        if let method = store.workspace.capabilities.first(where: { $0.id == "product-discovery" }) {
            DisclosureGroup("复盘 · 保存到「产品机会核验」") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("审核后仅保存下方一条方法，供以后所有产品调研使用。去掉客户、内部数据和本次结论。可在岗位能力中切回旧版。")
                        .foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
                    TextField("什么情况下，先用什么方法核实，何时不适用", text: $lesson, axis: .vertical).lineLimit(2...5)
                    Button("确认并更新团队方法") {
                        do {
                            let request = try method.addingDiscoveryLesson(lesson)
                            if store.adoptSkill(request) {
                                status = "已保存，下一次调研生效。"
                                lesson = ""
                            } else { status = "未保存，请检查工作台提示。" }
                        } catch { status = error.localizedDescription }
                    }.disabled(lesson.isEmpty || lesson.count > 300 || !store.live)
                    if !status.isEmpty { Text(status).foregroundStyle(Palette.fine) }
                }.padding(.top, 6)
            }.onAppear { lesson = item.proposedLesson ?? "" }
        }
    }
}

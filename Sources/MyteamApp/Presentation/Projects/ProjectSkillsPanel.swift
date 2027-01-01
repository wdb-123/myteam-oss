import SwiftUI
import MyteamCore

struct ProjectSkillsPanel: View {
    let store: AppStore
    let project: Initiative
    @State private var expanded = false
    @State private var note = ""
    @State private var showYield = false

    var body: some View {
        let records = (store.business.skillRuns ?? []).filter { $0.projectID == project.id }
        let plans = store.workspace.projectPlan(project, history: records)
        let manager = store.workspace.skillManager(watch: store.skillWatch)
        let covered = plans.filter { $0.member != nil && !$0.methods.isEmpty }.count
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 10) {
                Text("当前配置按在岗成员和项目阶段匹配。只有带回执的记录能证明当时提供了哪些技能。")
                    .foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
                ForEach(plans) { plan in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(project.job(plan.id)?.task ?? plan.id.name)
                            .lineLimit(2).frame(maxWidth: 165, alignment: .leading)
                        Text(plan.member?.shortName ?? plan.duty).frame(width: 78, alignment: .leading)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(plan.label).foregroundStyle(plan.recorded == nil && plan.methods.isEmpty ? alertOrange : Palette.ink)
                            if let record = plan.recorded {
                                Text("已提供 · " + (record.usage.map { "\($0.total) token" } ?? "用量不完整"))
                                    .scaledFont(.caption).foregroundStyle(Palette.fine)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        if let manager, plan.member != nil {
                            Button("请 HR 复核") {
                                do { note = try store.requestSkillCheck(plan.duty, manager: manager, work: plan.id) }
                                catch { note = error.localizedDescription }
                            }.buttonStyle(.link).help("按岗位和步骤评测，使用内置摘要和虚构案例，不发送项目资料。")
                        }
                    }
                }
                if !note.isEmpty { Text(note).foregroundStyle(Palette.fine).textSelection(.enabled) }
                Divider()
                HStack {
                    Text("历轮及下属回执 \(records.count) 条 · 已计量 \(SkillReturn(records).measuredTokens) token")
                    Spacer()
                    Button("项目用量与收益") { showYield = true }.buttonStyle(SoftButton())
                        .sheet(isPresented: $showYield) { SkillYieldPanel(store: store, projectID: project.id) }
                    Button("管理岗位能力") { store.showCapabilities = true }.buttonStyle(SoftButton())
                }
            }.padding(.top, 8)
        } label: {
            HStack {
                Text("项目技能").scaledFont(.headline)
                Text(manager.map { "HR 负责人 · " + $0.shortName } ?? "待指定在岗 HR").foregroundStyle(Palette.fine)
                Spacer()
                Text("当前覆盖 \(covered)/\(plans.count) 步").foregroundStyle(covered < plans.count ? alertOrange : Palette.fine)
            }.contentShape(Rectangle())
        }.card(0.75)
    }
}

import SwiftUI
import MyteamCore

/// What each job can do today and what is still to be built.
struct CapabilityPanel: View {
    let store: AppStore
    let compose: (String) -> Void
    @State private var editingWatch: Routine?
    @State private var showYield = false
    @State private var showSources = false
    @State private var hrNote = ""

    private var duties: [String] {
        let order = ["产品", "研发", "市场", "销售", "采购", "财务"]
        let all = Set(store.active.map(\.duty) + store.workspace.capabilities.filter { !$0.localProjects }.map(\.duty) + store.shelf.modules.compactMap { latest($0)?.duty })
        return order.filter(all.contains) + all.subtracting(order).sorted()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("岗位能力").scaledFont(.title3.weight(.semibold))
                Spacer()
                if store.live {
                    Menu("能力管理") {
                        Button("用量与收益") { showYield = true }
                        Button("导入能力…") { store.pickSkill() }
                    }.fixedSize()
                    .sheet(isPresented: $showYield) { SkillYieldPanel(store: store) }
                } else {
                    Button("导入能力…") { store.pickSkill() }.buttonStyle(SoftButton())
                }
                Button("关闭") { store.showCapabilities = false }.keyboardShortcut(.cancelAction)
            }
            Text("能力属于岗位，Codex、Cursor 和 Claude Code 用的是同一套方法。群聊查公开资料要你逐次批准，定时任务按保存的联网设置执行；联系外人、花钱或操作设备的能力还没开放。要加能力，在群聊里说「给销售加一个整理报价的能力」。")
                .foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
            if store.live, let hr = store.workspace.skillManager(watch: store.skillWatch) {
                HStack {
                    Label(hr.shortName + " · 技能评测", systemImage: "checklist").fontWeight(.semibold)
                    if let watch = store.skillWatch {
                        Text(watch.run != nil ? "评测中" : watch.paused ? "已暂停" : watch.rhythm + " " + watch.time)
                        Spacer()
                        if let file = watch.file {
                            Menu("评测") {
                                Button("最近报告") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: file)]) }
                                Button("评测设置…") { editingWatch = watch }
                            }.fixedSize()
                        } else { Button("评测设置…") { editingWatch = watch } }
                        Button("立即评测") { store.perform(watch) }.disabled(watch.run != nil)
                    } else {
                        Text("对照现行做法，改善后交你审核").foregroundStyle(Palette.fine)
                        Spacer()
                        Button("设置每周跟踪") { editingWatch = .skillWatch(for: hr) }
                    }
                }.buttonStyle(SoftButton()).card(0.75)
                .sheet(item: $editingWatch) { RoutineEditor(store: store, item: $0) }
                if let problem = store.skillWatch?.problem { Text(problem).foregroundStyle(alertOrange) }
            }
            if !hrNote.isEmpty { Text(hrNote).foregroundStyle(Palette.fine) }
            if let error = store.capabilityError { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            if let warning = store.warning { Text(warning).foregroundStyle(alertOrange).fixedSize(horizontal: false, vertical: true) }
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let skill = store.importing {
                        VStack(alignment: .leading, spacing: 9) {
                            Text("导入「\(skill.name)」给\(skill.duty)岗位？").scaledFont(.system(size: 15, weight: .semibold))
                            SkillText(store: store, skill: skill)
                            HStack(spacing: 8) {
                                Button("同意，马上启用") { if store.adoptSkill(skill) { store.importing = nil } }.buttonStyle(SoftButton(strong: true))
                                Button("不要") { store.importing = nil }.buttonStyle(SoftButton())
                            }
                        }.card(0.75)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Button { showSources.toggle() } label: {
                            let sources = CollectRequest.Source.allCases
                            let available = sources.filter { !$0.needsKey || store.keyedSources.contains($0) }.count
                            HStack {
                                Label("信息来源", systemImage: showSources ? "chevron.down" : "chevron.right").scaledFont(.headline)
                                Text("需求与付费调研 · \(available)/\(sources.count) 可用").foregroundStyle(Palette.fine)
                                Spacer()
                                Text(showSources ? "收起" : "配置密钥").foregroundStyle(Palette.blue)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        if showSources { SourceList(store: store) }
                    }.card(0.75)
                    ForEach(duties, id: \.self) { duty in section(duty) }
                }.padding(1)
            }
        }.padding(18).scaledFont(.system(size: 13)).background(Palette.canvas).foregroundStyle(Palette.ink)
    }

    private func section(_ duty: String) -> some View {
        let members = store.active.filter { $0.duty == duty }
        let member = members.first
        let ready = store.workspace.capabilities.filter { $0.available(to: duty) && $0.stage == .ready }.count
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(duty).scaledFont(.system(size: 15, weight: .semibold))
                let names = member == nil ? "还没有成员" : members.map(\.shortName).joined(separator: "、")
                Text(names).foregroundStyle(Palette.fine).lineLimit(1).truncationMode(.middle).help(names)
                Spacer()
                Text("\(ready) 项可用").foregroundStyle(ready == 0 ? alertOrange : Palette.fine)
                if let manager = store.workspace.skillManager(watch: store.skillWatch), member != nil, store.live {
                    Button("交给 HR 复核") {
                        do { hrNote = try store.requestSkillCheck(duty, manager: manager) }
                        catch { hrNote = error.localizedDescription }
                    }.buttonStyle(.link)
                }
                if member == nil {
                    Button("新增\(duty)成员") {
                        let form = newMember(duty)
                        store.showCapabilities = false
                        DispatchQueue.main.async { store.employees.editing = form }
                    }.buttonStyle(.link)
                } else if let member {
                    assignmentMenu(duty, member)
                }
            }
            VStack(alignment: .leading, spacing: 12) {
                let items = store.workspace.capabilities.filter { $0.available(to: duty) }
                if items.isEmpty && stopped(duty).isEmpty {
                    Text("尚无岗位技能，可请 HR 起草工作方法。").foregroundStyle(Palette.fine)
                }
                ForEach(items.filter { $0.version != nil } + items.filter { $0.version == nil }) { item in row(item, member) }
                ForEach(stopped(duty)) { item in stoppedRow(item) }
            }.card()
        }
    }

    private func latest(_ module: String) -> CapabilityRequest? { store.shelf.history(of: module).first.flatMap { CapabilityRequest(question: $0.text) } }

    /// Methods the team wrote and switched off. A built-in one is in use again by itself.
    private func stopped(_ duty: String) -> [CapabilityVersion] {
        store.shelf.modules.filter { store.shelf.active[$0] == nil && !store.isBuiltin($0) && latest($0)?.duty == duty }.compactMap { store.shelf.history(of: $0).first }
    }

    private func stoppedRow(_ item: CapabilityVersion) -> some View {
        HStack(spacing: 8) {
            Text(CapabilityRequest(question: item.text)?.name ?? "").fontWeight(.semibold)
            Text("已停用").scaledFont(.caption).foregroundStyle(Palette.fine)
            Spacer()
            Button("启用") { store.useSkill(item.number, of: item.module) }.buttonStyle(SoftButton())
        }.foregroundStyle(Palette.fine)
    }

    /// Versions of a method, for both the team's own and improved built-in ones.
    @ViewBuilder private func versions(_ item: Capability) -> some View {
        let history = store.shelf.history(of: item.id)
        if !history.isEmpty {
            Menu("版本") {
                ForEach(history) { version in
                    Button("\(version.number == item.version ? "正在用" : "换回")第 \(version.number) 版 · \(version.created.formatted(.dateTime.month().day().hour().minute()))") {
                        store.useSkill(version.number, of: item.id)
                    }.disabled(version.number == item.version)
                }
                Divider()
                if let current = history.first(where: { $0.number == item.version }) {
                    Button("导出…") { store.exportSkill(current) }
                    Button(store.isBuiltin(item.id) ? "换回内置版" : "停用") { store.useSkill(nil, of: item.id) }
                }
            }.menuStyle(.borderlessButton).fixedSize()
        }
    }

    @ViewBuilder private func assignmentMenu(_ duty: String, _ member: Role) -> some View {
        let tasks = store.workspace.capabilities.filter { $0.available(to: duty) && $0.stage == .ready && $0.example != nil }
        if tasks.count > 1 {
            Menu("派给\(member.shortName)") {
                ForEach(tasks) { task in
                    Button(task.name) { prepare(task, for: member) }
                }
            }.fixedSize().help("选择任务后填入聊天框，补充资料后再发送")
        } else if let task = tasks.first {
            Button("派给\(member.shortName)") { prepare(task, for: member) }
                .buttonStyle(SoftButton()).help("把「\(task.name)」填入聊天框，补充资料后再发送")
        }
    }

    private func prepare(_ task: Capability, for member: Role) {
        guard let example = task.example else { return }
        store.showCapabilities = false
        compose("@\(member.title) \(example)")
    }

    private func row(_ item: Capability, _ member: Role?) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(item.name).fontWeight(.semibold)
                    Text(item.stage == .ready ? "可用" : "待建设").scaledFont(.caption).foregroundStyle(item.stage == .ready ? moneyGreen : Palette.fine)
                    if let version = item.version { Text("团队自建 · 第 \(version) 版").scaledFont(.caption).foregroundStyle(Palette.blue) }
                }
                Text(item.purpose).fixedSize(horizontal: false, vertical: true)
                if !item.needs.isEmpty {
                    Text((item.stage == .ready ? "你提供：" : "建设前需要：") + item.needs.joined(separator: "；"))
                        .foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            versions(item)
            if item.id == "content-publish", store.has(BusinessPlugin.id) {
                Button("打开宣发中心") {
                    store.showCapabilities = false
                    DispatchQueue.main.async { store.openStudio(member: member) }
                }.buttonStyle(SoftButton())
            }
        }
    }
}

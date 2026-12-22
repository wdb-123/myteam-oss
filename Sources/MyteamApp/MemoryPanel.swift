import SwiftUI
import MyteamCore

/// Who knows what: the company's knowledge, each job's memory, access to the systems, and the full record behind it.
struct MemoryPanel: View {
    let store: DemoStore
    var visible = true
    private enum Page: String { case knowledge, notes, access, talks, runs, resources, library, devices }
    private var page: Page { Page(rawValue: store.infoTab) ?? .access }
    /// Nil shows every job.
    @State private var duty: String?
    @State private var archived = false
    @State private var editing: ProjectMemory?
    @State private var actions: ProjectMemory?
    /// Put together in the background. Nil while that happens.
    @State private var talks: [TimelineEntry]?
    @State private var limit = 20
    @State private var opened: Set<Int> = []
    @State private var shown: String?

    private var projectPaths: [String] {
        let bound = store.workspace.roles.values.compactMap(\.directory)
        return Set(bound + store.workspace.memoryProjects).sorted()
    }

    var body: some View {
        // The global tabs do not consume the project index or any of its history.
        let scoped = visible && (page == .notes || page == .talks || page == .runs)
        let projects = scoped ? projectPaths : []
        let project = scoped ? store.memoryProject ?? projects.first : nil
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                // Project filters only apply to project history and notes.
                if projects.count > 1 {
                    Picker("项目", selection: Binding(get: { project }, set: { store.memoryProject = $0 })) {
                        ForEach(projects, id: \.self) { path in
                            Text(URL(fileURLWithPath: path).lastPathComponent).tag(Optional(path))
                        }
                    }.labelsHidden().frame(maxWidth: 160).help(project ?? "")
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 2) {
                        ForEach(sections, id: \.0) { tab($0.1, $0.0) }
                    }.padding(3).background(Palette.tan.opacity(0.5), in: RoundedRectangle(cornerRadius: 9)).fixedSize()
                    Picker("公司信息", selection: Binding(get: { category.rawValue }, set: { store.infoTab = $0 })) {
                        ForEach(sections, id: \.0) { Text($0.1).tag($0.0.rawValue) }
                    }.labelsHidden().frame(width: 128)
                }
                Spacer()
                if let moving = store.moving { ProgressView().controlSize(.small); Text(moving).font(.callout) }
                Menu("迁移") {
                    Button("打包带走…") { store.packEverything() }
                    Button("从迁移包恢复…") { store.unpackEverything() }
                    Divider()
                    Button("换过账号，重新接上对话") { store.reconnectTools() }
                }.fixedSize().disabled(!store.live || store.running || store.moving != nil || store.restored)
                    .help("把项目文件、团队、记忆和对话带到另一台电脑或另一个账号")
            }
            if !subpages.isEmpty {
                Picker("查看", selection: Binding(get: { page.rawValue }, set: { store.infoTab = $0 })) {
                    ForEach(subpages, id: \.0) { Text($0.1).tag($0.0.rawValue) }
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
            }
            Text(about)
                .font(.callout).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
            if visible && page == .notes {
                HStack(spacing: 10) {
                    Picker("岗位", selection: $duty) {
                        Text("全部岗位").tag(String?.none)
                        ForEach(duties, id: \.self) { Text($0).tag(Optional($0)) }
                    }.labelsHidden().fixedSize()
                    Toggle("只看已归档", isOn: $archived)
                }
            }
            Divider()
            ZStack {
                RetainedPage(active: page == .knowledge) {
                    ScrollView { KnowledgeBoard(store: store).padding(2) }
                }
                RetainedPage(active: page == .access) {
                    ScrollView { VStack(alignment: .leading, spacing: 12) { AccessBoard(store: store, duties: duties) }.padding(2) }
                }
                RetainedPage(active: page == .resources) {
                    SessionBoard(store: store)
                }
                if visible && page == .library {
                    SharedResourceBoard(store: store)
                } else if visible && page == .devices {
                    DeviceBoard(store: store)
                } else if scoped {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            if page == .talks {
                                let talks = shown == project ? self.talks : nil
                                if talks == nil { ProgressView("正在读取三个工具的对话").frame(maxWidth: .infinity).padding(.top, 60) }
                                else if talks?.isEmpty == true { empty("这个项目还没有对话。") }
                                if let talks {
                                    ForEach(talks.suffix(limit).reversed()) { entry in row(entry) }
                                    if talks.count > limit { Button("显示更早的（还有 \(talks.count - limit) 轮）") { limit += 20 }.buttonStyle(.link).frame(maxWidth: .infinity) }
                                }
                            } else if page == .runs {
                                let runs = store.workspace.runs.reversed().filter { $0.directory == project }
                                if runs.isEmpty { empty("还没有执行记录。") }
                                ForEach(runs.prefix(limit)) { run in row(run) }
                                if runs.count > limit { Button("显示更早的（还有 \(runs.count - limit) 条）") { limit += 20 }.buttonStyle(.link).frame(maxWidth: .infinity) }
                            } else {
                                let team = store.workspace
                                let owners = Dictionary(uniqueKeysWithValues: team.employees.map { ($0.id, $0.duty) })
                                let memories = team.memories.reversed().filter { item in
                                    guard !item.hidden, item.project == project, item.retired == archived else { return false }
                                    guard let duty else { return true }
                                    let audience = team.audience(of: item, owner: owners[item.employeeID])
                                    return audience.contains(duty) || audience.contains(ProjectMemory.everyone)
                                }
                                if memories.isEmpty { empty(archived ? "没有已归档的记录。" : "还没有记录。员工完成任务后会自动写入。") }
                                ForEach(memories.prefix(limit)) { memory in row(memory, audience: team.audience(of: memory, owner: owners[memory.employeeID])) }
                                if memories.count > limit { Button("显示更早的（还有 \(memories.count - limit) 条）") { limit += 20 }.buttonStyle(.link).frame(maxWidth: .infinity) }
                            }
                        }.padding(2)
                    }.id(page)
                }
            }
        }.frame(maxHeight: .infinity, alignment: .top)
            .onChange(of: page) { limit = 20 }
            .sheet(item: $editing) { MemoryEditor(store: store, memory: $0) }
            .task(id: [project ?? "", visible && page == .talks ? String(store.workspace.events.count) : ""]) {
                if shown != project { talks = nil; opened = []; limit = 20; shown = project }
                guard visible, page == .talks else { return }
                guard let project else { talks = []; return }
                let found = await store.timeline(in: project)
                if !Task.isCancelled { talks = found }
            }
    }

    private let sections: [(Page, String)] = [
        (.access, "团队知识与权限"), (.resources, "对话档案"), (.runs, "执行记录"), (.devices, "设备运维")
    ]

    private var category: Page {
        switch page {
        case .knowledge, .notes, .library: .access
        case .talks: .resources
        default: page
        }
    }

    private var subpages: [(Page, String)] {
        switch category {
        case .access: [(.access, "员工能看什么"), (.knowledge, "公共知识"), (.notes, "岗位记忆"), (.library, "共享资料")]
        case .resources: [(.resources, "会话说明与原文"), (.talks, "项目时间线")]
        default: []
        }
    }

    private func tab(_ title: String, _ target: Page) -> some View {
        let selected = category == target
        return Button { store.infoTab = target.rawValue } label: {
            Text(title).fontWeight(selected ? .semibold : .regular).lineLimit(1)
                .padding(.horizontal, 10).frame(height: 27)
                .background(selected ? Palette.page : .clear, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func row(_ entry: TimelineEntry) -> some View {
        let open = opened.contains(entry.id)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(entry.member ?? "直接对话").font(.caption.weight(.semibold)).padding(.horizontal, 7).padding(.vertical, 3)
                    .background(Palette.tan, in: Capsule())
                Text((entry.engine?.rawValue ?? "未记录") + (entry.date.map { " · " + $0.formatted(date: .abbreviated, time: .shortened) } ?? ""))
                    .font(.caption).foregroundStyle(Palette.fine)
                Spacer(minLength: 0)
                Button(open ? "收起" : "展开") { if open { opened.remove(entry.id) } else { opened.insert(entry.id) } }.buttonStyle(.borderless).font(.caption)
            }
            if open {
                OutgoingMessage(text: entry.user)
            } else {
                Text(verbatim: String(entry.user.prefix(160))).fontWeight(.medium).lineLimit(2)
                    .textSelection(.enabled).padding(.horizontal, 12).padding(.vertical, 7)
                    .background(Palette.tan.opacity(0.75), in: RoundedRectangle(cornerRadius: 12))
                    .frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 40)
            }
            Text(verbatim: open ? entry.reply : String(entry.reply.prefix(240))).lineLimit(open ? nil : 2).textSelection(.enabled)
        }.padding(9).frame(maxWidth: .infinity, alignment: .leading).RPGFrame(Palette.page)
    }

    private var duties: [String] {
        let extra = Set(store.workspace.employees.map(\.duty)).subtracting(DataSet.duties)
        return DataSet.duties + extra.sorted()
    }

    private var about: String {
        switch page {
        case .knowledge: "公共知识经你批准后发给所有岗位。各 AI 的项目对话自动收录到「对话档案」，员工按权限查阅。"
        case .notes: "岗位记忆是短小、可持续的决策、约定、进度和待办，会在相关岗位的下一次任务中自动带入；它不是原文档案，也不保存完整对话。"
        case .access: "所有岗位默认可全局查阅本机已同步的工具对话。选择员工查看可读范围。下方权限按岗位生效。"
        case .library: "这里只管理提取的摘要。同项目同内容合并显示，停用会停止后续投递，原文仍保留。要限制原文，请到「对话档案」停用自动检索。"
        case .devices: "每台设备一张卡片，存在项目的「设备运维」文件夹，由平台运维维护。技术员工可申请使用已存密码检查设备。你在通知里批准一次，本机代为登录，只把检查结果交给员工。"
        case .resources: "在岗员工默认可跨项目查阅。指定负责人会限制自动检索，勾选仅用于整理摘要。展开项目看说明，点标题查原文。"
        case .talks: "全部对话是只读检索视图：按项目查看完整群聊和工具对话，供你查证，不会自动成为岗位记忆。"
        case .runs: "执行记录是审计视图：工具、运行状态、结果和改动文件。它证明任务怎么执行，不等于岗位记忆或共享资料。"
        }
    }

    private func empty(_ text: String) -> some View {
        Text(text).foregroundStyle(Palette.fine).frame(maxWidth: .infinity).padding(.top, 60)
    }

    private func caption(_ name: String, _ engine: Engine, _ date: Date) -> some View {
        Text("\(name) · \(engine.rawValue) · \(date.formatted(date: .abbreviated, time: .shortened))")
            .font(.caption).foregroundStyle(Palette.fine)
    }

    private func row(_ memory: ProjectMemory, audience: [String]) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(memory.kind.rawValue).font(.caption.weight(.semibold)).padding(.horizontal, 7).padding(.vertical, 3)
                .background(Palette.tan, in: Capsule())
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: memory.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Text("给 \(audience.joined(separator: "、")) · \(memory.employee) · \(memory.engine.rawValue) · \(memory.created.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption).foregroundStyle(Palette.fine)
            }
            Spacer(minLength: 0)
            Button { actions = memory } label: {
                Image(systemName: "ellipsis").frame(width: 24, height: 22).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("管理这条记忆").help("编辑、设置可见岗位、归档或删除")
                .popover(isPresented: Binding(get: { actions?.id == memory.id }, set: { if !$0 { actions = nil } })) {
                    memoryActions(memory)
                }
        }.padding(9).frame(maxWidth: .infinity, alignment: .leading).RPGFrame(Palette.page)
    }

    private func memoryActions(_ memory: ProjectMemory) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button("编辑") { actions = nil; editing = memory }
            Menu("还给谁看") {
                Toggle("全员", isOn: reader(memory, ProjectMemory.everyone))
                Divider()
                ForEach(duties, id: \.self) { Toggle($0, isOn: reader(memory, $0)) }
            }
            Button(memory.retired ? "恢复使用" : "归档") {
                actions = nil
                store.curate { $0.retire(memory, !memory.retired) }
            }
            Divider()
            Button("删除", role: .destructive) { actions = nil; store.curate { $0.forget(memory) } }
            Text("归档或删除后，以后派活不再附上。已发送过的对话仍可能记得。")
                .font(.caption).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
        }.padding(12).frame(width: 216)
    }

    private func reader(_ memory: ProjectMemory, _ duty: String) -> Binding<Bool> {
        Binding(get: { store.workspace.audience(of: memory).contains(duty) }, set: { on in
            store.curate { $0.address(memory, to: on ? memory.readers + [duty] : memory.readers.filter { $0 != duty }) }
        })
    }

    private func row(_ run: RunRecord) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(verbatim: run.instruction).lineLimit(2).textSelection(.enabled)
                Spacer(minLength: 6)
                Text(run.outcome == .completed ? "已完成" : "未完成").font(.caption).foregroundStyle(Palette.fine)
            }
            if let files = run.files, !files.isEmpty {
                Text("改动 \(files.count) 个文件：" + files.prefix(8).joined(separator: "、") + (files.count > 8 ? " 等" : ""))
                    .font(.callout).textSelection(.enabled).help(files.prefix(60).joined(separator: "\n"))
            }
            HStack(spacing: 4) {
                caption(run.employee, run.engine, run.finished)
                if let started = run.started {
                    Text("· 用时 \(Int(run.finished.timeIntervalSince(started).rounded())) 秒").font(.caption).foregroundStyle(Palette.fine)
                }
            }
        }.padding(9).frame(maxWidth: .infinity, alignment: .leading).RPGFrame(Palette.page)
    }
}

/// The company's knowledge, by topic. Suggestions from members come first.
private struct KnowledgeBoard: View {
    let store: DemoStore
    @State private var editing: Knowledge?

    var body: some View {
        let business = store.business
        let approved = Dictionary(grouping: business.approvedKnowledge, by: \.topic)
        LazyVStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("已用 \(business.knowledgeSize) / \(Knowledge.limit) 字").font(.caption).foregroundStyle(Palette.fine)
                Spacer()
                Menu {
                    ForEach(Knowledge.Topic.allCases, id: \.self) { topic in
                        Button(topic.rawValue) { editing = Knowledge(topic, "") }
                    }
                } label: {
                    Label("添加知识", systemImage: "plus")
                }.fixedSize().help("选择要添加的知识主题")
            }
            let ideas = business.suggestedKnowledge
            if !ideas.isEmpty {
                Text("等你批准 \(ideas.count)").fontWeight(.semibold)
                ForEach(ideas) { item in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(verbatim: item.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 8) {
                            Text("\(item.topic.rawValue) · \(item.author ?? "你")建议").font(.caption).foregroundStyle(Palette.fine)
                            Spacer()
                            Button("批准") { approve(item) }.buttonStyle(SoftButton(strong: true))
                            Menu {
                                Button("修改建议…") { editing = item }
                                Button("不采用", role: .destructive) { remove(item) }
                            } label: {
                                Image(systemName: "ellipsis.circle")
                            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                                .accessibilityLabel("建议操作").help("修改或不采用")
                        }
                    }.card(0.75)
                }
            }
            ForEach(Knowledge.Topic.allCases, id: \.self) { topic in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(topic.rawValue).fontWeight(.semibold)
                        Text(topic.hint).font(.caption).foregroundStyle(Palette.fine)
                        Spacer()
                    }
                    ForEach(approved[topic, default: []]) { item in
                        HStack(alignment: .top) {
                            Text(verbatim: item.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            Button { editing = item } label: {
                                Label("编辑", systemImage: "pencil").labelStyle(.iconOnly)
                            }.buttonStyle(.borderless).help("编辑这条知识")
                        }.padding(9).frame(maxWidth: .infinity, alignment: .leading).RPGFrame(Palette.page)
                    }
                }
            }
        }.sheet(item: $editing) { KnowledgeEditor(store: store, item: $0) }
    }

    private func approve(_ item: Knowledge) {
        store.edit { book in if let i = book.knowledge?.firstIndex(where: { $0.id == item.id }) { book.knowledge![i].approved = true; book.knowledge![i].updated = Date() } }
    }
    private func remove(_ item: Knowledge) { store.edit { $0.knowledge?.removeAll { $0.id == item.id } } }
}

struct KnowledgeEditor: View {
    let store: DemoStore
    @State var item: Knowledge
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let known = store.business.knowledge?.contains { $0.id == item.id } ?? false
        VStack(alignment: .leading, spacing: 14) {
            Text("公共知识").font(.title2.bold())
            Picker("主题", selection: $item.topic) { ForEach(Knowledge.Topic.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
            TextField("内容", text: $item.text, prompt: Text(item.topic.hint), axis: .vertical).lineLimit(3...8).textFieldStyle(.roundedBorder)
            Text("保存后立即对所有岗位生效。不要写密码、密钥或个人隐私。").font(.callout).foregroundStyle(Palette.fine)
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                if known { Button("删除", role: .destructive) { save { $0.knowledge?.removeAll { $0.id == item.id } } } }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    var next = item
                    (next.text, next.approved, next.updated) = (item.text.trimmingCharacters(in: .whitespacesAndNewlines), true, Date())
                    save { book in
                        if let i = book.knowledge?.firstIndex(where: { $0.id == next.id }) { book.knowledge![i] = next } else { book.knowledge = (book.knowledge ?? []) + [next] }
                    }
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width: 500).foregroundStyle(Palette.ink).background(Palette.paper)
    }

    private func save(_ change: (inout Business) -> Void) {
        do { try store.updateBusiness(change); dismiss() } catch { self.error = error.localizedDescription }
    }
}

private struct MemoryEditor: View {
    let store: DemoStore
    let memory: ProjectMemory
    @State private var text: String
    @Environment(\.dismiss) private var dismiss
    init(store: DemoStore, memory: ProjectMemory) { (self.store, self.memory) = (store, memory); _text = State(initialValue: memory.text) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("编辑\(memory.kind.rawValue)").font(.title2.bold())
            TextField("内容", text: $text, axis: .vertical).lineLimit(3...8).textFieldStyle(.roundedBorder)
            Text("最多 300 字。已经读过旧内容的成员，下次任务会收到新内容。").font(.callout).foregroundStyle(Palette.fine)
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") { store.curate { try $0.rewrite(memory, as: text) }; dismiss() }.keyboardShortcut(.defaultAction)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(22).frame(width: 500).foregroundStyle(Palette.ink).background(Palette.paper)
    }
}

/// Which job may see or add to which system.
private struct AccessBoard: View {
    let store: DemoStore
    let duties: [String]
    private struct Cell: Hashable { let duty: String; let data: DataSet }
    @State private var selected: Cell?

    var body: some View {
        let business = store.business
        EmployeeKnowledge(store: store)
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 10) {
            GridRow {
                Text("岗位")
                ForEach(DataSet.allCases, id: \.self) { Text($0.rawValue).fixedSize(horizontal: false, vertical: true) }
            }.font(.callout.weight(.semibold))
            Divider()
            ForEach(duties, id: \.self) { duty in
                GridRow {
                    Text(duty).fontWeight(.medium)
                    ForEach(DataSet.allCases, id: \.self) { data in
                        let level = business.level(data, for: duty)
                        let cell = Cell(duty: duty, data: data)
                        Button { selected = cell } label: {
                            HStack(spacing: 4) {
                                Text(level == .none ? "—" : level.rawValue)
                                Image(systemName: "chevron.down").font(.caption2)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).fixedSize()
                            .accessibilityLabel("\(duty)对\(data.rawValue)：\(level.rawValue)")
                            .popover(isPresented: Binding(get: { selected == cell }, set: { if !$0 { selected = nil } })) {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text("\(duty) · \(data.rawValue)").font(.headline)
                                    ForEach(data.levels, id: \.self) { choice in
                                        Button {
                                            selected = nil
                                            store.edit { $0.setLevel(choice, data, for: duty) }
                                        } label: {
                                            Label(choice.rawValue, systemImage: choice == level ? "checkmark.circle.fill" : "circle")
                                        }.buttonStyle(.plain)
                                    }
                                }.padding(12)
                            }
                    }
                }
            }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).RPGFrame(Palette.page)
    }
}

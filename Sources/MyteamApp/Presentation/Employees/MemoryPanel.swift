import SwiftUI
import MyteamCore

/// One place for what the team shares. Memory is one list, whatever it came from; the raw record is
/// what it was taken from; access decides who reads which system.
struct MemoryPanel: View {
    let store: AppStore
    var visible = true
    /// Raw values are stored in settings. Older values still open the tab they moved to.
    private enum Page: String { case notes, resources, talks, runs, access }
    private enum Tab: String, CaseIterable { case memory = "共享记忆", record = "原始记录", access = "权限" }
    private enum Status: String, CaseIterable { case inUse = "使用中", pending = "待批准", archived = "已归档" }
    private var page: Page {
        switch store.infoTab {
        case "knowledge", "library", "devices": .notes
        default: Page(rawValue: store.infoTab) ?? .notes
        }
    }
    /// Nil is the whole company.
    @State private var scope: String?
    @State private var kind: ProjectMemory.Kind?
    @State private var origin: ProjectMemory.Origin?
    /// Shows only what this member is given.
    @State private var viewer: String?
    @State private var status = Status.inUse
    @State private var editing: ProjectMemory?
    @State private var adding = false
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

    private var tab: Tab {
        switch page {
        case .notes: .memory
        case .access: .access
        default: .record
        }
    }

    var body: some View {
        // The enclosing RetainedPage already hides the panel. Keep the selected
        // notes and filters mounted when visiting chat, but suspend raw history.
        let projects = visible || page == .notes ? projectPaths : []
        let project = store.employees.memoryProject ?? projects.first
        let filterKey: [String] = filterState
        let talkKey: [String] = talkState(project)
        return content(projects, project)
            .onChange(of: page) { limit = 20 }
            .onChange(of: filterKey) { limit = 20 }
            .sheet(item: $editing) { MemoryEditor(store: store, memory: $0) }
            .sheet(isPresented: $adding) { MemoryComposer(store: store, project: scope ?? ProjectMemory.company, duties: duties) }
            .task(id: talkKey) { await loadTalks(project) }
    }

    private var filterState: [String] {
        [scope ?? "", kind?.rawValue ?? "", origin?.rawValue ?? "", viewer ?? "", status.rawValue]
    }

    private func talkState(_ project: String?) -> [String] {
        let events = visible && page == .talks ? String(store.workspace.events.count) : ""
        return [project ?? "", events]
    }

    private func loadTalks(_ project: String?) async {
        if shown != project { talks = nil; opened = []; limit = 20; shown = project }
        guard visible, page == .talks else { return }
        guard let project else { talks = []; return }
        let found = await store.timeline(in: project)
        if !Task.isCancelled { talks = found }
    }

    private func content(_ projects: [String], _ project: String?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            toolbar(projects, project)
            if tab == .memory { filters(projects) }
            Divider()
            pages(project)
        }.frame(maxHeight: .infinity, alignment: .top)
    }

    private func pages(_ project: String?) -> some View {
        ZStack {
            RetainedPage(active: page == .access) {
                ScrollView { AccessBoard(store: store, duties: duties).padding(2) }
            }
            RetainedPage(active: page == .resources) {
                SessionBoard(store: store)
            }
            if page == .notes {
                notes
            } else if visible && (page == .talks || page == .runs) {
                history(project)
            }
        }
    }

    private var notes: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                let memories = shownMemories
                if memories.isEmpty { empty(emptyText) }
                ForEach(memories.prefix(limit)) { memory in row(memory) }
                if memories.count > limit { Button("显示更早的（还有 \(memories.count - limit) 条）") { limit += 20 }.buttonStyle(.link).frame(maxWidth: .infinity) }
            }.padding(2)
        }
    }

    private func toolbar(_ projects: [String], _ project: String?) -> some View {
        HStack(spacing: 10) {
            Picker("共享记忆", selection: Binding(get: { tab }, set: { choice in
                store.infoTab = switch choice { case .memory: Page.notes.rawValue; case .record: Page.resources.rawValue; case .access: Page.access.rawValue }
            })) {
                ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().pickerStyle(.segmented).fixedSize()
            if tab == .record {
                Picker("记录", selection: Binding(get: { page.rawValue }, set: { store.infoTab = $0 })) {
                    Text("会话").tag(Page.resources.rawValue)
                    Text("时间线").tag(Page.talks.rawValue)
                    Text("执行记录").tag(Page.runs.rawValue)
                }.labelsHidden().fixedSize()
                if page != .resources, projects.count > 1 {
                    Picker("项目", selection: Binding(get: { project }, set: { store.employees.memoryProject = $0 })) {
                        ForEach(projects, id: \.self) { Text(URL(fileURLWithPath: $0).lastPathComponent).tag(Optional($0)) }
                    }.labelsHidden().frame(maxWidth: 160).help(project ?? "")
                }
            }
            Image(systemName: "info.circle").foregroundStyle(Palette.fine).help(about).accessibilityLabel(about)
            Spacer()
            if let moving = store.moving { ProgressView().controlSize(.small); Text(moving).scaledFont(.callout) }
        }
    }

    private func history(_ project: String?) -> some View {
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
                } else {
                    let runs = store.workspace.runs.reversed().filter { $0.directory == project }
                    if runs.isEmpty { empty("还没有执行记录。") }
                    ForEach(runs.prefix(limit)) { run in row(run) }
                    if runs.count > limit { Button("显示更早的（还有 \(runs.count - limit) 条）") { limit += 20 }.buttonStyle(.link).frame(maxWidth: .infinity) }
                }
            }.padding(2)
        }.id(page)
    }

    private func filters(_ projects: [String]) -> some View {
        let team = store.workspace
        let waiting = team.memories.filter { $0.pending && !$0.hidden }.count
        let members = team.active + [team.secretary]
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Picker("范围", selection: $scope) {
                    Text("全公司").tag(String?.none)
                    ForEach(projects, id: \.self) { Text(URL(fileURLWithPath: $0).lastPathComponent).tag(Optional($0)) }
                }.labelsHidden().fixedSize().help(scope ?? "所有岗位可按需查阅")
                Picker("类型", selection: $kind) {
                    Text("全部类型").tag(ProjectMemory.Kind?.none)
                    ForEach(ProjectMemory.Kind.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                }.labelsHidden().fixedSize()
                Picker("来源", selection: $origin) {
                    Text("全部来源").tag(ProjectMemory.Origin?.none)
                    ForEach(ProjectMemory.Origin.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                }.labelsHidden().fixedSize()
                Picker("以谁的视角", selection: $viewer) {
                    Text("所有人").tag(String?.none)
                    ForEach(members) { Text("\($0.title) 能看到的").tag(Optional($0.id)) }
                }.labelsHidden().fixedSize().help("只显示这位员工会收到的记忆")
                Spacer()
                Button { adding = true } label: { Label("添加", systemImage: "plus") }.buttonStyle(SoftButton(strong: true))
                    .disabled(!store.live).help(scope == nil ? "写给全公司的记忆" : "写给这个项目的记忆")
            }
            HStack(spacing: 10) {
                Picker("状态", selection: $status) {
                    ForEach(Status.allCases, id: \.self) { item in
                        Text(item == .pending && waiting > 0 ? "待批准 \(waiting)" : item.rawValue).tag(item)
                    }
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                if scope == nil {
                    Text("全公司已用 \(team.companySize) / \(ProjectMemory.companyLimit) 字").scaledFont(.caption).foregroundStyle(Palette.fine)
                }
            }
        }
    }

    /// Newest first. Every filter narrows the same list.
    private var shownMemories: [ProjectMemory] {
        let team = store.workspace
        let place = scope ?? ProjectMemory.company
        let sees = viewer.flatMap { id in (team.active + [team.secretary]).first { $0.id == id } }.map { team.readable(by: $0, business: store.business) }
        return team.memories.reversed().filter { item in
            guard !item.hidden, item.project == place || status == .pending && scope == nil else { return false }
            switch status {
            case .inUse: guard item.inUse else { return false }
            case .pending: guard item.pending else { return false }
            case .archived: guard item.retired else { return false }
            }
            return (kind.map { item.kind == $0 } ?? true) && (origin.map { item.origin == $0 } ?? true) && (sees?(item) ?? true)
        }
    }

    private var emptyText: String {
        switch status {
        case .pending: "没有等你批准的记忆。"
        case .archived: "没有已归档的记忆。"
        case .inUse: scope == nil ? "还没有全公司记忆。点「添加」写下所有人都要遵守的事。" : "还没有记录。员工完成任务后会自动写入。"
        }
    }

    private func row(_ entry: TimelineEntry) -> some View {
        let open = opened.contains(entry.id)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(entry.member ?? "直接对话").scaledFont(.caption.weight(.semibold)).padding(.horizontal, 7).padding(.vertical, 3)
                    .background(Palette.tan, in: Capsule())
                Text((entry.engine?.rawValue ?? "未记录") + (entry.date.map { " · " + $0.formatted(date: .abbreviated, time: .shortened) } ?? ""))
                    .scaledFont(.caption).foregroundStyle(Palette.fine)
                Spacer(minLength: 0)
                Button(open ? "收起" : "展开") { if open { opened.remove(entry.id) } else { opened.insert(entry.id) } }.buttonStyle(.borderless).scaledFont(.caption)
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
        case .notes: "所有共享记忆在一处：全公司的约定、岗位写下的决策和进度、从会话整理的资料、外部工具记下的内容。员工建议写给全公司的先进「待批准」。进度每人每项目只留最近 \(ProjectMemory.progressKept) 条。"
        case .access: "按岗位设置能看和登记哪些业务资料。「对话」一列决定能否查阅工具会话和会话整理的资料。"
        case .resources: "本机三个工具的会话。可指定负责人、归到项目，或把选中的会话整理为共享记忆。"
        case .talks: "项目时间线是只读的：完整群聊和工具对话，供你查证。"
        case .runs: "执行记录是审计视图：工具、运行状态、结果和改动文件。"
        }
    }

    private func empty(_ text: String) -> some View {
        Text(text).foregroundStyle(Palette.fine).frame(maxWidth: .infinity).padding(.top, 60)
    }

    private func caption(_ name: String, _ engine: Engine, _ date: Date) -> some View {
        Text("\(name) · \(engine.rawValue) · \(date.formatted(date: .abbreviated, time: .shortened))")
            .scaledFont(.caption).foregroundStyle(Palette.fine)
    }

    private func row(_ memory: ProjectMemory) -> some View {
        let audience = store.workspace.audience(of: memory)
        let from = memory.detail.source ?? "\(memory.employee) · \(memory.engine.rawValue)"
        return HStack(alignment: .top, spacing: 10) {
            Text(memory.detail.topic ?? memory.kind.rawValue).scaledFont(.caption.weight(.semibold)).padding(.horizontal, 7).padding(.vertical, 3)
                .background(Palette.tan, in: Capsule())
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: memory.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Text("给 \(audience.joined(separator: "、")) · \(memory.origin.rawValue) · \(from) · \(memory.created.formatted(date: .abbreviated, time: .shortened))")
                    .scaledFont(.caption).foregroundStyle(Palette.fine).lineLimit(2)
            }
            Spacer(minLength: 0)
            if memory.pending {
                Button("批准") { store.curate { try $0.approve(memory) } }.buttonStyle(SoftButton(strong: true))
            }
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
                if memory.kind != .reference { Toggle("全员", isOn: reader(memory, ProjectMemory.everyone)); Divider() }
                ForEach(duties, id: \.self) { Toggle($0, isOn: reader(memory, $0)) }
            }
            if !memory.pending {
                Button(memory.retired ? "恢复使用" : "归档") {
                    actions = nil
                    store.curate { $0.retire(memory, !memory.retired) }
                }
            }
            Divider()
            Button(memory.pending ? "不采用" : "删除", role: .destructive) { actions = nil; store.curate { $0.forget(memory) } }
            Text("归档或删除后，以后派活不再附上。已发送过的对话仍可能记得。")
                .scaledFont(.caption).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
        }.padding(12).frame(width: 216)
    }

    private func reader(_ memory: ProjectMemory, _ duty: String) -> Binding<Bool> {
        Binding(get: { memory.kind == .reference ? memory.readers.contains(duty) : store.workspace.audience(of: memory).contains(duty) }, set: { on in
            store.curate { $0.address(memory, to: on ? memory.readers + [duty] : memory.readers.filter { $0 != duty }) }
        })
    }

    private func row(_ run: RunRecord) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(verbatim: run.instruction).lineLimit(2).textSelection(.enabled)
                Spacer(minLength: 6)
                Text(run.outcome == .completed ? "已完成" : "未完成").scaledFont(.caption).foregroundStyle(Palette.fine)
            }
            if let files = run.files, !files.isEmpty {
                Text("改动 \(files.count) 个文件：" + files.prefix(8).joined(separator: "、") + (files.count > 8 ? " 等" : ""))
                    .scaledFont(.callout).textSelection(.enabled).help(files.prefix(60).joined(separator: "\n"))
            }
            HStack(spacing: 4) {
                caption(run.employee, run.engine, run.finished)
                if let started = run.started {
                    Text("· 用时 \(Int(run.finished.timeIntervalSince(started).rounded())) 秒").scaledFont(.caption).foregroundStyle(Palette.fine)
                }
            }
        }.padding(9).frame(maxWidth: .infinity, alignment: .leading).RPGFrame(Palette.page)
    }
}

/// A memory the user writes, for the whole company or one project.
private struct MemoryComposer: View {
    let store: AppStore
    let project: String
    let duties: [String]
    @State private var text = ""
    @State private var kind = ProjectMemory.Kind.convention
    @State private var topic = Knowledge.Topic.company
    @State private var readers: Set<String> = [ProjectMemory.everyone]
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let company = project == ProjectMemory.company
        VStack(alignment: .leading, spacing: 14) {
            Text(company ? "写给全公司" : "写给 \(URL(fileURLWithPath: project).lastPathComponent)").scaledFont(.title2.bold())
            if company {
                Picker("主题", selection: $topic) { ForEach(Knowledge.Topic.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
            } else {
                Picker("类型", selection: $kind) { ForEach(ProjectMemory.Kind.written, id: \.self) { Text($0.rawValue).tag($0) } }
            }
            TextField("内容", text: $text, prompt: Text(company ? topic.hint : "一句话写清楚"), axis: .vertical).lineLimit(3...8).textFieldStyle(.roundedBorder)
            Menu("给谁看：" + (readers.contains(ProjectMemory.everyone) ? "全员" : readers.sorted().joined(separator: "、"))) {
                Toggle("全员", isOn: Binding(get: { readers.contains(ProjectMemory.everyone) }, set: { readers = $0 ? [ProjectMemory.everyone] : [] }))
                Divider()
                ForEach(duties, id: \.self) { duty in
                    Toggle(duty, isOn: Binding(get: { readers.contains(duty) }, set: { on in
                        readers.remove(ProjectMemory.everyone)
                        if on { readers.insert(duty) } else { readers.remove(duty) }
                    }))
                }
            }.fixedSize()
            Text(company ? "制度与红线随变化同步，其他内容供相关成员按需查阅，合计最多 \(ProjectMemory.companyLimit) 字。不要写密码、密钥或个人隐私。"
                         : "下一次任务起发给能看到的岗位。不要写密码、密钥或个人隐私。").scaledFont(.callout).foregroundStyle(Palette.fine)
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    do {
                        try store.commit { try $0.projects.add(text, kind: company ? (topic == .decisions ? .decision : .convention) : kind, project: project,
                                                               readers: Array(readers), topic: company ? topic : nil) }
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction).disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(22).frame(width: 500).foregroundStyle(Palette.ink).background(Palette.paper)
    }
}

struct MemoryEditor: View {
    let store: AppStore
    let memory: ProjectMemory
    @State private var text: String
    @Environment(\.dismiss) private var dismiss
    init(store: AppStore, memory: ProjectMemory) { (self.store, self.memory) = (store, memory); _text = State(initialValue: memory.text) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("编辑\(memory.kind.rawValue)").scaledFont(.title2.bold())
            TextField("内容", text: $text, axis: .vertical).lineLimit(3...8).textFieldStyle(.roundedBorder)
            Text(memory.isCompany ? "制度与红线随变化同步，其他内容按需查阅。" : "最多 300 字。修改后，下次查阅时可见新内容。")
                .scaledFont(.callout).foregroundStyle(Palette.fine)
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                // Editing a suggestion is how the user accepts a corrected version of it.
                Button(memory.pending ? "保存并批准" : "保存") {
                    store.curate { team in
                        try team.rewrite(memory, as: text)
                        if memory.pending, let changed = team.memories.first(where: { $0.seq == memory.seq }) { try team.approve(changed) }
                    }
                    dismiss()
                }.keyboardShortcut(.defaultAction)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(22).frame(width: 500).foregroundStyle(Palette.ink).background(Palette.paper)
    }
}

/// Which job may see or add to which system.
private struct AccessBoard: View {
    let store: AppStore
    let duties: [String]
    private struct Cell: Hashable { let duty: String; let data: DataSet }
    @State private var selected: Cell?

    var body: some View {
        let business = store.business
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 10) {
            GridRow {
                Text("岗位")
                ForEach(DataSet.allCases, id: \.self) { Text($0.rawValue).fixedSize(horizontal: false, vertical: true) }
            }.scaledFont(.callout.weight(.semibold))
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
                                Image(systemName: "chevron.down").scaledFont(.caption2)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).fixedSize()
                            .accessibilityLabel("\(duty)对\(data.rawValue)：\(level.rawValue)")
                            .popover(isPresented: Binding(get: { selected == cell }, set: { if !$0 { selected = nil } })) {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text("\(duty) · \(data.rawValue)").scaledFont(.headline)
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

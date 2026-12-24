import SwiftUI
import UniformTypeIdentifiers
import MyteamCore

struct EmployeeEditor: View {
    let store: DemoStore
    @State var form: EmployeeForm
    @State private var error: String?
    @State private var motionDraft: Data?
    @State private var choosingAvatar = false
    @State private var showingLessons = false
    @Environment(\.dismiss) private var dismiss

    private func chooseProject() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK { form.directory = panel.url?.resolvingSymlinksInPath().path }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 12) {
                RunningPortrait(index: form.avatar, edge: 60, draft: motionDraft)
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(form.original == nil ? "新增员工" : "编辑员工").font(.title2.bold())
                        Button("头像与动画") { choosingAvatar.toggle() }
                            .popover(isPresented: $choosingAvatar) { avatarOptions }
                    }
                    Text("名字用于群聊 @，职责会随任务交给这位员工。").foregroundStyle(Palette.fine)
                }
                Spacer()
                Picker("状态", selection: $form.cached) {
                    Text("在岗").tag(false)
                    Text("缓存").tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 125)
            }
            HStack {
                TextField("员工姓名，例如：小林", text: $form.name)
                Picker("职能",selection:$form.unit) {
                    Text("自动识别").tag(Department?.none)
                    ForEach(Department.allCases,id:\.self) { Text($0.rawValue).tag(Optional($0)) }
                }.frame(width:164)
                let led = form.original.map { !store.workspace.team(of: $0).isEmpty } ?? false
                Picker("上级", selection: $form.lead) {
                    Text("直接向你").tag(String?.none)
                    ForEach(store.workspace.employees.filter { $0 != form.original && store.workspace.lead(of: $0) == nil }) { Text($0.shortName).tag(Optional($0.id)) }
                }.frame(width: 150).disabled(led).help(led ? "TA 已带着下属，部门只有一层" : "由谁派活和验收。你仍然可以直接 @ TA")
            }
            Text("岗位职责").fontWeight(.semibold)
            TextEditor(text: $form.job).font(.body).scrollContentBackground(.hidden)
                .frame(height: 54).padding(6).RPGFrame(Palette.page)
            HStack(alignment: .firstTextBaseline) {
                Text("配置文件").fontWeight(.semibold)
                Text("身份、工作方法和交付标准，每次派活都会带上，三个 AI 通用（可选）").foregroundStyle(Palette.fine)
                Spacer()
                if let original = form.original {
                    let count = store.workspace.lessons(of: original).filter { !$0.pending }.count
                    Button(count == 0 ? "工作经验" : "工作经验 \(count) 条") { showingLessons.toggle() }
                        .buttonStyle(.plain).foregroundStyle(Palette.blue)
                        .popover(isPresented: $showingLessons) { LessonList(store: store, role: original) }
                        .help("你纠正过、确认过的做法")
                }
            }
            TextEditor(text: $form.handbook).font(.system(size: 12.5)).scrollContentBackground(.hidden)
                .frame(height: 96).padding(6).RPGFrame(Palette.page)
            TextField("自动派单关键词，例如：回归，测试，验收（可选）", text: $form.words)
            HStack {
                Picker("执行工具", selection: $form.engine) {
                    ForEach(Engine.allCases, id: \.self) { engine in Text(engine.displayName).tag(engine) }
                }.frame(width: 192)
                Spacer()
                if form.directory == nil {
                    Button("选择项目目录", action: chooseProject)
                } else {
                    Menu("项目目录") {
                        Button("更换项目…", action: chooseProject)
                        Button("解绑") { form.directory = nil }
                    }.fixedSize()
                }
            }
            Text(form.directory ?? (form.engine == .claude ? "聊天无需选择项目目录。" : "可先保存，派单前再选择可信目录或关联 Codex 会话。"))
                .lineLimit(2).truncationMode(.middle).foregroundStyle(Palette.fine).textSelection(.enabled)
            HStack(spacing: 12) {
                Picker("执行权限", selection: $form.access) {
                    ForEach(EmployeeAccess.allCases, id: \.self) { access in
                        Text(form.engine == .claude ? (access == .readOnly ? "仅聊天" : "读写副本") : access.label).tag(access)
                    }
                }.pickerStyle(.segmented).frame(width: 248).disabled(form.directory == nil)
                if form.engine == .claude {
                    Text(form.access == .readOnly ? "对话和附件发给 Cage，不共享员工目录" : "仅限已共享的 Git 副本，可写回文件、合成本机旁白。").foregroundStyle(Palette.fine)
                } else {
                    Text(form.directory == nil ? "绑定项目后可开启读写" : form.access == .workspaceWrite
                         ? (form.engine.runsCommands ? "可修改项目、编译测试和合成本机旁白" : "可编辑项目文件，不执行命令") : "可查看和分析，不可改动文件")
                        .foregroundStyle(Palette.fine)
                }
            }
            if form.engine != .claude, let folder = form.directory, store.usesLocalFile, !store.isTrusted(folder) {
                Label("保存后，这位成员用到的 AI 就可以在这个文件夹里工作。", systemImage: "checkmark.shield").foregroundStyle(Palette.fine)
            }
            if form.engine == .claude {
                Text("使用虚拟机中的 Claude 账号，连接失败时停止，不自动切换到本机。").foregroundStyle(Palette.fine)
            } else { BackupPicker(form: $form) }
            if let original = form.original, let state = store.workspace.roles[original],
               form.engine != state.engine || form.directory != state.directory {
                Text((state.hasSession(with: form.engine, directory: form.directory) ? "将继续该工具在此项目的原会话" : "将新开会话，并带上此项目的对话记录和共享记忆") + "。读写需重新授权，当前会话保留。").foregroundStyle(Palette.fine)
            }
            if let error { Text(error).foregroundStyle(.red).lineLimit(2) }
            Divider()
            HStack {
                Text(form.cached ? "缓存期间不接收派单，随时可调回。" : "保存后可从群聊 @ 菜单选择。").foregroundStyle(Palette.fine)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存员工") {
                    do {
                        try store.saveEmployee(form, for: form.original == nil ? store.hiring : nil)
                        if let motionDraft { AvatarMotion.forAvatar(form.avatar).save(motionDraft) }
                        if form.engine != .claude, let folder = form.directory { store.trust(store.trustedProjects.union([folder])) }
                        dismiss()
                    }
                    catch { self.error = error.localizedDescription }
                }.buttonStyle(.borderedProminent).tint(Palette.fine).keyboardShortcut("s", modifiers: .command)
            }
        }.textFieldStyle(.roundedBorder).padding(20).frame(width: 634)
            .foregroundStyle(Palette.ink).background(Palette.paper)
            .onDisappear { store.hiring = nil }
    }

    private var avatarOptions: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
            GridRow {
                Text("机器人")
                HStack(spacing: 4) {
                    ForEach(EmployeeAvatar.robots, id: \.self) { index in
                        avatarButton(index)
                    }
                }
            }
            GridRow {
                Text("宝可梦")
                HStack(spacing: 4) {
                    ForEach(EmployeeAvatar.pokemon, id: \.id) { avatar in
                        avatarButton(avatar.id, name: avatar.label)
                    }
                    Button("更换工作动画…") {
                        let panel = NSOpenPanel()
                        panel.allowedContentTypes = [.gif]
                        panel.message = "选一个自己的 GIF 代替自带动画。同头像员工共用，保存员工后生效。最大 192 × 192、48 帧、512 KB。"
                        guard panel.runModal() == .OK, let url = panel.url else { return }
                        do {
                            motionDraft = try AvatarMotion.read(url)
                            error = nil
                        } catch { self.error = error.localizedDescription }
                    }
                    if let gif = motionDraft ?? AvatarMotion.forAvatar(form.avatar).data, !gif.isEmpty {
                        Button("移除") { motionDraft = Data() }
                            .help("保存后，使用此头像的员工恢复自带的工作动画")
                    }
                }
            }
        }.font(.body.weight(.medium))
            .padding(16)
    }

    private func avatarButton(_ index: Int, name: String? = nil) -> some View {
        AvatarButton(index: index, name: name, selected: form.avatar == index) {
            if form.avatar != index { motionDraft = nil }
            form.avatar = index
        }
    }
}

private struct AvatarButton: View {
    let index: Int
    var name: String?
    let selected: Bool
    let pick: () -> Void

    var body: some View {
        Button(action: pick) {
            Portrait(index: index, edge: 36)
                .padding(2)
                .background(Palette.ink.opacity(selected ? 0.10 : 0), in: RoundedRectangle(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).stroke(selected ? Palette.ink : .clear, lineWidth: 2) }
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(name ?? "机器人 \(index + 1)")
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct SecretaryEditor: View {
    @State private var model: ModelChoice?
    @State private var choosingModel = false
    @State private var choosingAvatar = false
    let store: DemoStore
    @State private var name: String
    @State private var avatar: Int
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    init(store: DemoStore) {
        self.store = store
        _model = State(initialValue: store.preferredSecretaryModel)
        _name = State(initialValue: store.workspace.secretary.title)
        _avatar = State(initialValue: store.workspace.secretary.index)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Portrait(index: avatar, edge: 60)
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("秘书设置").font(.title2.bold())
                        Button("更换头像") { choosingAvatar.toggle() }
                            .popover(isPresented: $choosingAvatar) {
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack(spacing: 4) { ForEach(EmployeeAvatar.robots, id: \.self) { button($0) } }
                                    HStack(spacing: 4) { ForEach(EmployeeAvatar.pokemon, id: \.id) { button($0.id, $0.label) } }
                                }.padding(16)
                            }
                    }
                    Text("统筹分工、查找记录、安排日程和准备会前材料。").foregroundStyle(Palette.fine)
                }
            }
            HStack {
                Text("名字").fontWeight(.medium)
                TextField("例如：秘书、小安", text: $name).onSubmit(save)
            }
            HStack {
                Text("默认模型").fontWeight(.medium)
                Button(model?.label ?? "自动选择") { choosingModel = true }
                    .popover(isPresented: $choosingModel) {
                        ModelPicker(store: store, selection: model, forBrief: true, title: "秘书默认模型") { choice in
                            model = choice
                            choosingModel = false
                        }
                    }
            }
            Text("用于自动指派和日程准备，可在输入框临时切换。直接联系员工时沿用该员工的设置。")
                .font(.callout).foregroundStyle(Palette.fine)
            if let error { Text(error).foregroundStyle(Palette.fine) }
            HStack {
                if name != Role.secretary.title || avatar != Role.secretary.index || model != nil {
                    Button("恢复默认") { name = Role.secretary.title; avatar = Role.secretary.index; model = nil }
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") { save() }.buttonStyle(SoftButton(strong: true)).keyboardShortcut(.defaultAction)
            }
        }.textFieldStyle(.roundedBorder).padding(20).frame(width: 600).foregroundStyle(Palette.ink).background(Palette.canvas)
    }

    private func button(_ index: Int, _ label: String? = nil) -> some View {
        AvatarButton(index: index, name: label, selected: avatar == index) { avatar = index; choosingAvatar = false }
    }
    private func save() {
        do {
            try store.saveSecretary(name, avatar: avatar)
            if model != store.preferredSecretaryModel { store.setSecretaryDefault(model) }
        } catch { self.error = error.localizedDescription }
    }
}

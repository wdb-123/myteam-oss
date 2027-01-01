import SwiftUI
import MyteamCore

struct PlanConfirmation: View {
    let store: AppStore
    let plan: Plan

    private func projectInfo(_ state: RoleState) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let context = try? store.context(for: state) {
                Text(verbatim: context.description).lineSpacing(2).textSelection(.enabled)
                if state.linkedSource != nil {
                    if store.showHistory, let open = store.selectedHistory, open != state.linkedSource, open != state.thread {
                        Label("当前预览是另一条对话，派单仍使用上面的关联。", systemImage: "info.circle")
                            .scaledFont(.caption).foregroundStyle(Palette.ink)
                    }
                    Text(state.needsFork ? "首次派单继承原对话，之后发送前补读新增问答。历史可能包含敏感信息。" : "发送前补读原对话已完成的文字问答，保留员工分支。反向同步需原项目启用钩子。")
                        .scaledFont(.caption)
                }
            } else if let id = state.linkedSource {
                if let path = state.directory { Text("项目工作目录：\(path)").textSelection(.enabled) }
                Text("原对话：\(id.uuidString.lowercased())").textSelection(.enabled)
                Text(store.referenceErrors[id] ?? "正在核对原对话和项目目录…")
            } else {
                Text("选择可信的本地项目文件夹。更换目录或工具会保留当前会话，换回时继续。")
            }
            if let path = state.directory { DirectoryWarning(path: path) }
        }
        .foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
        .task(id: state.linkedSource) { await store.resolveSource(state) }
    }

    var body: some View {
        if let item = plan.personal, plan.assignments.isEmpty {
            VStack(alignment: .leading, spacing: 16) {
                Label("确认个人日程", systemImage: "calendar").scaledFont(.title2.bold())
                personalPreview(item)
                HStack {
                    Button("返回修改") { store.plan = nil }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("保存到日程") { store.confirm(plan) }.keyboardShortcut(.defaultAction)
                }
            }.padding(20).frame(width: 430).background(Palette.paper)
        } else {
            assignmentConfirmation(store.plan?.id == plan.id ? (store.plan ?? plan) : plan)
        }
    }

    private func personalPreview(_ item: Todo) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let day = item.due {
                Text("\(day.formatted(.dateTime.locale(Locale(identifier: "zh_CN")).year().month().day().weekday()))  ·  \(item.timeLabel)  ·  \(item.personalKind?.rawValue ?? "待办")")
                    .fontWeight(.semibold)
                Text(verbatim: item.text).lineLimit(5).textSelection(.enabled).help(item.text)
                if store.hasConflict(item) {
                    Label("这个时间已有安排，请核对。", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
            }
            if let request = item.preparationRequest { Text(request).scaledFont(.callout) }
            Label(item.preparation.map { "日程写入本机，由 \($0.model.label) 准备材料，不转发给其他员工。" } ?? "仅保存到本机日程，不发送邀请或提醒。", systemImage: "lock")
                .scaledFont(.callout).foregroundStyle(Palette.fine)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(12).RPGFrame(Palette.page)
    }

    @ViewBuilder private func handoffControls(_ plan: Plan, blocked: Bool) -> some View {
        if let task = plan.assignments.first {
            let alternatives = Engine.allCases.filter { engine in
                engine != store.chatState(for: task)?.engine && plan.selecting(engine) != nil &&
                    store.canTakeOver(engine, task: task)
            }
            HStack {
                Text(blocked ? (alternatives.isEmpty ? "暂无可用工具，任务已保留" : "本次改用") : "换工具接手")
                    .foregroundStyle(Palette.fine)
                ForEach(alternatives, id: \.self) { engine in
                    Button(engine.displayName) {
                        if store.plan?.id == plan.id, let updated = plan.selecting(engine) {
                            store.plan = updated
                        }
                    }
                }
                Spacer()
                Button(store.checking ? "检查中…" : "重新检查") {
                    Task { await store.checkLogin(includePlans: true, force: true) }
                }.disabled(store.checking)
            }.controlSize(.small)
        }
    }

    private func assignmentConfirmation(_ plan: Plan) -> some View {
        let missingContext = plan.assignments.contains { item in
            guard let state = store.chatState(for: item) else { return true }
            return (try? store.context(for: state)) == nil
        }
        let blocked = plan.assignments.contains { store.availableEngine(for: $0) == nil }
        let prompts = store.preflightPrompts(plan)
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Portrait(role:plan.recipient ?? store.groupFilter ?? store.workspace.secretary,edge:36)
                Text((plan.recipient ?? store.groupFilter).map { plan.retryID == nil ? "确认直发给 \($0.title)" : "确认重发给 \($0.title)" } ?? (store.workspace.secretary.title + " · 确认分派")).scaledFont(.title2.bold())
            }
            if let item = plan.personal { personalPreview(item) }
            Text("以下任务会使用本机 CLI 和账号额度。请核对每位员工的权限和工作目录。")
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(plan.assignments.enumerated()), id: \.offset) { _, item in
                        let state = store.chatState(for: item) ?? RoleState()
                        VStack(alignment: .leading, spacing: 5) {
                            Text("\(item.role.title)  →  \(item.modelChoice?.label ?? state.engine.displayName) · \(store.status[state.engine] ?? "检测中") · \(state.needsFork ? "基于历史开分支" : state.thread == nil ? "新会话" : "续聊")").bold()
                            if item.modelChoice == nil, let primary = store.workspace.roles[item.role]?.engine, primary != state.engine {
                                Text("\(primary.displayName) · \(store.health(primary).label)，由备用工具 \(state.engine.displayName) 接手。")
                                    .foregroundStyle(Palette.fine)
                            }
                            Label(state.access == .workspaceWrite ? (state.engine.runsCommands ? "工作区读写 · 可修改文件、编译和测试" : "工作区读写 · 仅编辑文件，不执行命令") : "只读 · 不修改文件",
                                  systemImage: state.access == .workspaceWrite ? "pencil" : "lock")
                                .fontWeight(.semibold)
                            projectInfo(state)
                            PlanContext(store: store, role: item.role, task: item, engine: state.engine)
                            if let handoff = store.workspace.handoff(for: item.role, on: state.engine) {
                                Label("交接 \(handoff.count) 轮新进展，详情按需查阅" + (handoff.omitted > 0 ? "，另有 \(handoff.omitted) 轮较早的未带入" : ""),
                                      systemImage: "arrow.triangle.2.circlepath").scaledFont(.callout)
                            }
                            if store.workspace.lineup(for:item).count > 1 {
                                Text("失败时依次换：" + store.workspace.lineup(for:item).map(\.rawValue).joined(separator:" → ")).scaledFont(.callout)
                            }
                            Text(item.instruction).textSelection(.enabled)
                            if let files = item.attachments {
                                Text("以下附件将随消息发送给 \(item.role.title) 并明文保存在本机，请确认不含敏感资料。")
                                    .scaledFont(.callout).foregroundStyle(Palette.fine)
                                ForEach(files) { file in
                                    if file.video {
                                        ReplyMovie(source: .attachment(file, store), title: file.label, compact: true)
                                        Text(file.label).scaledFont(.caption)
                                    } else if file.image {
                                        AttachmentThumbnail(store: store, item: file)
                                        if file.motion == .gif { Text(file.label).scaledFont(.caption) }
                                    }
                                    else { Label(file.label, systemImage: "doc.text") }
                                }
                            }
                            if state.engine == .cursor && item.attachments == nil {
                                Button("用 Cursor 打开项目并复制这条任务") { store.openCursor(item) }
                                Text("仅复制，需在编辑器中粘贴发送；本次清单不会自动分派。").scaledFont(.caption)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(12).RPGFrame(Palette.page)
                    }
                }.padding(2)
            }.frame(height: 220)
            if blocked || plan.retryID != nil || (plan.assignments.count == 1 && plan.assignments.first?.modelChoice != nil) {
                handoffControls(plan, blocked: blocked)
            }
            ForEach(Array(prompts.enumerated()), id: \.offset) { _, item in
                Label(item.text, systemImage: "checklist").fontWeight(.semibold).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("返回修改") { store.plan = nil }.keyboardShortcut(.cancelAction)
                Spacer()
                if !prompts.isEmpty {
                    Button("只读继续") { store.confirm(plan) }.disabled(blocked || missingContext)
                    Button("允许并开始") { store.allowAndStart(plan) }.keyboardShortcut(.defaultAction)
                        .disabled(blocked || missingContext).buttonStyle(.borderedProminent).tint(Palette.fine)
                } else {
                Button(plan.personal == nil ? "确认发送 \(plan.assignments.count) 项" : "保存日程并分派 \(plan.assignments.count) 项") { store.confirm(plan) }
                    .disabled(blocked || missingContext).buttonStyle(.borderedProminent).tint(Palette.fine)
                }
            }
        }.padding(20).frame(width: 540).background(Palette.paper)
    }
}

/// What this member is given besides the task. Everything can be read, and single memories left out.
private struct PlanContext: View {
    let store: AppStore
    let role: Role
    let task: Assignment
    let engine: Engine
    @State private var open = false

    var body: some View {
        let all = store.workspace.visibleMemories(for: role).reversed()
        let out = store.leftOut[role.id] ?? []
        let sheet = (try? store.companyBackground(for: role, task: task, onDemand: true)) ?? ""
        let withheld = store.workspace.withheld(from: role)
        VStack(alignment: .leading, spacing: 6) {
            Button { open.toggle() } label: {
                Label("可查 \(all.filter { !out.contains($0.seq) }.count) 条岗位记忆\(sheet.isEmpty ? "" : "及相关公司资料")  \(open ? "收起" : "查看")", systemImage: "brain").scaledFont(.callout).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if open {
                ForEach(Array(all)) { memory in
                    Toggle(isOn: Binding(get: { !out.contains(memory.seq) }, set: { on in
                        store.leftOut[role.id] = on ? out.filter { $0 != memory.seq } : out + [memory.seq]
                    })) { Text("\(memory.kind.rawValue)：\(memory.text)").fixedSize(horizontal: false, vertical: true) }.scaledFont(.callout)
                }
                Text(verbatim: sheet).scaledFont(.caption).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Text("发送给 \(engine.rawValue)。\(withheld > 0 ? "其他岗位的 \(withheld) 条记录没有附带。" : "")").scaledFont(.caption).foregroundStyle(Palette.fine)
            }
        }
    }
}

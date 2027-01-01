import SwiftUI
import MyteamCore

/// One member: who, what they work with, and the last conversation. Rare actions sit in menus.
struct MemberCard: View {
    let store: AppStore
    let role: Role
    let write: () -> Void
    @State private var routine: Routine?

    var body: some View {
        let state = store.workspace.roles[role] ?? RoleState()
        VStack(alignment: .leading, spacing: 16) {
            header(state)
            if store.live { setup(state) }
            talk(state)
            footer(state)
        }.buttonStyle(SoftButton()).padding(20).frame(width: 580).foregroundStyle(Palette.ink).background(Palette.paper)
            .task(id: state.linkedSource) { await store.resolveSource(state) }
            .sheet(item: $routine) { RoutineEditor(store: store, item: $0) }
    }

    private func header(_ state: RoleState) -> some View {
        let team = store.workspace.team(of: role)
        return HStack(alignment: .top, spacing: 12) {
            Portrait(role: role, edge: 60, running: store.animating(role))
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(role.title).scaledFont(.system(size: 19, weight: .bold)).lineLimit(1).help(role.title)
                    HStack(spacing: 5) {
                        Circle().fill(state.isCached ? Palette.fine : state.current == nil ? moneyGreen : Palette.blue).frame(width: 7, height: 7)
                        Text((state.isCached ? "缓存" : state.current == nil ? "空闲" : "正在工作") + (state.pending.isEmpty ? "" : " · 排队 \(state.pending.count)")).scaledFont(.callout).foregroundStyle(Palette.fine)
                    }.fixedSize()
                }
                Text(role.responsibility).foregroundStyle(Palette.fine).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                if let lead = store.workspace.lead(of: role) { Text("上级：\(lead.title)").scaledFont(.callout).foregroundStyle(Palette.fine) }
                if !team.isEmpty {
                    let names = team.map(\.title).joined(separator: "、")
                    Text("下属：" + names).scaledFont(.callout).foregroundStyle(Palette.fine).lineLimit(2).help(names)
                }
            }
            Spacer(minLength: 8)
            Button { store.employees.expandedRole = nil } label: { Image(systemName: "xmark").scaledFont(.system(size: 13, weight: .semibold)).frame(width: 26, height: 26).contentShape(Rectangle()) }
                .buttonStyle(.plain).foregroundStyle(Palette.fine).keyboardShortcut(.cancelAction).help("关闭").accessibilityLabel("关闭")
        }
    }

    // MARK: What they work with

    private func setup(_ state: RoleState) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            line("项目") {
                if let path = state.directory {
                    Text(verbatim: (path as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle).help(path)
                } else { Text("还没有选择").foregroundStyle(alertOrange) }
            } action: {
                if state.directory == nil { Button("选择文件夹…") { store.chooseDirectory(role) } }
            }
            line("执行") {
                HStack {
                    Text(state.engine.rawValue)
                    Text(state.engine == .claude && state.access == .readOnly ? "仅聊天，不挂载项目" : state.access == .readOnly ? "只读，不改文件" : "可以修改项目里的文件").foregroundStyle(Palette.fine)
                }
            } action: {
                menu("工作设置") {
                    Button("编辑资料与权限…") { let form = store.form(for: role); store.employees.expandedRole = nil; store.employees.editing = form }
                    if let path = state.directory {
                        Button("在访达中打开项目") { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
                    }
                }
            }
            Divider()
            line("定时任务") {
                RoutineSummary(store: store, role: role, editing: $routine)
            } action: {
                Button { var item = Routine(); item.member = role.id; routine = item } label: {
                    Image(systemName: "plus.circle").scaledFont(.system(size: 15)).foregroundStyle(Palette.fine)
                }.buttonStyle(.plain).help("新增定时任务").accessibilityLabel("新增定时任务")
            }
            Divider()
            line("会话") { Text(conversation(state)) } action: {
                if state.engine.supportsLinkedHistory || state.thread != nil {
                    menu("会话管理") {
                        if state.engine.supportsLinkedHistory {
                            Button(state.thread != nil && state.linkedSource != nil ? "查看员工分支" : "查看 Codex 历史") { store.browse(role) }
                            if state.linkedSource != nil, state.thread != nil { Button("查看原对话") { store.browse(role, source: true) } }
                        }
                        if let id = state.thread { Button("复制会话编号") { copy(id) } }
                        if let id = state.linkedSource { Button("复制原对话编号") { copy(id) } }
                        Divider()
                        if state.thread != nil { Button("新建会话") { store.configure(role, state.engine, reset: true) } }
                        else if state.linkedSource != nil { Button("取消关联") { store.configure(role, state.engine, reset: true) } }
                    }
                }
            }
            notes(state)
        }.disabled(state.current != nil || state.isCached).padding(.horizontal, 14).padding(.vertical, 4)
            .overlay { RoundedRectangle(cornerRadius: 9).stroke(Palette.rule.opacity(0.45)).allowsHitTesting(false) }
            .help(state.current != nil ? "任务做完后才能修改" : state.isCached ? "调回在岗后才能修改" : "")
    }

    private func line<Value: View, Action: View>(_ name: String, @ViewBuilder value: () -> Value, @ViewBuilder action: () -> Action) -> some View {
        HStack(spacing: 12) {
            Text(name).foregroundStyle(Palette.fine).frame(width: 58, alignment: .leading)
            value().frame(maxWidth: .infinity, alignment: .leading)
            action()
        }.frame(minHeight: 44)
    }

    /// Rare actions: one quiet ⋯ per row instead of a labelled button.
    private func menu<Items: View>(_ name: String, @ViewBuilder items: () -> Items) -> some View {
        Menu(content: items) { Image(systemName: "ellipsis.circle").scaledFont(.system(size: 15)).foregroundStyle(Palette.fine) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help(name).accessibilityLabel(name)
    }

    private func conversation(_ state: RoleState) -> String {
        if state.needsFork { return "下次派活时接上原对话" }
        if state.linkedSource != nil, state.thread != nil { return "接着原对话，有自己的分支" }
        return state.thread == nil ? "还没开始" : "接着上次的聊"
    }

    private func copy(_ id: UUID) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(id.uuidString.lowercased(), forType: .string)
    }

    /// Only what needs attention or explains the link to another conversation.
    @ViewBuilder private func notes(_ state: RoleState) -> some View {
        let known = (try? store.context(for: state)) != nil
        VStack(alignment: .leading, spacing: 6) {
            if let id = state.linkedSource {
                if !known { Text(store.referenceErrors[id] ?? "正在核对原对话和项目目录…") }
                else {
                    if store.showHistory, let open = store.selectedHistory, open != id, open != state.thread { Text("当前预览是另一条对话，派单仍使用这里的关联。") }
                    Text(state.needsFork ? "首次派单继承原对话，之后发送前补读新增问答。历史可能包含敏感信息。" : "发送前会补读原对话里已完成的问答。反向同步需原项目启用钩子。")
                }
            } else if state.directory == nil { Text("选好项目文件夹后才能派活。更换项目或工具会保留当前会话，换回时继续。") }
            if let path = state.directory { DirectoryWarning(path: path) }
        }.scaledFont(.callout).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true).padding(.bottom, 8)
    }

    // MARK: Conversation

    static let recentLines = 6

    private func talk(_ state: RoleState) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("最近对话").scaledFont(.system(size: 15, weight: .bold))
                Spacer()
                if store.live {
                    menu("相关资料") {
                        Button("交付文件") { store.openBoard(.library(role)) }
                        if let directory = state.directory { Button("项目记忆") { store.openMemory(directory) } }
                        if role == store.workspace.deviceKeeper, store.has(ComputersPlugin.id) { Button("设备运维") { store.employees.expandedRole = nil; store.showDevices() } }
                    }
                } else { Button("文件") { store.selectFiles(role); store.employees.expandedRole = nil } }
                Button("全部对话") { store.openChat(role) }.buttonStyle(.link).help("在群聊里只看与 TA 的消息")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if state.history.isEmpty && state.current == nil { Text("还没有任务记录。").foregroundStyle(Palette.fine) }
                    // Only the latest exchanges, each folded: a member with hundreds of long reports
                    // laid out every table and formula here and froze the window. 全部对话 has the rest.
                    let recent = state.history.suffix(Self.recentLines)
                    if state.history.count > recent.count {
                        Button("更早的 \(state.history.count - recent.count) 条在「全部对话」") { store.openChat(role) }
                            .buttonStyle(.link).scaledFont(.caption)
                    }
                    ForEach(Array(recent.enumerated()), id: \.offset) { _, line in
                        if line.hasPrefix("收到：") { OutgoingMessage(text: String(line.dropFirst(3)), previewLimit: 300) }
                        else if line.hasPrefix("项目设置：") { Text(verbatim: line).scaledFont(.caption).foregroundStyle(Palette.fine) }
                        else { MarkdownReply(ChatReply.preview(line) ?? line, directory: state.directory) }
                    }
                    if let active = state.current { LiveSteps(task: String(active.assignment.instruction.prefix(80)), steps: store.steps[role] ?? []) }
                }.padding(14).frame(maxWidth: .infinity, minHeight: state.history.isEmpty ? 90 : 252, alignment: .topLeading)
            }.defaultScrollAnchor(.bottom).frame(height: state.history.isEmpty ? 90 : 252)
                .background(Palette.page, in: RoundedRectangle(cornerRadius: 9))
                .overlay { RoundedRectangle(cornerRadius: 9).stroke(Palette.rule.opacity(0.45)).allowsHitTesting(false) }
        }
    }

    private func footer(_ state: RoleState) -> some View {
        HStack(spacing: 8) {
            if state.current != nil {
                Button(state.pending.isEmpty ? "停止任务" : "停止任务和队列", role: .destructive) { store.cancel(role) }
            } else if !state.isCached, let task = state.retry {
                Button("填回任务") { store.retry(task) }.disabled(!store.draft.isEmpty || !store.attachments.isEmpty).help("把没做完的任务放回输入框")
            }
            Spacer()
            if state.isCached { Button("调回在岗") { store.toggleCache(role) }.buttonStyle(SoftButton(strong: true)) }
            else { Button("给\(role.shortName)派活", action: write).buttonStyle(SoftButton(strong: true)).help("回到群聊，输入框里已经 @ 好 TA") }
        }
    }
}

/// What a working member is doing right now. Folded, it shows the latest step, like Claude Code; opened, all of them.
private struct LiveSteps: View {
    let task: String
    let steps: [AgentStep]
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Button { open.toggle() } label: {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Label("正在做：\(task)", systemImage: "hourglass")
                    if !steps.isEmpty {
                        Text("\(steps.count) 步").scaledFont(.callout).foregroundStyle(Palette.fine)
                        Image(systemName: open ? "chevron.down" : "chevron.right").scaledFont(.caption).foregroundStyle(Palette.fine)
                    }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(Palette.blue).help(steps.isEmpty ? "" : open ? "收起处理过程" : "展开处理过程")
            ForEach(Array((open ? steps[...] : steps.suffix(1)).enumerated()), id: \.offset) { _, step in
                StepLabel(step: step, lines: open ? 4 : 1).padding(.leading, 22)
            }
        }
    }
}

import SwiftUI
import MyteamCore
import MyteamConversations

struct BranchPanel: View {
    let store: AppStore
    let request: BranchRequest
    @State private var role: Role?
    @State private var engine: Engine = .codex
    @State private var transcript: BranchTranscript?
    @State private var cutoff = 0
    @State private var prepared: (cutoff: Int, history: BranchHistory)?
    private var history: BranchHistory? { prepared?.cutoff == cutoff ? prepared?.history : nil }
    @State private var error: String?

    private var choice: ModelChoice {
        if let selected = store.chatModel, selected.engine == engine { return selected }
        return ModelChoice(engine: engine)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("在新分支中继续", systemImage: "arrow.triangle.branch").scaledFont(.title2.bold())
            Text(verbatim: request.title).lineLimit(2)
            HStack {
                Picker("接手员工", selection: $role) {
                    ForEach(store.active) { member in Text(member.title).tag(Optional(member)) }
                }
                Picker("工具", selection: $engine) {
                    ForEach(Engine.allCases, id: \.self) { tool in Text(tool.rawValue).tag(tool) }
                }
            }
            if let role, let seat = store.workspace.roles[role]?.chatSeat(choice) {
                Text("\(choice.label) · \(seat.access == .workspaceWrite ? "工作区读写" : "只读") · \(seat.directory ?? "未选择项目")")
                    .lineLimit(2).textSelection(.enabled)
            } else { Text("请先添加在岗员工") }
            if let error {
                Text(error).foregroundStyle(.secondary)
                Spacer()
            } else if let transcript {
                let count = transcript.localCount
                if transcript.incomplete {
                    Label("部分来源无法核实，仅使用已找到的历史。", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                } else if transcript.depth > 1 {
                    Text("已追溯至原始对话 · 共 \(transcript.depth) 层 · 继承 \(transcript.inheritedCount) 轮")
                        .scaledFont(.callout).foregroundStyle(.secondary)
                }
                HStack {
                    Stepper("当前对话截至第 \(cutoff) / \(count) 轮", value: $cutoff, in: 1...count)
                    Slider(value: Binding(get: { Double(cutoff) }, set: { cutoff = Int($0) }),
                           in: 1...Double(max(2, count)), step: 1).disabled(count < 2)
                }
                if let history {
                    BranchPreview(history: history, engine: engine).id(cutoff)
                } else { ProgressView().frame(maxHeight: .infinity) }
            } else { ProgressView("正在读取对话和分支来源…").frame(maxHeight: .infinity) }
            HStack {
                Text("发送后才交给所选工具。原会话保留，项目文件共用。")
                    .scaledFont(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("取消") { store.chat.branchRequest = nil }.keyboardShortcut(.cancelAction)
                Button("开新分支") {
                    guard let role, let history else { return }
                    store.beginBranch(request, through: cutoff, history: history, role: role, choice: choice)
                }.keyboardShortcut(.defaultAction)
                    .disabled(history == nil || role.flatMap { store.workspace.roles[$0]?.directory } == nil)
            }
        }
        .padding(22).frame(width: 680, height: 540)
        .task {
            role = store.namedRecipient ?? store.groupFilter.flatMap { store.active.contains($0) ? $0 : nil } ?? store.active.first
            engine = store.chatModel?.engine ?? role.flatMap { store.workspace.roles[$0]?.engine } ?? .codex
            do {
                let saved: BranchTranscript
                switch request.source {
                case .catalog(let entry): saved = try await store.conversations.branchTranscript(of: entry)
                case .report(let id):
                    let workspace = store.workspace
                    saved = await Task.detached(priority: .userInitiated) { BranchTranscript(local: workspace.branchTurns(through: id)) }.value
                }
                guard saved.localCount > 0 else { error = "没有可用的已保存对话，请刷新会话索引或选择一条已完成的回复。"; return }
                cutoff = saved.localCount
                transcript = saved
            } catch { self.error = error.localizedDescription }
        }
        .onChange(of: role) { old, member in
            if old != nil, let member, let state = store.workspace.roles[member] { engine = state.engine }
        }
        .task(id: cutoff) {
            guard let transcript, cutoff > 0 else { return }
            let selected = cutoff
            let prepared = await Task.detached(priority: .userInitiated) { transcript.history(through: selected) }.value
            guard !Task.isCancelled else { return }
            if let prepared { self.prepared = (cutoff, prepared) }
            else { error = "该轮内容为空，无法创建分支。" }
        }
    }
}

private struct BranchPreview: View {
    let history: BranchHistory
    let engine: Engine
    @State private var page: Int?
    private let pageSize = 12

    var body: some View {
        let count = history.all.count
        let pages = (count + pageSize - 1) / pageSize
        let from = (page ?? 0) * pageSize
        let rows = page == nil ? history.exchanges[...] : history.all[from..<min(count, from + pageSize)]
        HStack {
            Text("直接带入 \(history.exchanges.count) 轮\(history.clipped ? "节选" : "")")
            if history.clipped {
                Text(AgentClient.supportsBranchArchive(engine) ? "· 可查阅全部 \(count) 轮" : "· 工具未连接记忆接口，仅发送节选")
                Spacer()
                if let page {
                    Stepper("\(page + 1) / \(pages)", value: Binding(get: { page }, set: { self.page = $0 }), in: 0...(pages - 1))
                        .fixedSize()
                }
                Button(page == nil ? "查看全部" : "返回节选") { page = page == nil ? 0 : nil }
            }
        }.scaledFont(.callout).foregroundStyle(.secondary)
        ScrollView {
            // Measure bounded rows before anchoring. Lazy estimates can leave a blank viewport.
            VStack(alignment: .leading, spacing: 10) {
                ForEach(rows.indices, id: \.self) { i in
                    let item = rows[i]
                    if item.start == true && i != 0 {
                        Label("分支起点", systemImage: "arrow.triangle.branch").foregroundStyle(.secondary)
                    }
                    Text(verbatim: "你 · " + item.user).fontWeight(.medium)
                    Text(verbatim: item.reply)
                    Divider()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled).padding(12)
        }.defaultScrollAnchor(page == nil ? .bottom : .top).id(page)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct BranchMenu: View {
    let store: AppStore
    var body: some View {
        Menu {
            Button("从历史对话开分支…") {
                if store.branchCommand == nil {
                    store.draft += (store.draft.isEmpty ? "" : " ") + "/branch "
                }
            }
            if store.chat.activeBranch != nil { Button("退出分支") { store.leaveBranch() } }
            Divider()
            ForEach(store.workspace.chatBranches) { branch in
                let name = store.workspace.employees.first { $0.id == branch.employeeID }?.title ?? "已离岗"
                Button("\(name) · \(branch.choice.engine.rawValue) · \(branch.title)") {
                    store.resumeBranch(branch)
                }
            }
        } label: { Label("分支", systemImage: "arrow.triangle.branch") }
            .menuStyle(.borderlessButton).fixedSize().help("打开历史分支，或输入 /branch 从其他工具的对话继续")
    }
}

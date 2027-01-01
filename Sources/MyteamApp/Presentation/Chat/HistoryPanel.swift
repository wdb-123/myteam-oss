import SwiftUI
import MyteamCore

struct HistoryPanel: View {
    @Bindable var store: AppStore
    @State private var search = ""
    private struct LinkRequest {
        let role: Role
        let thread: HistoryThread
        let directory: String?
        var crossDirectory: Bool { directory != nil && directory != thread.directory }
    }
    @State private var target: LinkRequest?

    private var directory: String? {
        store.historyDirectory
    }
    private var matching: [HistoryThread] {
        store.threads.filter {
            $0.directory == directory && (search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) ||
                $0.id.uuidString.localizedCaseInsensitiveContains(search))
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "bubble.left.and.bubble.right")
                Menu {
                    ForEach(Array(Set(store.threads.map(\.directory))).sorted(), id: \.self) { path in
                        Button(path) {
                            store.historyRole = nil
                            search = ""
                            if let first = store.threads.first(where: { $0.directory == path }) {
                                Task { await store.refreshHistory(select: first.id) }
                            }
                        }
                    }
                } label: {
                    Text(directory.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "选择工作区").lineLimit(1)
                }.frame(maxWidth: 180).help(directory ?? "选择 Codex 工作区")
                Text("\(matching.count) 条").fixedSize().foregroundStyle(Palette.fine)
                Spacer(minLength: 0)
                if store.loadingHistory { ProgressView().controlSize(.small) }
                Button { Task { await store.refreshHistory() } } label: { Image(systemName: "arrow.clockwise") }
                    .help("刷新会话列表及最新消息").disabled(store.loadingHistory)
                Button("返回工作台") { store.showHistory = false }.keyboardShortcut(.cancelAction)
            }.padding(.horizontal, 10).frame(height: 39).background(Palette.tan.opacity(0.54))
            Divider()
            HStack(spacing: 0) {
                VStack(spacing: 5) {
                    TextField("搜索标题或 ID", text: $search).textFieldStyle(.roundedBorder)
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(matching) { thread in
                                Button {
                                    Task { await store.refreshHistory(select: thread.id) }
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(thread.title).lineLimit(2).multilineTextAlignment(.leading)
                                        Text(thread.updated.formatted(date: .numeric, time: .shortened))
                                            .scaledFont(.caption).foregroundStyle(Palette.fine)
                                    }.padding(7).frame(maxWidth: .infinity, alignment: .leading)
                                        .background(thread.id == store.selectedHistory ? Palette.tan : .clear, in: RoundedRectangle(cornerRadius: 5))
                                        .contentShape(Rectangle())
                                }.buttonStyle(.plain).help(thread.id.uuidString)
                            }
                        }
                    }
                }.padding(8).frame(minWidth: 144, idealWidth: 176, maxWidth: 190)
                Divider()
                VStack(spacing: 0) {
                    if let thread = store.selectedThread {
                        HStack(spacing: 4) {
                            Text(thread.id.uuidString.prefix(8)).scaledFont(.caption.monospaced()).foregroundStyle(Palette.fine)
                            Spacer(minLength: 2)
                            Menu {
                                if store.active.isEmpty { Text("请先新增在岗员工") }
                                ForEach(store.active) { role in
                                    let state = store.workspace.roles[role] ?? RoleState()
                                    let request = LinkRequest(role: role, thread: thread, directory: state.directory)
                                    let note = !state.engine.supportsLinkedHistory ? " · 仅限 Codex" : state.current != nil ? " · 运行中" :
                                        request.crossDirectory ? " · 选择项目目录…" : ""
                                    Button(role.title + note) { target = request }
                                        .disabled(!state.engine.supportsLinkedHistory || state.current != nil || !state.pending.isEmpty)
                                }
                            } label: {
                                let owner = store.active.first { role in
                                    let state = store.workspace.roles[role]
                                    return state?.linkedSource == thread.id || state?.thread == thread.id
                                }
                                Text(owner.map { "已关联 · \($0.title)" } ?? "关联到员工")
                                    .lineLimit(1).truncationMode(.middle).help(owner?.title ?? "关联到员工")
                            }.frame(maxWidth: 180, alignment: .trailing).disabled(store.loadingHistory || store.historyError != nil)
                        }.padding(.horizontal, 9).frame(height: 34)
                        Divider()
                    }
                    if let error = store.historyError {
                        Text(error).foregroundStyle(Palette.fine).padding(8)
                    }
                    ScrollViewReader { reader in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 12) {
                                if store.older != nil {
                                    Button("加载更早的消息") { Task { await store.refreshHistory(loadOlder: true) } }
                                        .disabled(store.loadingHistory)
                                }
                                ForEach(store.messages) { message in
                                    VStack(alignment: .leading, spacing: 4) {
                                        if message.user { OutgoingMessage(text: message.text) }
                                        else {
                                            Text("Codex").fontWeight(.semibold).foregroundStyle(Palette.fine)
                                            MarkdownReply(message.text, directory: directory)
                                        }
                                    }.id(message.id)
                                }
                                Color.clear.frame(height: 1).id("end")
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
                        }.onChange(of: store.messages.last?.id, initial: true) { _, value in
                            if value != nil { reader.scrollTo("end", anchor: .bottom) }
                        }
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Palette.page)
            }
        }.clipShape(CutFrame()).RPGFrame()
        .alert("关联到 \(target?.role.title ?? "")？", isPresented: Binding(get: { target != nil }, set: { if !$0 { target = nil } }), presenting: target) { request in
            Button(request.crossDirectory ? "保留员工目录" : "关联") {
                confirm(request, choice: request.crossDirectory ? .keepProject : .requireMatch)
            }
            if request.crossDirectory {
                Button("改用原对话目录") { confirm(request, choice: .useSource) }
            }
            Button("取消", role: .cancel) {}
        } message: { request in
            let paths = request.crossDirectory
                ? "原对话目录：\(request.thread.directory)\n员工目录：\(request.directory ?? "")\n两处不同，请选择实际存放源码的目录。不会搬动文件。"
                : "工作目录：\(request.thread.directory)"
            let previous = store.workspace.roles[request.role]?.linkedSource
            let change = previous.map { $0 == request.thread.id ? "" : "将替换来源 \($0.uuidString.prefix(8))，保留旧记录。\n" } ?? ""
            Text("\(request.thread.title) · \(request.thread.id.uuidString.prefix(8))\n\(paths)\n\n\(change)首次确认派单时从原对话开分支，之后每次派单前自动补读原对话已完成的文字问答，可能包含敏感信息。反向同步需原项目另行启用钩子。")
        }
    }

    private func confirm(_ request: LinkRequest, choice: Workspace.DirectoryChoice) {
        guard store.workspace.roles[request.role]?.directory == request.directory else {
            store.warning = "员工目录已变化，请重新选择。"
            return
        }
        store.link(request.thread, to: request.role, directoryChoice: choice)
    }
}

import SwiftUI
import MyteamCore

/// The window's content. The outer reader stops AppKit from measuring the whole conversation
/// several times per update just to find the smallest window size.
struct WorkbenchWindow: View {
    let store: DemoStore
    var body: some View {
        GeometryReader { area in Workbench(store: store).frame(width: area.size.width, height: area.size.height) }
    }
}

enum MyteamGuide {
    static let feedback = URL(string: "https://github.com/wdb-123/myteam-oss/issues")!
    @MainActor static func open() {
        let url = Bundle.main.url(forResource: "guide", withExtension: "html")
            ?? URL(string: "https://myteam.sale/guide.html")!
        NSWorkspace.shared.open(url)
    }
}

struct Workbench: View {
    @Bindable var store: DemoStore
    @State var inputFocused = false
    @State var voice = Dictation()
    @State var desktop = DesktopPresentation()
    @State var shown: [String: Int] = [:]
    @State var showAccount = false
    static let messagePage = 12
    static let memberPage = 6
    var body: some View {
        VStack(spacing: 0) {
            if !desktop.active {
                Scope { toolbar }
                if let error = store.savingError { Text(error).foregroundStyle(.red).textSelection(.enabled) }
                Divider().overlay(Palette.rule.opacity(0.24))
            }

            if store.live {
                ClassicDesk(store: store, compose: compose) {
                    if store.classic { groupArea } else { liveDesk }
                } pages: {
                    WorkspacePages(store: store, desktop: desktop, compose: compose) { recipientArea }
                }
                .environment(desktop)
                .overlay {
                    if let mode = store.remoteDesktop {
                        RemoteDesktopPage(store: store, mode: mode)
                    }
                }
                // Accessibility clients such as Feishu ask "what is under the pointer" on every move.
                // SwiftUI answers by walking the whole window, chat history included, on the main
                // thread, so every click in a sheet stalled. Hide the covered workbench while one is up.
                .accessibilityHidden(store.expandedRole != nil || store.plan != nil || store.routineForm != nil || store.showHistory || store.showCapabilities)
                .environment(\.openURL, OpenURLAction { url in
                    guard let code = PaperLink.identifier(url) else { return .systemAction }
                    store.openPaperLink(code)
                    return .handled
                })
                .environment(\.paperActions, PaperActions(
                    hasPDF: { code in store.papers.contains { $0.arxiv == code && $0.pdf != nil } },
                    download: { code in try await store.downloadPaperLink(code) }))
                .background {
                    // Observe navigation without rebuilding the whole window and its sheets.
                    Scope {
                        Color.clear
                            .onChange(of: store.focusSecretary) {
                                if store.personalOnly { inputFocused = true }
                            }
                            .onChange(of: store.showingChat) { _, visible in
                                if !visible { voice.stop(); inputFocused = false }
                            }
                    }
                }
            } else {
              GeometryReader { geo in
                let railWidth = min(360, max(246, geo.size.width * 0.245))
                let portraitEdge = min(92, max(56, geo.size.height * 0.117))
                HStack(spacing: 10) {
                    rail(Array(Role.allCases.prefix(6)), edge: portraitEdge).frame(width: railWidth)
                    if store.page == .studio {
                        VStack {
                            Button("返回工作台") { store.returnToChat() }.buttonStyle(SoftButton())
                            MarketingStudio(store: store, target: store.studio).id(store.studio.id)
                        }.padding(16).RPGFrame()
                    } else {
                        center.frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    rail(Array(Role.allCases.suffix(6)), edge: portraitEdge).frame(width: railWidth)
                }
                .padding(10)
              }
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(Palette.ink)
        .background(Palette.canvas)
        .ignoresSafeArea(.container, edges: desktop.active ? .all : [])
        .onDisappear { voice.stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            if voice.listening { voice.stop() }
        }
        .task(id:store.live) {
            guard store.live, !rendering, store.lastCheck == nil else { return }
            await store.checkLogin()
        }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in
            if !rendering { store.receiveNotes() }
        }
        .task { if store.showHistory { await store.refreshHistory() } }
        .sheet(item: $store.expandedRole) { role in MemberCard(store: store, role: role) { store.returnToChat(); store.direct(to: role); inputFocused = true } }
        .sheet(item: $store.plan) { plan in PlanConfirmation(store: store, plan: plan) }
        .sheet(item: $store.routineForm) { RoutineEditor(store: store, item: $0, fromChat: true) }
        .sheet(isPresented:$store.showHistory) {
            HistoryPanel(store:store).frame(minWidth:760, idealWidth:890, minHeight:480, idealHeight:590)
                .padding(12).background(Palette.canvas).foregroundStyle(Palette.ink)
        }
        .sheet(isPresented: $store.showCapabilities) { CapabilityPanel(store: store) { compose($0) }.frame(width: 720, height: 600) }
        .sheet(item: $store.branchRequest, onDismiss: { inputFocused = true }) { request in
            BranchPanel(store: store, request: request)
        }
        .sheet(item: $store.localRequest) { request in LocalProjectPanel(store: store, request: request) }
        .sheet(isPresented: $store.showSetup) { SetupPanel(store: store) }
        .sheet(item: $store.editing) { form in EmployeeEditor(store: store, form: form) }
        .sheet(isPresented: $store.editingSecretary) { SecretaryEditor(store: store) }
        .sheet(isPresented: $showAccount) { AccountPanel() }
        .alert("Myteam", isPresented: Binding(get: { store.warning != nil }, set: { if !$0 { store.warning = nil } })) {
            Button("好") { store.warning = nil }
        } message: { Text(store.warning ?? "") }
    }

    var toolbar: some View {
        HStack(spacing: 8) {
            Text("Myteam").font(.system(size: 16, weight: .semibold))
            // The tabs are offered the free width before the spacer, so they fold into a menu only when they truly do not fit.
            if store.live { WorkspaceNavigation(store: store) { voice.stop(); inputFocused = false }.layoutPriority(1) }
            Spacer(minLength: 4)
            if store.live {
                let focused = store.classicRails.focused
                MessageBell(store: store, recording: voice.active)
                AIStatusButton(store: store)
                Scope {
                    if RemoteControl.shared.enabled, case .authorization = RemoteControl.shared.status {
                        Button { showAccount = true } label: {
                            Label("恢复手机连接", systemImage: "iphone.badge.exclamationmark")
                        }.help("手机遥控正在等待钥匙串授权，点击恢复原有配对")
                    }
                }
                Menu {
                    Section("团队") {
                        Button { store.showCapabilities = true } label: { Label("岗位能力", systemImage: "wrench.and.screwdriver") }
                        Button { store.editingSecretary = true } label: { Label("秘书设置…", systemImage: "person.crop.circle") }.disabled(store.plan != nil)
                    }
                    Section("工作台") {
                        Button { store.classicRails.focused.toggle() } label: {
                            Label(focused ? "退出专注" : "专注 · 隐藏两侧栏", systemImage: focused ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        }.accessibilityIdentifier("focus-chat")
                        Button { voice.stop(); store.classic.toggle() } label: {
                            Label(store.classic ? "切换为简洁风格" : "切换为经典风格", systemImage: "rectangle.3.group")
                        }
                        Menu {
                            Button { store.browse() } label: { Label("Codex 历史对话", systemImage: "bubble.left.and.bubble.right") }
                            Button { store.backup() } label: { Label("备份团队数据…", systemImage: "externaldrive.badge.plus") }
                        } label: { Label("历史与备份", systemImage: "archivebox") }
                        Button { store.switchMode(false) } label: { Label("看看演示", systemImage: "play.circle") }
                            .disabled(store.running || voice.active)
                    }
                    Section("帮助") {
                        Button { MyteamGuide.open() } label: { Label("使用说明", systemImage: "book") }
                        Link(destination: MyteamGuide.feedback) { Label("反馈问题", systemImage: "bubble.left") }
                    }
                    Section("账号") {
                        Button { showAccount = true } label: { Label("Myteam 账号…", systemImage: "person.crop.circle.badge.checkmark") }
                    }
                } label: { Label("设置", systemImage: "gearshape") }.fixedSize().help("团队、专注、工作台风格、历史与备份、账号")
            } else {
                Label("演示模式 · 不会调用 AI", systemImage: "circle.dotted").foregroundStyle(Palette.fine)
                Button("回到我的团队") { store.switchMode(true) }.disabled(store.running || voice.active)
                    .help(store.running ? "演示任务结束后可返回" : "演示和真实项目的记录独立保存")
                Button("填入示例") { store.draft = store.example; store.demoChatExpanded = true; inputFocused = true }
                    .disabled(!store.draft.isEmpty)
                    .buttonStyle(.bordered)
            }
        }
        .padding(.horizontal, 18).frame(height: store.live ? 52 : 44)
    }

    var rendering: Bool { CommandLine.arguments.contains(where:{ $0.hasPrefix("--render-") }) }

    func rail(_ roles: [Role], edge: CGFloat) -> some View {
        VStack(spacing: 8) {
            ForEach(roles) { role in
                let state = store.workspace.roles[role] ?? RoleState()
                let running = state.current != nil
                Button { store.openChat(role) } label: {
                    HStack(spacing: 8) {
                        Portrait(role: role, edge: edge, running: store.animating(role))
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 5) {
                                Text(role.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                                Spacer(minLength: 3)
                                Circle().fill(running ? Palette.blue : Palette.fine.opacity(0.45)).frame(width: 6, height: 6)
                                Text(running ? "运行中" : "空闲").font(.system(size: 11)).foregroundStyle(running ? Palette.blue : Palette.fine).fixedSize()
                                Image(systemName: "bubble.left").font(.system(size: 11)).foregroundStyle(Palette.fine).padding(.leading, 3)
                            }
                            Text(store.live ? state.directory.map { "\(state.engine.rawValue) · \(URL(fileURLWithPath: $0).lastPathComponent)" } ?? role.responsibility : role.responsibility)
                                .font(.system(size: 13, weight: .medium)).lineLimit(1)
                            Text(store.live && state.directory == nil ? "＋ 选择项目目录" : state.preview)
                                .font(.system(size: 13)).foregroundStyle(Palette.fine).lineLimit(1)
                            if !state.pending.isEmpty { Text("排队 \(state.pending.count) 项").font(.caption) }
                        }
                    }
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .RPGFrame(running ? Palette.blue.opacity(0.08) : Palette.paper)
                    .overlay { if running { CutFrame().stroke(Palette.blue, lineWidth: 2) } }
                }
                .buttonStyle(.plain)
                .help("查看与\(role.title)的对话记录")
                .contextMenu { Button("员工卡片") { store.expandedRole = role } }
                .accessibilityIdentifier("role-\(role.rawValue)")
            }
        }
    }

    var liveDesk: some View {
        VStack(spacing: 12) {
            chatPage
            Scope { recipientArea }.disabled(!store.showingChat)
                .background(Palette.paper, in: RoundedRectangle(cornerRadius: 10))
                .overlay { RoundedRectangle(cornerRadius: 10).stroke(Palette.rule.opacity(0.75)).allowsHitTesting(false) }
        }
    }

    /// Puts prepared text in the composer, unless the user is in the middle of something.
    func compose(_ text: String) {
        guard !voice.active, store.draft.isEmpty, store.attachments.isEmpty else {
            store.warning = "请先处理输入框里的草稿、附件或听写。"
            return
        }
        store.returnToChat()
        store.filterGroup(nil)
        store.draft = text
        inputFocused = true
    }

    var chatPage: some View {
        VStack(spacing: 0) {
            groupHeader
            GeometryReader { area in Scope { conversation(height: area.size.height) }.frame(width: area.size.width, height: area.size.height) }
        }.clipShape(RoundedRectangle(cornerRadius: 10)).background(Palette.paper, in: RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).stroke(Palette.rule.opacity(0.45)).allowsHitTesting(false) }
    }

    var center: some View {
        GeometryReader { geo in
            VStack(spacing: 8) {
                fileArea.frame(height: store.demoChatExpanded ? max(240, geo.size.height * 0.47) : max(220, geo.size.height - 44))
                groupArea.frame(maxHeight: .infinity)
            }
        }
    }

    var fileArea: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "book.closed").foregroundStyle(Palette.fine)
                Text("成果预览").font(.system(size: 14, weight: .semibold))
                Spacer()
                if let file = store.selectedFile {
                    Button { store.export(file) } label: { Label("导出", systemImage: "square.and.arrow.up") }
                }
                if let current = store.currentFileRole {
                    Menu(current.title) {
                        ForEach(store.workspace.employees) { role in Button(role.title) { store.selectFiles(role) } }
                    }.frame(maxWidth: 170).accessibilityLabel("查看员工的文件")
                }
            }
            .padding(.horizontal, 12).frame(height: 39).background(Palette.tan.opacity(0.54))
            Divider().overlay(Palette.rule.opacity(0.28))
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 7) {
                    Text("文件").font(.system(size: 13, weight: .semibold)).padding(.horizontal, 6)
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 3) {
                            ForEach(store.files) { file in
                                Button { store.show(file) } label: {
                                    Label(file.filename, systemImage: "doc.text")
                                        .lineLimit(1).padding(6).frame(maxWidth: .infinity, alignment: .leading)
                                        .background(store.selectedFile?.id == file.id ? Palette.tan : .clear, in: RoundedRectangle(cornerRadius: 4))
                                }.buttonStyle(.plain).help(file.filename)
                            }
                            if store.files.isEmpty { Text("还没有产物").foregroundStyle(Palette.fine).padding(.horizontal, 6) }
                        }
                    }
                }.padding(9).frame(minWidth: 128, idealWidth: 146, maxWidth: 152)
                Divider().overlay(Palette.rule.opacity(0.2))
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if let file = store.selectedFile {
                            Label(file.title, systemImage: "list.clipboard").font(.system(size: 18, weight: .semibold))
                            Text(file.filename).font(.system(size: 11, design: .monospaced)).foregroundStyle(Palette.fine)
                            Divider()
                            if file.filename.hasSuffix(".md") { MarkdownReply(file.body, directory:store.workspace.roles[file.role]?.directory) }
                            else { Text(verbatim:file.body).textSelection(.enabled).font(.system(size:12,design:.monospaced)) }
                        } else if let current = store.currentFileRole {
                            Label("\(current.title) · 暂无回报", systemImage: "tray").font(.headline)
                            Text("完成任务后，在这里查看全文或导出 Markdown。").foregroundStyle(Palette.fine)
                            Button("打开员工窗口") { store.expandedRole = current }
                        } else {
                            Label("团队成果", systemImage: "tray").font(.headline)
                            Text("此处保留历史报告，新回复请在团队群聊中查看。").foregroundStyle(Palette.fine)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(16)
                }.id(store.selectedFile?.id).background(Palette.page)
            }
        }
        .clipShape(CutFrame()).RPGFrame()
    }
}

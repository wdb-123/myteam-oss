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

struct Workbench: View {
    @Bindable var store: DemoStore
    @State private var inputFocused = false
    @State private var voice = Dictation()
    @State private var desktop = DesktopPresentation()
    @State private var shown: [String: Int] = [:]
    private static let messagePage = 12
    private static let memberPage = 6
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
            guard store.live, !rendering else { return }
            await store.checkLogin()
            while !Task.isCancelled {
                do { try await Task.sleep(for:.seconds(300)) } catch { break }
                if NSApp.isActive { await store.checkLogin() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in
            if !rendering { store.receiveNotes() }
            if store.live, !rendering, let last = store.lastCheck, Date().timeIntervalSince(last) >= 300 {
                Task { await store.checkLogin() }
            }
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
        .alert("Myteam", isPresented: Binding(get: { store.warning != nil }, set: { if !$0 { store.warning = nil } })) {
            Button("好") { store.warning = nil }
        } message: { Text(store.warning ?? "") }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            Text("Myteam").font(.system(size: 16, weight: .semibold))
            // The tabs are offered the free width before the spacer, so they fold into a menu only when they truly do not fit.
            if store.live { WorkspaceNavigation(store: store) { voice.stop(); inputFocused = false }.layoutPriority(1) }
            Spacer(minLength: 4)
            if store.live {
                let focused = store.classicRails.focused
                Button {
                    store.classicRails.focused.toggle()
                } label: {
                    Label(focused ? "退出专注" : "专注", systemImage: focused ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                }.help("隐藏两侧栏，再次点击恢复原布局").accessibilityIdentifier("focus-chat")
                MessageBell(store: store, recording: voice.active)
                AIStatusButton(store: store)
                Menu {
                    Section("团队") {
                        Button { store.showCapabilities = true } label: { Label("岗位能力", systemImage: "wrench.and.screwdriver") }
                        Menu {
                            ForEach(store.active) { role in
                                Button(role.title) { store.expandedRole = role }
                            }
                            if !store.cached.isEmpty {
                                Section("已缓存") {
                                    ForEach(store.cached) { role in
                                        Button(role.title) { store.expandedRole = role }
                                    }
                                }
                            }
                        } label: { Label("员工卡片", systemImage: "person.text.rectangle") }
                        .disabled(store.active.isEmpty && store.cached.isEmpty)
                        Button { store.editingSecretary = true } label: { Label("秘书设置…", systemImage: "person.crop.circle") }.disabled(store.plan != nil)
                    }
                    Section("工作台") {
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
                } label: { Label("设置", systemImage: "gearshape") }.fixedSize().help("团队、工作台风格、历史与备份")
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

    private var rendering: Bool { CommandLine.arguments.contains(where:{ $0.hasPrefix("--render-") }) }

    private func rail(_ roles: [Role], edge: CGFloat) -> some View {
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

    private var liveDesk: some View {
        VStack(spacing: 12) {
            chatPage
            Scope { recipientArea }.disabled(!store.showingChat)
                .background(Palette.paper, in: RoundedRectangle(cornerRadius: 10))
                .overlay { RoundedRectangle(cornerRadius: 10).stroke(Palette.rule.opacity(0.75)).allowsHitTesting(false) }
        }
    }

    /// Puts prepared text in the composer, unless the user is in the middle of something.
    private func compose(_ text: String) {
        guard !voice.active, store.draft.isEmpty, store.attachments.isEmpty else {
            store.warning = "请先处理输入框里的草稿、附件或听写。"
            return
        }
        store.returnToChat()
        store.filterGroup(nil)
        store.draft = text
        inputFocused = true
    }

    private var chatPage: some View {
        VStack(spacing: 0) {
            groupHeader
            GeometryReader { area in Scope { conversation(height: area.size.height) }.frame(width: area.size.width, height: area.size.height) }
        }.clipShape(RoundedRectangle(cornerRadius: 10)).background(Palette.paper, in: RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).stroke(Palette.rule.opacity(0.45)).allowsHitTesting(false) }
    }

    private var center: some View {
        GeometryReader { geo in
            VStack(spacing: 8) {
                fileArea.frame(height: store.demoChatExpanded ? max(240, geo.size.height * 0.47) : max(220, geo.size.height - 44))
                groupArea.frame(maxHeight: .infinity)
            }
        }
    }

    private var fileArea: some View {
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

    private var groupHeader: some View {
        let selected = store.groupFilter
        let title = store.workspace.employees.first(where:{ $0 == selected })?.title ?? selected?.title
        let heading = HStack(spacing: 8) {
            Portrait(role: store.workspace.secretary, edge: 30)
            Text(store.live && !store.personalOnly ? "群聊" : store.workspace.secretary.title)
                .font(.system(size: 14, weight: .semibold)).lineLimit(1)
            if store.personalOnly || !store.live {
                Text(store.personalOnly ? "私人对话" : "· 团队群聊")
                    .foregroundStyle(Palette.fine).lineLimit(1)
            }
            Spacer(minLength: 0)
        }.frame(height: 36).contentShape(Rectangle())
        return HStack(spacing: 8) {
            if !store.live {
                Button { voice.stop(); store.demoChatExpanded.toggle() } label: { heading }
                    .buttonStyle(.plain)
            } else {
                heading
            }
            if store.live || store.demoChatExpanded {
            if store.personalOnly {
                Button(store.secretaryHistory ? "返回私聊" : "分派记录") {
                    store.secretaryHistory.toggle()
                }.buttonStyle(.link)
            }
            if store.live, let member = selected, !store.personalOnly {
                Button {
                    inputFocused = false
                    store.openDesktop(for: member)
                } label: {
                    Label("工作桌面", systemImage: "desktopcomputer").fixedSize()
                }.buttonStyle(.plain).foregroundStyle(Palette.blue).disabled(voice.active)
                    .accessibilityIdentifier("employee-desktop")
            }
            if store.live && !store.personalOnly {
                BranchMenu(store: store).disabled(voice.active)
            }
            Divider().frame(height:16)
            Menu {
                Picker("筛选群聊",selection:Binding(get:{ store.groupFilter },set:{ store.filterGroup($0) })) {
                    Text("团队群聊 · 全部成员").tag(nil as Role?)
                    Text("\(store.workspace.secretary.title) · \(store.live ? "私人对话" : "分派与澄清")").tag(Optional(Role.secretary))
                    Divider()
                    ForEach(store.active) { role in Text(role.title).tag(Optional(role)) }
                    if !store.cached.isEmpty {
                        Divider()
                        ForEach(store.cached) { role in Text("\(role.title) · 已缓存").tag(Optional(role)) }
                    }
                }.pickerStyle(.inline)
            } label: {
                Label(title ?? "全部成员",systemImage:"line.3.horizontal.decrease.circle")
                    .lineLimit(1).truncationMode(.middle)
            }.frame(width:145).help("选成员直接续聊；选全部成员由\(store.workspace.secretary.title)自动指派").disabled(voice.active)
            if selected != nil {
                Button("群聊") { store.openChat(nil) }
                    .buttonStyle(.plain).foregroundStyle(Palette.fine).help("回到全部成员，恢复自动指派").accessibilityLabel("返回团队群聊").disabled(voice.active)
            }
            }
            if !store.live {
                Button { voice.stop(); store.demoChatExpanded.toggle() } label: {
                    Image(systemName: store.demoChatExpanded ? "chevron.down" : "chevron.up").frame(width: 28, height: 28).contentShape(Rectangle())
                }.buttonStyle(.plain).help(store.demoChatExpanded ? "收起群聊" : "展开群聊")
                    .accessibilityLabel(store.demoChatExpanded ? "收起群聊" : "展开群聊").accessibilityIdentifier("toggle-chat")
            }
        }.padding(.horizontal,12).frame(height:36).background(Palette.tan.opacity(0.54))
    }

    private var groupArea: some View {
        VStack(spacing:0) {
            groupHeader

            if store.live || store.demoChatExpanded {
                GeometryReader { area in Scope { conversation(height: area.size.height) }.frame(width: area.size.width, height: area.size.height) }
                Divider().overlay(Palette.rule.opacity(0.24))
                Scope { recipientArea }.disabled(store.live && !store.showingChat)
            }
        }
        .clipShape(CutFrame()).RPGFrame()
    }

    /// Profiles to approve, right under the reply that brought them.
    private func waitingCards(_ events: [GroupEvent]) -> [UUID: [Decision]] {
        var result: [UUID: [Decision]] = [:]
        for decision in store.workspace.openDecisions {
            guard let notice = HireRequest(question: decision.question)?.notice ?? CapabilityRequest(question: decision.question)?.notice else { continue }
            let event = events.last { if case let .report(role, text, _) = $0.kind { role.id == decision.employeeID && text.contains(notice) } else { false } }
            if let event { result[event.id, default: []].append(decision) }
        }
        return result
    }

    private func conversation(height: CGFloat) -> some View {
                let direct = store.personalOnly && !store.secretaryHistory
                let all = direct ? [] : store.activeBranch.map { store.workspace.branchEvents($0.id) }
                    ?? store.workspace.groupEvents(for: store.groupFilter)
                let entries = direct ? store.secretaryEntries : []
                let key = direct ? "secretary-private" : store.conversationKey
                let page = max(shown[key] ?? 0, store.groupFilter == nil ? Self.messagePage : Self.memberPage)
                let target = store.unreadTarget
                let events = ChatHistory.throughTarget(all, target: target, limit: page)
                let turns = ChatHistory.throughTarget(entries, target: target, limit: page)
                let visible = Array(ChatHistory.page(events, limit: page))
                let privatePage = turns.suffix(page)
                let cards = waitingCards(visible)
                let assigned = visible.last { if case .dispatch = $0.kind { $0.automatic != true } else { false } }?.id
                return ScrollViewReader { reader in
                    ScrollView {
                        // Not lazy: estimated heights of long replies made SwiftUI re-layout forever.
                        VStack(alignment: .leading, spacing: 10) {
                            if events.count > visible.count {
                                Button("显示更早的消息（还有 \(events.count - visible.count) 条）") {
                                    let first = visible.first?.id
                                    shown[key] = visible.count + Self.messagePage
                                    Task { if let first { reader.scrollTo(first, anchor: .top) } }
                                }.buttonStyle(.link).frame(maxWidth: .infinity)
                            }
                            if direct {
                                if turns.count > page {
                                    Button("显示更早的消息（还有 \(turns.count - page) 条）") {
                                        let first = privatePage.first?.id
                                        shown[key] = page + Self.messagePage
                                        Task { if let first { reader.scrollTo(first, anchor: .top) } }
                                    }.buttonStyle(.link).frame(maxWidth: .infinity)
                                }
                                if entries.isEmpty && store.secretaryHint == nil {
                                    chatRow(store.workspace.secretary.title, role: store.workspace.secretary,
                                            message: "直接发消息给我就好。可以聊问题，也可以把安排和要准备的事一起说。")
                                }
                                ForEach(privatePage) { entry in
                                    VStack(alignment: .leading, spacing: 10) { secretaryRow(entry, height: height) }.id(entry.id)
                                }
                                if let hint = store.secretaryHint {
                                    chatRow(store.workspace.secretary.title, role: store.workspace.secretary, message: hint)
                                        .id("secretary-hint")
                                }
                            } else if visible.isEmpty, let last = store.pendingHistory?.exchanges.last {
                                Text("分支起点").font(.headline)
                                Text(verbatim: last.user).fontWeight(.medium).textSelection(.enabled)
                                ChatReply(source: last.reply, directory: nil).equatable()
                            } else if visible.isEmpty && store.groupFilter != nil {
                                HStack {
                                    Text("这位成员还没有群聊记录。").foregroundStyle(Palette.fine)
                                    Button("查看全部") { store.filterGroup(nil) }.buttonStyle(.link)
                                }
                            } else if visible.isEmpty {
                                Text(store.live ? "直接说需求，或 @秘书 查记录、拆任务。连续 @ 多人一起做，分开 @ 则各做各的任务。" : "直接说需求，秘书会展示分派结果。也可以 @ 指定员工。")
                                    .foregroundStyle(Palette.fine).padding(.vertical, 8)
                                if !store.live {
                                    Button("试试：\(store.example)") { store.draft = store.example; inputFocused = true }
                                        .buttonStyle(.plain).foregroundStyle(Palette.ink).disabled(!store.draft.isEmpty)
                                }
                            }
                            ForEach(ChatHistory.rows(visible)) { row in VStack(alignment: .leading, spacing: 8) {
                                eventRow(row, latest: row.id == assigned)
                                ForEach(cards[row.id] ?? []) { item in
                                    Group {
                                        if let hire = HireRequest(question: item.question) { HireCard(store: store, decision: item, hire: hire) }
                                        else if let skill = CapabilityRequest(question: item.question) { SkillCard(store: store, decision: item, skill: skill) }
                                    }.frame(maxWidth: 560).padding(.leading, 36).disabled(store.live && !store.showingChat)
                                }
                            }
                            .overlay { UnreadMarker(store: store, id: row.id, height: height) }
                            .id(row.id) }
                            if events.count < all.count || turns.count < entries.count {
                                Button("返回最新消息") { store.unreadTarget = nil }
                                    .buttonStyle(.link).frame(maxWidth: .infinity)
                            }
                            if !direct, store.groupFilter == nil, store.activeBranch == nil, let turn = store.groupSecretaryTurn {
                                HStack {
                                    Portrait(role: store.workspace.secretary, edge: 28)
                                    if store.secretaryQueue.first == turn.id {
                                        Text("秘书正在回复…")
                                        Button("停止") { store.secretaryJob?.cancel() }.buttonStyle(.link)
                                    } else { Text("秘书排队中") }
                                }.foregroundStyle(Palette.fine).id("group-secretary")
                                if store.secretaryQueue.first == turn.id {
                                    Scope { ProgressStream(steps: store.runCoordinator.secretarySteps) }.padding(.leading, 36)
                                }
                            }
                            if !direct, let question = store.searching {
                                OutgoingMessage(text: question)
                                HStack(spacing: 8) {
                                    Portrait(role: store.workspace.secretary, edge: 28)
                                    ProgressView().controlSize(.small)
                                    Text("\(store.workspace.secretary.title)正在查找所有对话…").foregroundStyle(Palette.fine)
                                }.id("searching")
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
                        .onGeometryChange(for: Int?.self) { proxy in
                            ChatHistory.nextLimit(shown: visible.count, total: events.count,
                                                          height: proxy.size.height, viewport: height)
                        } action: { limit in
                            guard let limit, key == store.conversationKey, limit > (shown[key] ?? 0) else { return }
                            shown[key] = limit
                        }
                    }
                    .defaultScrollAnchor(.bottom)
                    .onChange(of: [key, (privatePage.last?.id ?? visible.last?.id)?.uuidString ?? ""], initial: true) {
                        if target == nil, let last = privatePage.last?.id ?? visible.last?.id {
                            reader.scrollTo(last, anchor: .bottom)
                        }
                    }
                    .onChange(of: target, initial: true) { _, id in
                        guard let id else { return }
                        reader.scrollTo(id, anchor: .top)
                        // Only older pages need a persistent anchor. Keep following new
                        // replies when the jump was inside the current page.
                        if events.count == all.count && turns.count == entries.count {
                            store.unreadTarget = nil
                        }
                    }
                    .onChange(of: store.secretaryQueue) {
                        if target == nil, let id = privatePage.last?.id { reader.scrollTo(id, anchor: .bottom) }
                    }
                    .onChange(of: store.secretaryHint) {
                        if direct && store.secretaryHint != nil { reader.scrollTo("secretary-hint", anchor: .bottom) }
                    }
                    .onChange(of: store.groupSecretaryTurn?.id) { _, id in if id != nil { reader.scrollTo("group-secretary", anchor: .bottom) } }
                    .onChange(of: store.searching) { _, value in if value != nil { reader.scrollTo("searching", anchor: .bottom) } }
                }.frame(maxHeight: .infinity)
    }

    @ViewBuilder private var recipientArea: some View {
                if let recipient = store.groupFilter, !store.personalOnly, !store.active.contains(recipient) {
                    HStack {
                        if recipient == .secretary {
                            Text("这里只显示秘书记录。")
                        } else {
                            Text("\(recipient.title) 已缓存，暂不能发送。")
                            Button("调回在岗") { store.toggleCache(recipient) }
                        }
                        Spacer()
                        Button("全部成员 · 自动指派") { store.filterGroup(nil) }
                    }.padding(12)
                } else {
                    groupComposer
                }
    }

    /// One box: the message on top, who gets it and the tools below. The plain look already frames it.
    @ViewBuilder private var groupComposer: some View {
        if store.live && !store.classic { messageBox } else {
            messageBox.background(Palette.page, in: RoundedRectangle(cornerRadius: 10))
                .overlay { RoundedRectangle(cornerRadius: 10).stroke(Palette.rule.opacity(0.55)).allowsHitTesting(false) }
                .padding(9)
        }
    }

    private var messageBox: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let branch = store.activeBranch {
                HStack {
                    Label(branch.title, systemImage: "arrow.triangle.branch").lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("退出分支") { store.leaveBranch(); inputFocused = true }.buttonStyle(.link)
                }.font(.callout).padding(.horizontal, 10).padding(.top, 6)
            }
            if !store.attachments.isEmpty { AttachmentStrip(store:store).padding(.top, 6) }
            if !store.draftReferences.isEmpty { ConversationReferenceStrip(store: store).padding(.top, 6) }
            if voice.active {
                Text(voice.partial.isEmpty ? "正在准备听写或聆听… 点停止填入草稿" : voice.partial)
                    .lineLimit(2).foregroundStyle(Palette.fine).padding(.horizontal, 14).padding(.top, 8)
            }
            ZStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 2) {
                    Composer(store:store, text:store.draft, focus:$inputFocused, enabled:!voice.active && (!store.live || store.showingChat))
                        .frame(maxWidth:.infinity)
                        .overlay(alignment:.topLeading) {
                            if store.draft.isEmpty {
                                Text(store.personalOnly ? (store.prepareAgenda ? "直接发消息给秘书" : "只记日程，例如明天下午三点和客户开会") : store.groupFilter.map { "直接发送给 \($0.title)" } ?? (store.live ? "交给秘书分工、记日程，或 @ 指定员工" : "输入示例任务"))
                                    .font(.system(size: 14)).foregroundStyle(Palette.fine.opacity(0.8)).lineLimit(1)
                                    .padding(.horizontal, 9).padding(.vertical, 7).allowsHitTesting(false)
                            }
                        }
                        .help("回车发送，Shift + 回车换行").disabled(voice.active).padding(.horizontal, 5).padding(.top, 4)
                    HStack(spacing: 8) {
                        recipientMenu.disabled(store.activeBranch != nil)
                        if store.personalOnly && !store.prepareAgenda {
                            Button("仅记日程 · 返回对话") { store.prepareAgenda = true; inputFocused = true }
                        } else if let branch = store.activeBranch {
                            Text(branch.choice.label).lineLimit(1)
                        } else { modelMenu }
                        // The hint can be empty; the stack still keeps the tools on the right.
                        ZStack(alignment: .leading) { Color.clear; recipientHint }
                            .font(.callout).foregroundStyle(Palette.fine).controlSize(.small).lineLimit(1)
                        if store.live { tools }
                        if let job = store.routingJob {
                            Button("停止分派") { job.cancel() }
                        } else if store.active.isEmpty && store.cached.isEmpty && !store.personalOnly && store.draft.isEmpty {
                            Button("新增员工") { store.editing = EmployeeForm() }
                        } else {
                            Button("发送", action: store.send).buttonStyle(.borderedProminent).tint(Palette.fine)
                                .disabled(voice.active || store.conflictingMention != nil || (store.attachments.isEmpty && store.draftReferences.isEmpty && unfinished) ||
                                    (store.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && store.groupFilter == nil))
                        }
                    }.frame(height: 30).padding(.horizontal, 10).padding(.bottom, 8)
                }
                // The command surface belongs to the whole composer, not to
                // NSTextView. This prevents the NSScrollView from clipping
                // project/session rows and lets the surface cover chat above.
                commandPanel
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 5)
                    .padding(.bottom, 70)
                    .zIndex(20)
            }
        }
    }

    @ViewBuilder private var commandPanel: some View {
        if !store.slashCommandCandidates.isEmpty {
            SlashCommandMenu(store: store, commands: store.slashCommandCandidates) { command in
                store.completeSlashCommand(command)
                inputFocused = true
            }
        } else if let query = store.findCommandQuery {
            FindProjectPicker(store: store, query: query) { entry in
                store.selectFindSession(entry)
                inputFocused = true
            }
        }
    }

    private var tools: some View {
        HStack(spacing: 2) {
            Menu {
                Button { store.chooseFiles(); inputFocused = true } label: { Label("添加文件或图片…", systemImage: "paperclip") }
                    .disabled(store.personalOnly && !store.prepareAgenda)
                if store.personalOnly {
                    Button("引用 Agent 会话…") {
                        store.draft += " /find "
                        inputFocused = true
                    }.disabled(!store.prepareAgenda)
                    Divider()
                    Toggle("仅本机记日程（不调用模型）", isOn: Binding(get: { !store.prepareAgenda }, set: { store.prepareAgenda = !$0 }))
                } else {
                    Button { store.lookUp(store.draft); inputFocused = true } label: { Label("用草稿查找对话和记录", systemImage: "magnifyingglass") }
                        .disabled(store.searching != nil || store.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } label: { Image(systemName: "plus.circle").font(.system(size: 15)) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 30, height: 28)
                .accessibilityLabel("添加文件或查找").help("添加文件或查找对话").disabled(voice.active)
            tool(voice.active ? "stop.circle.fill" : "mic", voice.active ? "停止听写" : "听写") { voice.toggle(store) }
                .foregroundStyle(voice.active ? Color.red : Palette.ink).help(voice.active ? "停止并填入草稿" : "普通话听写 · 本机识别")
        }
    }

    private func tool(_ symbol: String, _ name: String, action: @escaping () -> Void) -> some View {
        Button { action(); inputFocused = true } label: {
            Image(systemName: symbol).font(.system(size: 15)).frame(width: 30, height: 28).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(name)
    }

    /// The member the draft names after an @, if the name is complete.
    private var named: Role? { store.namedRecipient }

    /// Nothing written yet beyond the name.
    private var unfinished: Bool {
        let text = store.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if let named { return text.dropFirst().dropFirst(named.title.count).allSatisfy { $0.isWhitespace || ":：,，".contains($0) } }
        return text.isEmpty
    }

    private var recipientMenu: some View {
        let recipient = store.groupFilter ?? named
        return HStack(spacing: 5) {
            Portrait(role: store.personalOnly ? store.workspace.secretary : recipient ?? store.workspace.secretary, edge: 24)
            Menu {
                Button("团队群聊 · 自动指派") { store.direct(to: nil); inputFocused = true }
                if store.live {
                    Button("@秘书 · 群聊") { store.mention(store.workspace.secretary); inputFocused = true }
                    Button("秘书 · 私聊") { store.openChat(.secretary); inputFocused = true }
                }
                Divider()
                ForEach(store.active) { role in Button("@\(role.title)") { store.returnToChat(); store.mention(role); inputFocused = true } }
            } label: {
                Text(store.personalOnly ? store.workspace.secretary.title : recipient?.title ?? "自动指派")
                    .lineLimit(1).truncationMode(.middle)
            }.menuStyle(.borderlessButton).frame(maxWidth: 110)
        }.help("选择谁来做；自动指派由\(store.workspace.secretary.title)分派").disabled(voice.active)
    }

    @ViewBuilder private var modelMenu: some View {
        if store.live {
            ModelMenu(store: store) { inputFocused = true }.disabled(voice.active || store.plan != nil)
        }
    }

    @ViewBuilder private var recipientHint: some View {
        let text = store.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let multiple = SecretaryRouter.mentionStarts(in: text).count > 1
        if store.activeBranch != nil {
            Text(store.pendingHistory == nil ? "继续当前分支" : "发送后新建独立会话")
        } else if let request = store.secretaryRequest(text) {
            switch request {
            case .show: Label("查看本机日程", systemImage: "calendar")
            case .record(let item, let work):
                Label(work != nil ? "日程与派活 · 分别列出" : store.wantsPreparation(item) ? "\(item.timeLabel) · 交给 \(store.secretaryModel.engine.rawValue) 准备" : "\(item.timeLabel) · 仅本机", systemImage: "calendar")
            case .clarify: Label("请补充或核对日程", systemImage: "calendar")
            }
        } else if store.personalOnly {
            let allowed = store.business.level(.talks, for: Role.secretary.duty) != .none
            Label(store.prepareAgenda ? (allowed ? "按需查会话" : "会话查阅已关闭") : "仅保存在本机", systemImage: "lock")
        } else if let name = store.conflictingMention {
            Button("草稿指定了 @\(name) · 返回群聊") { store.filterGroup(nil); inputFocused = true }
                .buttonStyle(.link).help("保留草稿并返回全部成员，按 @ 指定发送")
        } else if store.requestsTeamPlan(text) {
            Label(store.routingJob == nil ? "秘书拆分任务 · 确认后派发" : "秘书正在拟定分工…", systemImage: "person.3")
        } else if store.groupSecretaryQuestion(text) != nil {
            Label("秘书在群聊回复 · 按需查会话", systemImage: "person.3")
        } else if !multiple, store.projectGoal(text) != nil {
            Label("预览项目分工，确认后由产品牵头", systemImage: "flag")
        } else if let member = store.groupFilter, let state = store.workspace.roles[member]?.chatSeat(store.chatModel) {
            HStack(spacing:6) {
                if store.live {
                    if let source = state.linkedSource, let branch = state.thread {
                        Button(store.syncStatus[member] ?? "发送时同步") { store.browse(member,source:true) }
                            .buttonStyle(.link)
                            .help("查看原对话。每次发送前补读已完成的文字问答，再续聊员工分支。")
                            .task(id:branch) { await store.checkSync(member) }
                            .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in
                                if store.groupFilter == member, state.linkedSource == source {
                                    Task { await store.checkSync(member) }
                                }
                            }
                    } else {
                        Text(state.current != nil ? "排队" : state.thread != nil ? "续聊" : state.needsFork ? "继承历史" : store.chatModel != nil ? "接续对话" : "首次对话")
                            .help(state.thread?.uuidString ?? "使用该成员自己的会话")
                    }
                    Text(store.chatModel == nil ? "\(state.engine.rawValue) · \(state.access.label)" : state.access.label).font(.caption)
                }
            }
        } else if !text.isEmpty {
            let token = store.pendingMention
            let query = token.map { String(store.draft[$0].dropFirst()) } ?? ""
            let showSecretary = store.live && !multiple && store.workspace.secretary.callNames.contains { $0.hasPrefix(query) }
            let choices = token == nil ? [] : store.active.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }
            if token != nil && (!choices.isEmpty || showSecretary) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        if showSecretary { Button("@秘书 · \(store.workspace.secretary.title)") { store.mention(store.workspace.secretary); inputFocused = true } }
                        ForEach(choices) { role in
                            Button("@\(role.title)") { store.returnToChat(); store.mention(role); inputFocused = true }
                        }
                    }
                }
            } else if named != nil && unfinished {
                Text(store.attachments.isEmpty ? "接着写要做的事" : "附件已加，可以再写一句要求")
            } else if !multiple, let form = store.routineForm(text) {
                Label("设成定时任务：\(form.rhythm) \(form.time)，发送后确认", systemImage: "clock")
            } else if !multiple, store.isLookup(text) {
                HStack(spacing: 8) {
                    Label("查找所有对话和记录，不派活", systemImage: "magnifyingglass")
                    Button("改为派活") { let words = store.draft; store.draft = ""; store.reconsider(words); inputFocused = true }
                }
            } else {
                HStack(spacing: 8) {
                    switch store.workspace.preview(text, attachments: store.attachments, choice: store.chatModel) {
                    case .ready(let tasks):
                        let names = tasks.map(\.role.title).joined(separator: "、")
                        let asked = multiple ? nil : store.answered(text).flatMap { store.onCard($0) ? nil : $0 }
                        if let asked { Text("→ 回答\(asked.employee)的问题").fontWeight(.medium).foregroundStyle(Palette.blue).lineLimit(1).help(asked.question) }
                        else if named == nil || tasks.count > 1 { Text("→ \(names)").fontWeight(.medium).foregroundStyle(Palette.ink).help(names) }
                        if store.live, asked == nil {
                            if tasks.count > 1 && store.canSendDirectly(tasks) {
                                Text("分别派发").font(.caption)
                            } else if store.canSendDirectly(tasks), let task = tasks.first, let state = store.chatState(for: task) {
                                Text(store.chatModel == nil ? "\(state.engine.rawValue) · \(state.access.label)" : state.access.label).font(.caption).help(state.directory ?? "")
                            } else {
                                Text("发送前确认").font(.caption)
                            }
                        }
                    case .recall(let cached):
                        Text("\(cached.title) 在缓存区")
                        Button("调回在岗") { store.toggleCache(cached); inputFocused = true }
                    case .clarify(let reason):
                        if store.routingJob != nil {
                            Text("秘书正在推荐负责人…")
                        } else if let choice = store.chatModel, store.attachments.isEmpty, store.draftReferences.isEmpty,
                                  !store.workspace.routingCandidates(for: text).isEmpty {
                            Text("交给 \(choice.engine.rawValue) 推荐负责人，确认后派发")
                                .help("只发送本条需求和候选员工的姓名、职责")
                        } else {
                            Text(reason).help(reason)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func secretaryRow(_ entry: SecretaryEntry, height: CGFloat) -> some View {
        let role = store.workspace.secretary
        switch entry {
        case .appointment(let item):
            OutgoingMessage(text: item.text, sentAt: item.created)
            chatRow(role.title, role: role, privateReply: true, message: item.preparation?.result ?? "已记录 \(item.agendaLabel) · \(item.text)")
            Button(store.preparationStatus(item) + " · 查看日程") { store.openBoard(.preparation(item.id)) }
                .buttonStyle(.link).padding(.leading, 36)
        case .turn(let turn):
            OutgoingMessage(text: turn.message, sentAt: turn.created, attachments: sentFiles(turn.attachments ?? []))
            if let refs = turn.references {
                Text("引用 · " + refs.map(\.title).joined(separator: "、")).font(.caption).foregroundStyle(Palette.fine)
            }
            if store.secretaryQueue.contains(turn.id) {
                HStack {
                    Portrait(role: role, edge: 28)
                    ProgressView().controlSize(.small)
                    if store.secretaryQueue.first == turn.id {
                        Text("\(role.title)正在回复…")
                        Button("停止") { store.secretaryJob?.cancel() }.buttonStyle(.link)
                    } else { Text("排队中") }
                }.foregroundStyle(Palette.fine)
                if store.secretaryQueue.first == turn.id {
                    Scope { ProgressStream(steps: store.runCoordinator.secretarySteps) }.padding(.leading, 36)
                }
            } else if let response = turn.response.result {
                chatRow(role.title, role: role, privateReply: true, message: response)
                    .overlay { UnreadMarker(store: store, id: turn.id, height: height) }
                secretaryActivity(turn.activity)
                if let handoff = turn.handoff, let member = store.active.first(where: { $0.id == handoff.employeeID }) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: handoff.instruction).textSelection(.enabled)
                        Button("为\(member.title)起草消息") {
                            store.openChat(member)
                            store.draft = handoff.instruction
                            inputFocused = true
                        }
                        .buttonStyle(.link)
                        .disabled(!store.draft.isEmpty || !store.attachments.isEmpty || !store.draftReferences.isEmpty || store.plan != nil)
                    }.padding(.leading, 36)
                }
                if let day = turn.agendaDay {
                    let items = store.todos.filter { $0.done == nil && $0.isDue(on: day) }.sorted(by: Todo.earlier)
                    let lines = items.map { $0.timeLabel + "  " + $0.text }
                    Text(verbatim: Routine.day(day) + "\n" + (lines.isEmpty ? "没有安排" : lines.joined(separator: "\n")))
                        .textSelection(.enabled).padding(.leading, 36)
                }
                if let item = turn.proposal {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(item.agendaLabel + "（本机时间）", systemImage: "calendar").fontWeight(.semibold)
                        if let original = turn.sourceTime { Text(original).foregroundStyle(Palette.fine) }
                        Text(verbatim: item.text)
                        if store.hasConflict(item) { Text("这个时段已有安排").foregroundStyle(.orange) }
                        HStack {
                            Button("保存到日程") { store.resolveAppointment(turn, save: true) }.buttonStyle(SoftButton(strong: true))
                            Button("忽略") { store.resolveAppointment(turn, save: false) }.buttonStyle(.link)
                        }
                    }.padding(.leading, 36)
                } else if let id = turn.saved, let item = store.todos.first(where: { $0.id == id }) {
                    Button("已记录 · " + item.agendaLabel) { store.openBoard(.preparation(id)) }
                        .buttonStyle(.link).padding(.leading, 36)
                }
            } else {
                chatRow(role.title, role: role, privateReply: true, message: turn.response.failure ?? "上次回复中断了。")
                    .overlay { UnreadMarker(store: store, id: turn.id, height: height) }
                Button("重试") { store.retrySecretary(turn) }.buttonStyle(.link).padding(.leading, 36)
            }
        }
    }

    @ViewBuilder private func secretaryActivity(_ activity: [String]?) -> some View {
        if let steps = activity, let first = steps.first {
            DisclosureGroup("执行过程 · " + first) {
                ForEach(Array(steps.enumerated()), id: \.offset) { _, step in
                    StepLabel(step: AgentStep(.say, step), lines: 3)
                }
            }.font(.callout).foregroundStyle(Palette.fine).padding(.leading, 36)
        }
    }

    @ViewBuilder private func eventRow(_ row: ChatHistory.Row, latest: Bool) -> some View {
        let event = row.event
        switch event.kind {
        case let .user(message):
            OutgoingMessage(text: message, sentAt: event.sentAt, attachments: sentFiles(row.files))
        case let .clarify(message) where event.hits != nil:
            chatRow("\(store.workspace.secretary.title) · 查找结果", role: store.workspace.secretary, message: message)
            VStack(alignment: .leading, spacing: 7) {
                FoundList(hits: event.hits ?? []) { store.quote($0); inputFocused = true }
                if let question = store.workspace.question(before: event) {
                    Button("这不是查找，改为派活") { store.reconsider(question); inputFocused = true }.buttonStyle(.link)
                }
            }.padding(.leading, 36)
        case let .clarify(message) where event.automatic == true:
            chatRow("\(store.workspace.secretary.title) · 定时任务", role: store.workspace.secretary, message: message)
        case let .clarify(message):
            chatRow("\(store.workspace.secretary.title) · 待确认", role: store.workspace.secretary, message: message)
            if store.live, message.contains("请选一位"), event.id == store.workspace.events.last?.id, let question = store.workspace.question(before: event) {
                let likely = Array(store.active.filter { message.contains($0.title) }.prefix(2))
                let others = store.active.filter { !likely.contains($0) }
                HStack(spacing: 8) {
                    ForEach(likely) { role in
                        Button("派给\(role.shortName)") { store.choose(question, for: role) }.buttonStyle(SoftButton(strong: true)).lineLimit(1)
                    }
                    if !others.isEmpty {
                        Menu { ForEach(others) { role in Button(role.title) { store.choose(question, for: role) } } }
                            label: { Text(likely.isEmpty ? "派给…" : "其他人") }.menuStyle(.button).buttonStyle(SoftButton()).fixedSize()
                    }
                }.padding(.leading, 36)
            }
        case let .dispatch(assignments):
            if assignments.count == 1, let task = assignments.first, !row.files.isEmpty || task.references != nil {
                VStack(alignment: .trailing, spacing: 8) { sentAttachments(task, files: row.files) }
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            ForEach(Array(assignments.enumerated()), id: \.offset) { index, task in
                AssignmentLine(store: store, event: event, index: index, task: task,
                               multiple: assignments.count > 1, latest: latest)
                    .padding(.leading, 36)
                if assignments.count > 1 { sentAttachments(task, files: task.attachments ?? []) }
            }
        case let .report(role, message, _) where role == .secretary:
            chatRow(role.title, role: role, privateReply: true, message: message)
            secretaryActivity(event.secretaryActivity)
        case let .report(role, message, nil) where ChatHistory.isStatusOnly(message):
            Label("\(role.title) · \(message)", systemImage: "stop.circle")
                .font(.callout).foregroundStyle(Palette.fine).padding(.leading, 36)
        case let .report(role, message, file):
            let report = file?.fullReply(for: message) ?? message
            chatRow(role.title, role: role, message: report, file: file?.isLegacyRunReport == true ? nil : file, run: event.run)
            if let run = event.run, store.live {
                if let item = store.projects.first(where: { $0.reviewID == run && $0.needsCloseout }) {
                    Button { store.showProject(item.id) } label: {
                        Label(item.reviewStatus + " · 查看阶段结论", systemImage: "flag")
                    }.buttonStyle(.link).padding(.leading, 36)
                } else if let item = store.projects.first(where: { $0.sourceRun == run || $0.phase?.source == run ||
                    $0.steps.contains { $0.run == run } || $0.priorReviews?.contains { $0.run == run } == true ||
                    (role.duty == "产品" && report.contains("优先级") && store.phasePlan($0)?.source == run) }) {
                    Button { store.showProject(item.id) } label: {
                        Label("查看项目分工 · " + item.stage.rawValue, systemImage: "person.3")
                    }.buttonStyle(.link).padding(.leading, 36)
                } else if let goal = store.projectBrief(for: run, role: role, reply: report) {
                    Button { store.prepareProject(goal, owner: role, source: run) } label: {
                        Label("转为团队项目", systemImage: "person.3")
                    }.buttonStyle(SoftButton()).padding(.leading, 36).help("先核对项目说明与参与成员，确认后再派单")
                }
            }
        }
    }

    @ViewBuilder private func sentAttachments(_ assignment: Assignment, files: [ChatAttachment]) -> some View {
        ForEach(assignment.references ?? []) { reference in
            Button { _ = store.addReference(reference); inputFocused = true } label: {
                Label(reference.title, systemImage: "bubble.left.and.bubble.right").foregroundStyle(Palette.blue)
            }.buttonStyle(.link).help("重新引用此对话").disabled(store.draftReferences.contains(where: { $0.id == reference.id }))
        }
        sentFiles(files)
    }

    private func sentFiles(_ files: [ChatAttachment]) -> OutgoingAttachments? {
        guard !files.isEmpty else { return nil }
        return OutgoingAttachments(files: files, store: store) { inputFocused = true }
    }

    private func chatRow(_ sender: String, role: Role, privateReply: Bool = false, message: String, file: Artifact? = nil, run: UUID? = nil) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Portrait(role: role, edge: 28)
            VStack(alignment: .leading, spacing: 5) {
                Text(sender).fontWeight(.semibold)
                VStack(alignment: .leading, spacing: 5) {
                    replyContent(role: role, privateReply: privateReply, message: message, run: run)
                    if let file {
                        Button { store.show(file) } label: { Label(file.filename, systemImage: "doc") }
                            .buttonStyle(.link).tint(Palette.fine)
                    }
                }
                .frame(maxWidth: role == .secretary && !privateReply ? nil : .infinity, alignment: .leading)
                .padding(.vertical, 5)
            }
        }
    }

    @ViewBuilder private func replyContent(role: Role, privateReply: Bool, message: String, run: UUID?) -> some View {
        if role == .secretary && !privateReply {
            Text(verbatim: message).textSelection(.enabled)
        } else {
            let reportRun = store.live && run != nil && store.reportEntries.contains(where: { $0.id == run && $0.isReport }) ? run : nil
            ChatReply(source: message, directory: privateReply ? nil : store.workspace.roles[role]?.directory,
                      reportRun: reportRun, branchRun: store.live && !privateReply ? run : nil,
                      openReport: reportRun.map { id in { store.openBoard(.run(id)) } },
                      openBranch: run.map { id in {
                          store.branchRequest = BranchRequest(source: .report(id), title: role.title + " · " + String(message.prefix(40)), prefill: store.draft)
                      } }).equatable()
        }
    }
}

/// A public search can return dozens of findings; the chat shows the first few.
private struct FoundList: View {
    let hits: [SearchHit]
    let quote: (SearchHit) -> Void
    @State private var all = false
    var body: some View {
        ForEach(all ? hits : Array(hits.prefix(5))) { hit in FoundRow(hit: hit) { quote(hit) } }
        if hits.count > 5 { Button(all ? "收起" : "显示全部 \(hits.count) 条") { all.toggle() }.buttonStyle(.link) }
    }
}

/// One finding, opened in place so the user never has to leave the chat.
private struct FoundRow: View {
    let hit: SearchHit
    let quote: () -> Void
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(hit.source).fontWeight(.semibold)
                Text(hit.title).foregroundStyle(Palette.fine).lineLimit(1)
                Spacer()
                if let date = hit.date { Text(date.formatted(Date.FormatStyle(locale: Locale(identifier: "zh_CN")).year().month().day())).font(.caption).foregroundStyle(Palette.fine).fixedSize() }
            }
            Text(verbatim: hit.text).lineLimit(open ? nil : 3).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                if hit.text.count > 90 || hit.text.contains("\n") { Button(open ? "收起" : "展开") { open.toggle() }.buttonStyle(.link) }
                if let link = hit.link.flatMap(URL.init(string:)), link.scheme == "https" { Link("原文", destination: link).help(link.absoluteString) }
                Button("带进下一个任务") { quote() }.buttonStyle(.link).help("把这段内容引用到输入框，由你选择发给谁")
            }
        }.padding(10).frame(maxWidth: .infinity, alignment: .leading).background(Palette.page, in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).stroke(Palette.rule.opacity(0.35)).allowsHitTesting(false) }
    }
}

struct DirectoryWarning: View {
    let path: String
    @State private var warning: String?

    var body: some View {
        VStack(alignment: .leading) {
            if let warning {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(Palette.ink)
            }
        }.task(id: path) {
            let directory = path
            let message = await Task.detached(priority: .utility) { ProjectContext.directoryWarning(directory) }.value
            if !Task.isCancelled { warning = message }
        }
    }
}

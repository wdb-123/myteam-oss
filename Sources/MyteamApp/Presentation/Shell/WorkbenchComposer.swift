import SwiftUI
import MyteamCore

// Recipient picker, message box, tools and hints under the conversation.
extension Workbench {
    @ViewBuilder var recipientArea: some View {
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

    /// One box: the message on top, who gets it and the tools below. It lines up with the messages above.
    var groupComposer: some View {
        messageBox.background(Palette.page, in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).stroke(Palette.rule.opacity(0.55)).allowsHitTesting(false) }
            .frame(maxWidth: store.live ? Self.columnWidth : .infinity)
            .padding(.horizontal, 12).padding(.top, 6).padding(.bottom, 12)
            .frame(maxWidth: .infinity)
    }

    private var groupHint: String {
        guard store.live else { return "输入示例任务" }
        let team = store.workspace
        if team.employees.count == 1, team.employees.first?.duty == "HR", team.events.isEmpty {
            return "试试说「帮我组建一个机器人研发团队」"
        }
        return "交给秘书分工、记日程，或 @ 指定员工"
    }

    var messageBox: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let branch = store.activeBranch {
                HStack {
                    Label(branch.title, systemImage: "arrow.triangle.branch").lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("退出分支") { store.leaveBranch(); inputFocused = true }.buttonStyle(.link)
                }.scaledFont(.callout).padding(.horizontal, 10).padding(.top, 6)
            }
            if !store.attachments.isEmpty { AttachmentStrip(store:store).padding(.top, 6) }
            if !store.draftReferences.isEmpty { ConversationReferenceStrip(store: store).padding(.top, 6) }
            if voice.active {
                Text(voice.partial.isEmpty ? "正在准备听写或聆听… 点停止填入草稿" : voice.partial)
                    .lineLimit(2).foregroundStyle(Palette.fine).padding(.horizontal, 14).padding(.top, 8)
            }
            ZStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 2) {
                    Composer(store:store, text:store.draft, focus:$inputFocused, enabled:!voice.active && store.remoteDesktop == nil && (!store.live || store.showingChat))
                        .frame(maxWidth:.infinity)
                        .overlay(alignment:.topLeading) {
                            if store.draft.isEmpty {
                                Text(store.personalOnly ? (store.prepareAgenda ? "直接发消息给秘书" : "只记日程，例如明天下午三点和客户开会") : store.groupFilter.map { "直接发送给 \($0.title)" } ?? groupHint)
                                    .scaledFont(.system(size: 14)).foregroundStyle(Palette.fine.opacity(0.8)).lineLimit(1)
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
                            .scaledFont(.callout).foregroundStyle(Palette.fine).controlSize(.small).lineLimit(1)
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

    @ViewBuilder var commandPanel: some View {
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

    var tools: some View {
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
                    BranchMenu(store: store)
                }
            } label: { Image(systemName: "plus.circle").scaledFont(.system(size: 15)) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 30, height: 28)
                .accessibilityLabel("添加文件或开分支").help("添加文件，或打开历史分支").disabled(voice.active)
            tool(voice.active ? "stop.circle.fill" : "mic", voice.active ? "停止听写" : "听写") { voice.toggle(store) }
                .foregroundStyle(voice.active ? Color.red : Palette.ink).help(voice.active ? "停止并填入草稿" : "普通话听写 · 本机识别")
        }
    }

    func tool(_ symbol: String, _ name: String, action: @escaping () -> Void) -> some View {
        Button { action(); inputFocused = true } label: {
            Image(systemName: symbol).scaledFont(.system(size: 15)).frame(width: 30, height: 28).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(name)
    }

    /// The member the draft names after an @, if the name is complete.
    var named: Role? { store.namedRecipient }

    /// Nothing written yet beyond the name.
    var unfinished: Bool {
        let text = store.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if let named { return text.dropFirst().dropFirst(named.title.count).allSatisfy { $0.isWhitespace || ":：,，".contains($0) } }
        return text.isEmpty
    }

    var recipientMenu: some View {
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

    @ViewBuilder var modelMenu: some View {
        if store.live {
            ModelMenu(store: store) { inputFocused = true }.disabled(voice.active || store.plan != nil)
        }
    }

    @ViewBuilder var recipientHint: some View {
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
                    Text(store.chatModel == nil ? "\(state.engine.rawValue) · \(state.access.label)" : state.access.label).scaledFont(.caption)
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
                                Text("分别派发").scaledFont(.caption)
                            } else if store.canSendDirectly(tasks), let task = tasks.first, let state = store.chatState(for: task) {
                                Text(store.chatModel == nil ? "\(state.engine.rawValue) · \(state.access.label)" : state.access.label).scaledFont(.caption).help(state.directory ?? "")
                            } else {
                                Text("发送前确认").scaledFont(.caption)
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

}

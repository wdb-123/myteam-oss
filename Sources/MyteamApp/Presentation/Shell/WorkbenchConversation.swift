import SwiftUI
import MyteamCore

// The group chat header and the scrolling conversation.
extension Workbench {
    var groupHeader: some View {
        let selected = store.groupFilter
        let title = store.workspace.employees.first(where:{ $0 == selected })?.title ?? selected?.title
        let heading = HStack(spacing: 8) {
            Portrait(role: store.live && !store.personalOnly ? selected ?? store.workspace.secretary : store.workspace.secretary, edge: 30)
            Text(store.live && !store.personalOnly ? title ?? "群聊" : store.workspace.secretary.title)
                .scaledFont(.system(size: 14, weight: .semibold)).lineLimit(1)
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
            if store.live, let member = selected, !store.personalOnly, store.has(ComputersPlugin.id) {
                Button {
                    inputFocused = false
                    store.openDesktop(for: member)
                } label: {
                    Label("工作桌面", systemImage: "desktopcomputer").fixedSize()
                }.buttonStyle(.plain).foregroundStyle(Palette.blue).disabled(voice.active)
                    .accessibilityIdentifier("employee-desktop")
            }
            // The live team picks a member in the rail or the composer.
            if !store.live {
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
            }
            if !store.live {
                Button { voice.stop(); store.demoChatExpanded.toggle() } label: {
                    Image(systemName: store.demoChatExpanded ? "chevron.down" : "chevron.up").frame(width: 28, height: 28).contentShape(Rectangle())
                }.buttonStyle(.plain).help(store.demoChatExpanded ? "收起群聊" : "展开群聊")
                    .accessibilityLabel(store.demoChatExpanded ? "收起群聊" : "展开群聊").accessibilityIdentifier("toggle-chat")
            }
        }.padding(.horizontal,12).frame(height: store.live ? 44 : 36).background(store.live ? .clear : Palette.tan.opacity(0.54))
    }

    var groupArea: some View {
        VStack(spacing:0) {
            groupHeader

            if store.live || store.demoChatExpanded {
                GeometryReader { area in Scope { conversation(height: area.size.height) }.frame(width: area.size.width, height: area.size.height) }
                if !store.live { Divider().overlay(Palette.rule.opacity(0.24)) }
                Scope { recipientArea }.disabled(store.live && !store.showingChat)
            }
        }
        .clipShape(CutFrame()).RPGFrame()
    }

    /// Questions and approvals, right under the reply that brought them.
    func waitingCards(_ events: [GroupEvent]) -> [UUID: [Decision]] {
        guard store.live else { return [:] }
        var result: [UUID: [Decision]] = [:]
        for decision in store.workspace.openDecisions {
            if let event = Workspace.asking(decision, in: events) { result[event.id, default: []].append(decision) }
        }
        return result
    }

    func conversation(height: CGFloat) -> some View {
                let direct = store.personalOnly && !store.secretaryHistory
                let all = direct ? [] : store.activeBranch.map { store.workspace.branchEvents($0.id) }
                    ?? store.workspace.groupEvents(for: store.groupFilter)
                let entries = direct ? store.secretaryEntries : []
                let key = direct ? "secretary-private" : store.conversationKey
                // Start with a viewport of recent rows. nextLimit fills taller windows
                // and short messages automatically; explicit history still loads 12 at a time.
                let target = store.unreadTarget
                let initial: Int
                if store.groupFilter != nil {
                    initial = Self.memberPage
                } else if target == nil, case let .report(_, text, file) = all.last?.kind,
                          (file?.fullReply(for: text) ?? text).utf8.count > 4096 {
                    // A long reply typically fills the viewport on its own. Lay out the
                    // latest turn first, including the request and its dispatch.
                    initial = 3
                } else {
                    initial = min(Self.messagePage, max(8, Int(height / 100)))
                }
                let page = max(shown[key] ?? 0, initial)
                let events = ChatHistory.throughTarget(all, target: target, limit: page)
                let turns = ChatHistory.throughTarget(entries, target: target, limit: page)
                let visible = Array(ChatHistory.page(events, limit: page))
                let privatePage = turns.suffix(page)
                let cards = waitingCards(visible)
                let assigned = visible.last { if case .dispatch = $0.kind { $0.automatic != true } else { false } }?.id
                let rows = ChatHistory.rows(visible)
                // Only the newest reply (and an unread one jumped to) opens in full; older long replies fold.
                let newestReply = visible.last { if case .report = $0.kind { true } else { false } }?.id
                let dividers = ChatHistory.dayDividers(rows.map { store.chatDate($0.event) })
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
                                Text("分支起点").scaledFont(.headline)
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
                            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in VStack(alignment: .leading, spacing: 8) {
                                if let day = dividers[index] { DayDivider(title: day) }
                                eventRow(row, latest: row.id == assigned,
                                         expandReply: row.id == newestReply || row.id == target)
                                ForEach(cards[row.id] ?? []) { item in
                                    Scope { ChatDecision(store: store, decision: item, asked: row.id == newestReply) }
                                        .frame(maxWidth: 560).padding(.leading, 36).padding(.bottom, 12).disabled(store.live && !store.showingChat)
                                        .id(item.id)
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
                        }.frame(maxWidth: store.live ? Self.columnWidth : .infinity, alignment: .leading).padding(12)
                        .frame(maxWidth: .infinity)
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
                    .onChange(of: [target, store.classicRails.askTarget], initial: true) { old, new in
                        if let ask = new[1] {
                            store.classicRails.askTarget = nil
                            reader.scrollTo(ask, anchor: .center)
                        } else if let id = new[0], old == new || old[0] != id {
                            reader.scrollTo(id, anchor: .top)
                        } else { return }
                        // Only older pages need a persistent anchor. Keep following new
                        // replies when the jump was inside the current page.
                        if events.count == all.count && turns.count == entries.count {
                            store.unreadTarget = nil
                        }
                    }
                    .onChange(of: store.workspace.openDecisions.map(\.id)) { old, new in
                        // Answered or skipped an older question: follow the conversation again.
                        if store.unreadTarget != nil, !Set(old).isSubset(of: new) { store.unreadTarget = nil }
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
}

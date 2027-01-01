import SwiftUI
import MyteamCore

/// The user's conversations in all three tools, filed by project and subject.
struct SessionBoard: View {
    let store: AppStore
    @State private var field: TeamResource.Field?
    @State private var engine: Engine?
    @State private var onlyChosen = false
    @State private var query = ""
    @State private var hits: [String: Int]?
    @State private var opened: Set<String> = []
    @State private var reading: CatalogEntry?
    @State private var editingGuide: CatalogEntry?
    @State private var naming: CatalogEntry?
    @State private var name = ""
    @State private var sharing = false
    @State private var shareStatus = ""
    /// The variable only serves picture checks.
    private let example = ProcessInfo.processInfo.environment["MYTEAM_TALK"]

    private struct Group: Identifiable { let id, title: String, filed: Bool, items: [CatalogEntry], latest: Date }

    private var shown: [CatalogEntry] {
        let words = query.lowercased()
        return store.catalog.filter { item in
            (field.map(item.session.fields.contains) ?? true) && (engine.map { $0 == item.session.engine } ?? true) && (!onlyChosen || item.chosen) &&
            (words.isEmpty || hits?[item.id] != nil || item.session.title.lowercased().contains(words) || store.business.guide(for: item.session).lowercased().contains(words) || (item.filed ?? item.session.place).lowercased().contains(words))
        }
    }

    private func groups(_ items: [CatalogEntry]) -> [Group] {
        Dictionary(grouping: items) { item in item.filed.map { "p:" + $0 } ?? "f:" + (item.session.remote ? "远程 · " : "") + item.session.place }
            .map { Group(id: $0.key, title: String($0.key.dropFirst(2)), filed: $0.key.hasPrefix("p:"), items: $0.value, latest: $0.value[0].session.changed) }
            // The catalogue comes newest first, so each group already is. Whatever was worked on last is on top.
            .sorted { ($1.latest, $0.title) < ($0.latest, $1.title) }
    }

    var body: some View {
        let all = store.catalog, items = shown, groups = groups(items)
        let names = Set(all.compactMap(\.filed)).sorted()
        // Looking for something: show what was found, not where it might be.
        let open = !query.isEmpty || onlyChosen
        VStack(alignment: .leading, spacing: 10) {
            toolbar(all)
            status(all, matches: items.count)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if items.isEmpty {
                        Text(all.isEmpty ? (store.catalogBusy ? "正在读取三个软件的会话…" : "尚未发现本机可读取的会话。运行中会自动检查。") : "没有符合条件的会话。")
                            .foregroundStyle(Palette.fine).frame(maxWidth: .infinity).padding(.top, 50)
                    }
                    ForEach(groups) { group in
                        let expanded = open || opened.contains(group.id)
                        Scope { header(group, expanded) }
                        if expanded {
                            ForEach(group.items) { item in
                                Scope { row(item, names) }
                            }
                        }
                    }
                }.padding(2)
            }
        }
        .onAppear { if let example { query = example } }
        .sheet(item: $reading) { SavedTalk(entry: $0, guide: store.business.guide(for: $0.session), turns: store.savedTurns(of: $0), query: query) }
        .sheet(item: $editingGuide) { GuideEditor(store: store, entry: $0) }
        .alert("归到项目", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("项目名称", text: $name)
            Button("取消", role: .cancel) {}
            Button("确定") {
                let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
                if let naming, !clean.isEmpty { store.setProject(clean, of: naming) }
            }
        }
    }

    /// Navigation should only pause the search and refresh, without regrouping every session.
    private var searchField: some View {
        let active = store.activePage == .memory && store.infoTab == "resources"
        return TextField("搜索会话说明、项目和原文", text: $query).textFieldStyle(.roundedBorder).frame(minWidth: 120).disabled(!active)
            // Show the in-memory catalog immediately. Refreshes and edits publish their own snapshots.
            .task(id: active) { if active { await store.refreshCatalogForDisplay() } }
            .task(id: active ? query : nil) {
                guard active else { return }
                hits = nil
                let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !words.isEmpty else { return }
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                let found = await store.searchTalks(words)
                if !Task.isCancelled { hits = found }
            }
    }

    private func shareChosen() {
        let selected = store.catalog.filter { $0.chosen && store.business.excludedSessions?.contains($0.id) != true }
        guard !selected.isEmpty else { return }
        sharing = true; shareStatus = "正在按会话读取新内容，原文不会发送给 AI…"
        let packages = selected.map { item in
            let turns = store.savedTurns(of: item)
            // Use the actual session folder as the stable project key. A
            // human project label is only a display alias and may differ from
            // a member's local or remote checkout path.
            let project = item.session.folder.isEmpty ? (item.project ?? item.guess ?? "未记录项目") : item.session.folder
            let owner = item.owner.flatMap { id in store.workspace.employees.first { $0.id == id } }
                ?? store.workspace.suggestedOwner(for: item.session)
            return (item, turns, project, owner?.duty ?? "研发", owner?.id)
        }
        Task { @MainActor in
            let resources = await Task.detached(priority: .utility) {
                var found: [TeamResource] = []
                for (item, turns, project, duty, ownerID) in packages {
                    let timeline = turns.enumerated().map { index, turn in
                        TimelineEntry(id: index + 1, date: turn.date, member: nil, engine: item.session.engine,
                                      user: turn.user, reply: turn.reply)
                    }
                    var extracted = TeamResource.extract(timeline, project: project, duty: duty)
                    // A user-selected session is an explicit grant. Keep it
                    // separate from normal project/department visibility so a
                    // remote checkout and local checkout can still share it.
                    for index in extracted.indices {
                        extracted[index].sessionID = item.id
                        extracted[index].leadID = ownerID
                    }
                    found += extracted
                }
                return found
            }.value
            shareStatus = resources.isEmpty ? "没有可共享的脱敏主题摘要。" : store.shareResources(resources)
            sharing = false
        }
    }

    private func toolbar(_ all: [CatalogEntry]) -> some View {
        let selectedCount = all.count { $0.chosen && store.business.excludedSessions?.contains($0.id) != true }
        return HStack(spacing: 10) {
            Scope { searchField }
            Menu {
                kinds(all)
                Picker("软件", selection: $engine) {
                    Text("全部软件").tag(Engine?.none)
                    ForEach(Engine.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                }.pickerStyle(.menu)
                Divider()
                Toggle("只看已选", isOn: $onlyChosen)
                if field != nil || engine != nil || onlyChosen {
                    Button("清除筛选") { field = nil; engine = nil; onlyChosen = false }
                }
            } label: {
                Label("筛选", systemImage: field != nil || engine != nil || onlyChosen
                      ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
            }.fixedSize()
            if store.catalogBusy { ProgressView().controlSize(.small) }
            else {
                Button { Task { await store.keepConversations() } } label: {
                    Label("检查更新", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
                }.buttonStyle(.borderless).help("检查更新").disabled(!store.live)
            }
            if selectedCount > 0 || sharing {
                Button(sharing ? "正在整理…" : "整理为共享记忆 (\(selectedCount))") { shareChosen() }
                    .buttonStyle(SoftButton(strong: true)).disabled(sharing || store.catalogBusy || !store.live || selectedCount == 0)
                    .help("仅提取已选会话的脱敏主题摘要，不会把原文发给 AI。")
            }
        }
    }

    private func status(_ all: [CatalogEntry], matches: Int) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            let filters = [field?.rawValue, engine?.rawValue, onlyChosen ? "只看已选" : nil].compactMap { $0 }
            Text("已保存 \(all.count) 个会话、\(all.reduce(0) { $0 + $1.kept }) 轮问答" +
                 (filters.isEmpty && query.isEmpty ? "" : " · " + (filters + ["\(matches) 个匹配"]).joined(separator: " · ")))
            if store.live && store.usesLocalFile {
                let counts = Engine.allCases.map { engine in
                    engine.rawValue + " " + String(all.count { $0.session.engine == engine })
                }
                let checked = store.conversations.catalogChecked?.formatted(date: .omitted, time: .standard)
                Text(counts.joined(separator: " · ") + (checked.map { "  ·  最近检查 " + $0 } ?? "  ·  自动同步"))
                    .foregroundStyle(Palette.fine).monospacedDigit()
            }
            if store.catalogBusy { Text(store.catalogProgress.map { "已读 \($0.done) / \($0.total) 个有新内容的会话，读取完成前数量不完整" } ?? "正在检查新内容").foregroundStyle(store.catalogProgress == nil ? Palette.fine : Palette.blue).monospacedDigit() }
            if !store.catalogUnread.isEmpty {
                Text("\(store.catalogUnread.map(\.rawValue).sorted().joined(separator: "、")) 这次没读到，已保存的不受影响").foregroundStyle(alertOrange)
            }
            if store.catalogMissing > 0 { Text("Codex 里还有 \(store.catalogMissing) 个会话没读到").foregroundStyle(alertOrange).help("Codex 的清单里有，但找不到或读不完原文。下次检查会再试。") }
            if !shareStatus.isEmpty { Text(shareStatus).foregroundStyle(Palette.blue) }
        }.scaledFont(.callout).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
    }

    private func kinds(_ all: [CatalogEntry]) -> some View {
        let counts = all.reduce(into: [TeamResource.Field: Int]()) { counts, entry in
            for kind in entry.session.fields { counts[kind, default: 0] += 1 }
        }
        return Picker("类别", selection: $field) {
            Text("全部类别").tag(TeamResource.Field?.none)
            ForEach(TeamResource.Field.allCases, id: \.self) { kind in
                Text("\(kind.rawValue) \(counts[kind, default: 0])").tag(Optional(kind))
            }
        }
        .pickerStyle(.menu)
    }

    private func header(_ group: Group, _ open: Bool) -> some View {
        let counts = group.items.reduce(into: [TeamResource.Field: Int]()) { $0[$1.session.fields[0], default: 0] += 1 }
        let parts = TeamResource.Field.allCases.map { ($0, counts[$0, default: 0]) }.filter { $0.1 > 0 }
        // Conversations that look like they hold a password are left to a deliberate click.
        let safe = group.items.filter { !$0.session.secret }
        let full = !safe.isEmpty && safe.allSatisfy(\.chosen)
        return HStack(spacing: 8) {
            Button { if open { opened.remove(group.id) } else { opened.insert(group.id) } } label: {
                HStack(spacing: 6) {
                    Image(systemName: open ? "chevron.down" : "chevron.right").scaledFont(.caption).frame(width: 12)
                    Image(systemName: group.filed ? "shippingbox" : "folder")
                    Text(group.title).fontWeight(.semibold)
                    Text("\(group.items.count)").foregroundStyle(Palette.fine)
                    Text((group.filed ? "" : "未归到项目 · ") + parts.map { "\($0.0.rawValue) \($0.1)" }.joined(separator: " · ")).scaledFont(.caption).foregroundStyle(Palette.fine).lineLimit(1)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("\(group.title)，\(group.items.count) 个会话，\(open ? "收起" : "展开")")
            Spacer()
            Text(recent(group.latest)).scaledFont(.caption).foregroundStyle(Palette.fine).help("最近一次对话")
            Button(full ? "取消全选" : "全选") { store.choose(full ? group.items : safe, !full) }.buttonStyle(.link).disabled(safe.isEmpty)
                .help("疑似含密码的会话不会被全选，需要单独勾选")
        }.padding(.top, 6)
    }

    private func row(_ item: CatalogEntry, _ names: [String]) -> some View {
        let excluded = store.business.excludedSessions?.contains(item.id) == true
        let suggested = store.workspace.suggestedOwner(for: item.session)
        let owner = item.owner.flatMap { id in store.workspace.employees.first { $0.id == id } } ?? suggested
        return HStack(alignment: .top, spacing: 10) {
            Toggle("选中", isOn: Binding(get: { item.chosen }, set: { store.choose([item], $0) })).labelsHidden().toggleStyle(.checkbox).accessibilityLabel("选中 \(item.session.title)")
            VStack(alignment: .leading, spacing: 4) {
                Button { reading = item } label: { Text(item.session.title).lineLimit(1).contentShape(Rectangle()) }.buttonStyle(.plain)
                    .help(store.business.guide(for: item.session))
                Text(verbatim: store.business.guide(for: item.session)).lineLimit(2).scaledFont(.callout).foregroundStyle(Palette.fine)
                Text(excluded ? "已停用自动检索" : !item.session.eligibleForDiscovery ? "仅手动查阅" :
                     item.session.needsTechnicalAccess ? (item.owner == nil ? "技术部可查 · 密码隐藏" : "仅限技术部负责人本人 · 密码隐藏") :
                     (item.owner == nil ? "全局 · 按岗位权限查阅" : "仅限获准的负责人"))
                    .scaledFont(.caption).foregroundStyle(Palette.fine)
                HStack(spacing: 8) {
                    Text(item.session.engine.rawValue)
                    Text(item.session.fields.prefix(2).map(\.rawValue).joined(separator: "、"))
                    Text("\(item.kept) 轮")
                    Text(recent(item.session.changed))
                    if item.session.remote { Text("远程服务器") }
                    if let count = hits?[item.id] { Text("原文 \(count) 处符合").foregroundStyle(Palette.blue) }
                    if item.session.secret { Text("疑似含密码").foregroundStyle(alertOrange).help("密码和密钥在保存时已隐去。整理前请看一眼还有没有别的敏感内容。") }
                }.scaledFont(.caption).foregroundStyle(Palette.fine).lineLimit(1)
            }
            Spacer(minLength: 8)
            let ownerTitle = owner.map { $0.shortName + (item.owner == nil ? "（建议）" : "") } ?? "未分配"
            Text(ownerTitle).scaledFont(.caption).foregroundStyle(Palette.fine).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: 104, alignment: .trailing).help(ownerTitle)
            Menu {
                Button("编辑会话说明…") { editingGuide = item }.disabled(!store.canEditTeam)
                Button(excluded ? "恢复自动检索" : "停用自动检索") {
                    store.edit { $0.excludeSession(item.id, excluded: !excluded) }
                }.disabled(!store.canEditTeam)

                Button("看原文") { reading = item }
                Menu("分配负责人") {
                    if item.owner != nil { Button("恢复建议：\(suggested?.title ?? "未分配")") { store.setOwner(nil, of: item) }; Divider() }
                    ForEach(store.active) { role in Button(role.title) { store.setOwner(role.id, of: item) } }
                }
                Menu("归到项目") {
                    ForEach(names, id: \.self) { project in Button(project) { store.setProject(project, of: item) } }
                    Divider()
                    Button("新项目…") { name = ""; naming = item }
                    if item.project != nil { Button("恢复自动归类") { store.setProject(nil, of: item) } }
                }
            } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("会话操作，分配负责人或归到项目").help("查看原文、分配负责人或归到项目")
        }.padding(.horizontal, 10).padding(.vertical, 7).frame(maxWidth: .infinity, alignment: .leading).RPGFrame(Palette.page).padding(.leading, 18)
    }
}

/// "今天 14:03" for what is fresh, the date for the rest.
private func recent(_ date: Date) -> String {
    let calendar = Calendar.current, time = date.formatted(date: .omitted, time: .shortened)
    if calendar.isDateInToday(date) { return "今天 " + time }
    if calendar.isDateInYesterday(date) { return "昨天 " + time }
    return date.formatted(.dateTime.year().month().day())
}

struct SavedTalk: View {
    let entry: CatalogEntry
    let guide: String
    let turns: [SavedTurn]
    let query: String
    @Environment(\.dismiss) private var dismiss
    @State private var limit = 20
    @State private var onlyHits = true
    @State private var newest = true

    var body: some View {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        let found = words.isEmpty ? [] : turns.filter { turn in words.allSatisfy { turn.user.lowercased().contains($0) || turn.reply.lowercased().contains($0) } }
        let picked = onlyHits && !found.isEmpty ? found : turns, list = newest ? picked.reversed() : picked
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.session.title).scaledFont(.headline).lineLimit(2)
                    Text(verbatim: guide).scaledFont(.callout).lineLimit(3).textSelection(.enabled)
                    Text("\(entry.session.engine.rawValue) · \(entry.session.folder.isEmpty ? "未知文件夹" : entry.session.folder)").scaledFont(.caption).foregroundStyle(Palette.fine).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                if !found.isEmpty { Toggle("只看符合的 \(found.count) 处", isOn: $onlyHits) }
                Picker("顺序", selection: $newest) { Text("最新在前").tag(true); Text("最早在前").tag(false) }.labelsHidden().fixedSize()
                Button("关闭") { dismiss() }.buttonStyle(SoftButton()).keyboardShortcut(.cancelAction)
            }
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(Array(list.prefix(limit)), id: \.key) { turn in
                        VStack(alignment: .leading, spacing: 6) {
                            OutgoingMessage(text: turn.user, sentAt: turn.date, previewLimit: 4_000)
                            if turn.reply.isEmpty { Text("没有回答").foregroundStyle(Palette.fine) }
                            else { Text(entry.session.engine.rawValue).fontWeight(.semibold); MarkdownReply(turn.reply).equatable() }
                        }.textSelection(.enabled).padding(.bottom, 4)
                    }
                    if list.count > limit { Button("显示更多（还有 \(list.count - limit) 轮）") { limit += 20 }.buttonStyle(.link).frame(maxWidth: .infinity) }
                }.padding(2)
            }
        }.padding(18).frame(width: 720, height: 620).foregroundStyle(Palette.ink).background(Palette.canvas)
    }
}

private struct GuideEditor: View {
    let store: AppStore
    let entry: CatalogEntry
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var warning = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("编辑会话说明").scaledFont(.title2.bold())
            Text(entry.session.title).lineLimit(2)
            Text("写明讨论的问题、已核实的结论或证据位置。仅供有权限的员工检索，清空后恢复自动说明。")
                .scaledFont(.callout).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
            TextField("例如，询价导出异常已复测，验收依据见第 18 轮", text: $text, axis: .vertical)
                .lineLimit(3...6).textFieldStyle(.roundedBorder)
            if !warning.isEmpty { Text(warning).foregroundStyle(.red) }
            HStack {
                Text("\(text.count) / 180").foregroundStyle(Palette.fine)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    do {
                        try store.updateBusiness { try $0.setGuide(text, for: entry.id) }
                        dismiss()
                    } catch { warning = error.localizedDescription }
                }.disabled(text.count > 180).keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 460).background(Palette.paper)
            .onAppear { text = store.business.conversationGuides?[entry.id] ?? "" }
    }
}

import SwiftUI
import MyteamCore

struct EmployeeKnowledge: View {
    let store: DemoStore
    @State private var selected = ""
    @State private var expanded = false
    @State private var showResources = false
    @State private var showNotes = false
    @State private var reading: CatalogEntry?

    var body: some View {
        let members = store.workspace.active + [store.workspace.secretary]
        if let role = members.first(where: { $0.id == selected }) ?? members.first {
            let business = store.business
            let directory = store.workspace.roles[role]?.directory
            let readable = DataSet.allCases.filter { $0 != .talks && business.level($0, for: role.duty) != .none }
            let allowed = business.level(.talks, for: role.duty) != .none
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Picker("员工", selection: Binding(get: { role.id }, set: { selected = $0; expanded = false; showNotes = false; showResources = false })) {
                        ForEach(members) { Text($0.title).tag($0.id) }
                    }.fixedSize()
                    Text(role.duty + " · " + (role == .secretary ? "跨项目查证" : directory ?? "未绑定项目")).lineLimit(1).truncationMode(.middle)
                        .font(.callout).foregroundStyle(Palette.fine).help(directory ?? "")
                }
                if role == .secretary {
                    Toggle("允许秘书按需查阅共享会话和员工执行记录", isOn: Binding(get: { allowed }, set: { enabled in
                        store.edit { $0.setLevel(enabled ? .read : .none, .talks, for: role.duty) }
                    }))
                } else {
                    let notes = store.workspace.visibleMemories(for: role)
                    DisclosureGroup("公共知识 \(business.approvedKnowledge.count) 条 · 岗位记忆 \(notes.count) 条", isExpanded: $showNotes) {
                        if showNotes {
                            ScrollView {
                                LazyVStack(alignment: .leading, spacing: 8) {
                                    ForEach(business.approvedKnowledge) { knowledge in
                                        Text(knowledge.topic.rawValue + " · " + knowledge.text).frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    ForEach(notes.reversed()) { note in
                                        Text(note.kind.rawValue + " · " + note.text).frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }
                            }.frame(maxHeight: 180)
                        }
                    }.disabled(notes.isEmpty && business.approvedKnowledge.isEmpty).textSelection(.enabled)
                    let materials = store.workspace.visibleResources(for: role, business: business)
                    if !materials.isEmpty {
                        DisclosureGroup("共享摘要 \(materials.count) 条 · 按主题带入，单次最多 12 条", isExpanded: $showResources) {
                            if showResources {
                                ScrollView {
                                    LazyVStack(alignment: .leading, spacing: 8) {
                                        ForEach(materials) { item in
                                            Text(verbatim: item.text).frame(maxWidth: .infinity, alignment: .leading)
                                            Text(item.source).font(.caption).foregroundStyle(Palette.fine)
                                        }
                                    }
                                }.frame(height: 180).textSelection(.enabled)
                            }
                        }
                    }
                    LabeledContent("业务资料", value: readable.isEmpty ? "无" : readable.map(\.rawValue).joined(separator: "、"))
                }
                if allowed, directory != nil || role == .secretary {
                    let matches = store.catalog.filter { $0.kept > 0 && business.canDiscover($0, role: role) }
                    if store.catalogBusy {
                        Text("正在同步本机对话，已收录的仍可查阅").font(.callout).foregroundStyle(Palette.fine)
                    }
                    DisclosureGroup("全局可查 \(matches.count) 个会话", isExpanded: $expanded) {
                        if expanded {
                            ScrollView {
                                LazyVStack(alignment: .leading) {
                                    ForEach(matches) { item in
                                        Button { reading = item } label: {
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text(item.discoveryProject + " · " + item.session.engine.rawValue + " · " + item.session.title).lineLimit(1)
                                                Text(verbatim: business.guide(for: item.session)).font(.caption).foregroundStyle(Palette.fine).lineLimit(2)
                                            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                                        }.buttonStyle(.plain).padding(.vertical, 4)
                                    }
                                }
                            }.frame(maxHeight: 240)
                        }
                    }.disabled(matches.isEmpty)
                    Text("可跨项目查阅会话，不改变文件读写权限。技术部还可查含凭据的工作记录，密码保持隐藏。远程、已停用及指定给别人的会话除外。")
                        .font(.callout).foregroundStyle(Palette.fine)
                } else {
                    Text(allowed ? "尚未绑定项目，无法自动检索会话。" : "该岗位不能自动查阅工具对话。缺少信息时，请负责人补充已审核的资料。")
                }
                Button("管理会话说明与原文") { store.infoTab = "resources" }.buttonStyle(.link)
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading).RPGFrame(Palette.page)
            .onAppear { if store.catalog.isEmpty { store.loadCatalog() } }
            .sheet(item: $reading) { SavedTalk(entry: $0, guide: store.business.guide(for: $0.session), turns: store.savedTurns(of: $0), query: "") }
        }
    }
}

struct SharedResourceBoard: View {
    let store: DemoStore
    @State private var search = ""
    @State private var archived = false
    @State private var reading: CatalogEntry?
    @State private var limit = 24

    private struct Group: Identifiable {
        let item: TeamResource
        let copies: [TeamResource]
        var id: TeamResource.Key { item.key }
    }

    private func audience(_ item: TeamResource) -> String {
        guard let lead = item.leadID else { return item.duty + "岗位" }
        return (store.workspace.employees.first { $0.id == lead }?.title ?? "原负责人已离岗") + "及直属团队"
    }

    private func sourceLabel(_ item: TeamResource) -> String {
        let date = item.date?.formatted(date: .abbreviated, time: .omitted) ?? "日期未知"
        return [audience(item), item.source, date].joined(separator: " · ")
    }

    private var groups: [Group] {
        let items = (store.business.resources ?? []).reversed().filter { ($0.archived == true) == archived }
        let words = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let copies = Dictionary(grouping: items, by: \.key)
        var seen = Set<TeamResource.Key>()
        return items.compactMap { item in
            guard seen.insert(item.key).inserted, let entries = copies[item.key],
                  words.isEmpty || entries.contains(where: {
                      [$0.project, $0.source, $0.text, audience($0), $0.topics.map(\.rawValue).joined()].joined(separator: " ").localizedCaseInsensitiveContains(words)
                  }) else { return nil }
            return Group(item: item, copies: entries)
        }
    }

    var body: some View {
        let results = groups
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                TextField("搜索摘要、来源、项目或接收人", text: $search).textFieldStyle(.roundedBorder)
                Toggle("已停用", isOn: $archived)
                Text("\(results.count) 条").foregroundStyle(Palette.fine)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if results.isEmpty { Text("没有符合条件的资料。").foregroundStyle(Palette.fine).padding() }
                    ForEach(results.prefix(limit)) { group in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(group.item.topics.map(\.rawValue).joined(separator: "、")).font(.callout.bold())
                                Text(group.item.project).lineLimit(1).truncationMode(.middle).help(group.item.project)
                                Spacer()
                                Button(archived ? "恢复" : "停用") {
                                    store.edit { $0.archiveResource(group.id, archived: !archived) }
                                }.buttonStyle(.borderless).disabled(!store.canEditTeam)
                            }
                            Text(verbatim: group.item.text).textSelection(.enabled)
                            ForEach(group.copies) { item in
                                HStack {
                                    Text(sourceLabel(item))
                                    if let id = item.sessionID, let entry = store.catalog.first(where: { $0.id == id }) {
                                        Button("查原文") { reading = entry }.buttonStyle(.link)
                                        if store.business.excludedSessions?.contains(id) == true { Text("来源已停用") }
                                    } else { Text("无原文链接") }
                                }.font(.caption).foregroundStyle(Palette.fine)
                            }
                        }.padding(10).frame(maxWidth: .infinity, alignment: .leading).RPGFrame(Palette.page)
                    }
                    if results.count > limit { Button("显示更多") { limit += 24 }.buttonStyle(.link) }
                }.padding(2)
            }.id(archived)
        }
        .onChange(of: search) { limit = 24 }
        .onChange(of: archived) { limit = 24 }
        .onAppear { if store.catalog.isEmpty { store.loadCatalog() } }
        .sheet(item: $reading) { SavedTalk(entry: $0, guide: store.business.guide(for: $0.session), turns: store.savedTurns(of: $0), query: "") }
    }
}

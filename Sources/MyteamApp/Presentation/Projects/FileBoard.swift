import MyteamNavigation
import SwiftUI
import MyteamCore

struct FileBoard: View {
    let store: AppStore
    let route: FileBoardRoute
    private enum Category: String, CaseIterable { case reports = "报告", files = "历史文件", all = "全部" }
    @State private var category = Category.all
    @State private var query = ""
    @State private var filter: Role?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Button { store.returnToChat() } label: {
                    Label("返回群聊", systemImage: "chevron.left")
                }.buttonStyle(.plain).accessibilityIdentifier("back-to-chat")
                Divider().frame(height: 16)
                Label("文件看板", systemImage: "doc.richtext").scaledFont(.headline)
                Spacer()
                if case .library = route {
                    TextField("搜索标题、成员或日期", text: $query).textFieldStyle(.roundedBorder).frame(maxWidth: 230)
                } else {
                    Button { store.openBoard(.library(filter)) } label: {
                        Label("文件列表", systemImage: "list.bullet")
                    }.buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 20).frame(height: 42).background(Palette.tan.opacity(0.54))
            Divider()
            if case .library = route {
                HStack {
                    Picker("文件类型", selection: $category) {
                        ForEach(Category.allCases, id: \.self) { Text($0.rawValue) }
                    }.labelsHidden().pickerStyle(.segmented).fixedSize()
                    Spacer()
                    Menu(filter?.title ?? "全部成员") {
                        Button("全部成员") { filter = nil }
                        Divider()
                        ForEach(store.workspace.employees) { role in
                            Button(role.title) { filter = role }
                        }
                    }.frame(width: 122)
                }.padding(.horizontal, 14).padding(.top, 10)
            }
            Group {
                switch route {
                case .library(let role):
                    library(store.reportEntries).onAppear { filter = role }
                case .preparation(let id):
                    SecretaryBrief(store: store, id: id).id(id)
                case .result(let item):
                    ScheduleDetailView(store: store, item: item)
                        .id(item.id)
                case .run:
                    ContentUnavailableView("未找到执行记录", systemImage: "doc.questionmark")
                case .artifact(let file):
                    artifact(file).id(file.id)
                }
            }.padding(14)
                .frame(maxWidth: 1360, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .accessibilityIdentifier("file-board")
    }

    private func matches(_ title: String, owner: Role, date: String = "") -> Bool {
        (filter == nil || filter == owner) &&
        (query.isEmpty || title.localizedCaseInsensitiveContains(query) ||
         owner.title.localizedCaseInsensitiveContains(query) || date.contains(query))
    }

    private func library(_ reports: [Workspace.ReportEntry]) -> some View {
        let entries = reports.filter {
            ($0.isReport && category != .files) &&
            matches($0.title, owner: $0.task.assignment.role, date: query.isEmpty ? "" : Routine.day($0.day))
        }
        let files = (category == .files || category == .all ? store.workspace.artifacts : []).reversed().filter { matches($0.filename, owner: $0.role) }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if entries.isEmpty && files.isEmpty {
                    ContentUnavailableView(query.isEmpty ? (category == .all ? "暂无报告或文件" : "暂无" + category.rawValue) : "没有匹配的结果", systemImage: "doc.text.magnifyingglass")
                        .padding(.top, 80)
                }
                if !entries.isEmpty {
                    Text("\(category == .all ? "任务结果" : category.rawValue) · \(entries.count)").scaledFont(.title2.bold()).padding(.vertical, 12)
                    ForEach(entries) { entry in
                        Scope {
                            let stamp = entry.task.record?.finished.formatted(date: .omitted, time: .shortened) ?? ""
                            row(entry.title, owner: entry.task.assignment.role, date: Routine.day(entry.day) + "  " + stamp) {
                                store.openBoard(.result(.assigned(entry.task, entry.day)))
                            }
                        }
                    }
                }
                if !files.isEmpty {
                    Text("历史文件 · \(files.count)").scaledFont(.title2.bold()).padding(.vertical, 12)
                    ForEach(files) { file in
                        row(file.filename, owner: file.role, date: "") { store.show(file) }
                    }
                }
            }.padding(.horizontal, 4)
        }
    }

    private func row(_ title: String, owner: Role, date: String, open: @escaping () -> Void) -> some View {
        VStack(spacing: 0) {
            Button(action: open) {
                HStack(spacing: 14) {
                    Image(systemName: "doc.text").foregroundStyle(Palette.fine)
                    VStack(alignment:.leading,spacing:4) {
                        Text(verbatim:title).scaledFont(.system(size:15, weight:.medium)).lineLimit(2)
                        Text(verbatim:[owner.title,date].filter { !$0.isEmpty }.joined(separator:"  ·  "))
                            .scaledFont(.callout).monospacedDigit().foregroundStyle(Palette.fine).lineLimit(1)
                    }
                    Spacer(minLength:0)
                    Image(systemName: "chevron.right").foregroundStyle(Palette.fine)
                }.padding(.vertical, 14).contentShape(Rectangle())
            }.buttonStyle(.plain)
            Divider()
        }
    }

    private func artifact(_ file: Artifact) -> some View {
        VStack(spacing: 12) {
            HStack {
                Text(file.filename).scaledFont(.headline).lineLimit(1).truncationMode(.middle).help(file.filename)
                Text(file.role.title).foregroundStyle(Palette.fine)
                Spacer()
                Button("导出") { store.export(file) }
            }
            Divider()
            ScrollView {
                if ["md","markdown","mdown"].contains((file.filename as NSString).pathExtension.lowercased()) {
                    ReportCanvas(file.body, directory:store.workspace.roles[file.role]?.directory, title:file.title)
                } else {
                    Text(verbatim: file.body).scaledFont(.system(.body, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}

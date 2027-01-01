import AppKit
import SwiftUI
import MyteamCore

struct LocalProjectPanel: View {
    let store: AppStore
    let request: LocalProjectRequest
    @Environment(\.dismiss) private var dismiss
    @State private var index = LocalProjectIndex()
    @State private var busy = true
    @State private var error = ""
    @State private var revision = 0
    @State private var extra = [URL]()
    @State private var added = [URL]()
    @State private var query = ""
    @State private var selected: String?
    @State private var unfiled = false
    @State private var options = false
    @State private var recent = false

    var body: some View {
        let linked = Set((store.business.projectFiles ?? []).flatMap { $0.localFolders ?? [] })
        let matches = index.items.filter {
            (!recent || $0.active) && (!unfiled || !linked.contains($0.id)) && (query.isEmpty || $0.matches(query))
        }
        let current = matches.first { $0.id == selected } ?? matches.first
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Label("本地项目", systemImage: "folder").scaledFont(.title2.bold())
                Text(request.member.title + " · 仅本机查看").foregroundStyle(Palette.fine).lineLimit(1)
                Spacer()
                Toggle("近期在做", isOn: $recent).toggleStyle(.button)
                    .help("最近 30 天同时有相关工作请求和本地文件更新，仍需核对")
                Button { options = true } label: {
                    Label("查找选项", systemImage: "slider.horizontal.3")
                }
                .help("添加目录、重新扫描、筛选或查看扫描范围")
                .popover(isPresented: $options) { searchOptions }
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill").scaledFont(.title2).foregroundStyle(Palette.fine)
                        .frame(width: 26, height: 26).contentShape(Rectangle())
                }.buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityLabel("关闭").help("关闭")
            }.padding(.horizontal, 20).frame(height: 58)
            Divider()
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    searchField
                    HStack {
                        if busy {
                            ProgressView().controlSize(.small)
                            Text("正在核对本地目录和对话…")
                        } else {
                            Text(unfiled ? "只看未收录 · \(matches.count) 个" : "选择目录 · \(matches.count) 个")
                            Spacer()
                            if index.unreadable > 0 {
                                Button("\(index.unreadable) 处未读到") { options = true }
                                    .buttonStyle(.link).tint(alertOrange)
                            }
                        }
                    }.scaledFont(.callout).foregroundStyle(Palette.fine).padding(.horizontal, 5)
                    directoryList(matches, current: current?.id, linked: linked)
                }.padding(14).frame(width: 288)
                Divider()
                Group {
                    if let current {
                        LocalProjectDetail(store: store, item: current) { id in
                            dismiss()
                            store.showProject(id)
                        }.id(current.id).disabled(busy)
                    } else if !busy {
                        emptyState
                    } else {
                        Text("正在识别项目和交付资料…").foregroundStyle(Palette.fine)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Palette.page)
            }
            if !error.isEmpty { Text(error).foregroundStyle(alertOrange).padding(8) }
        }
        .frame(width: 810, height: 555).foregroundStyle(Palette.ink).background(Palette.canvas)
        .onAppear {
            recent = request.query == "近期在做"
            query = recent ? "" : request.query
        }
        .task(id: revision) { await scan() }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(Palette.fine)
            TextField("搜索项目、路径或文件名", text: $query).textFieldStyle(.plain)
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).accessibilityLabel("清空搜索")
            }
        }
        .padding(.horizontal, 10).frame(height: 34)
        .background(Palette.page, in: RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).stroke(Palette.rule.opacity(0.45)).allowsHitTesting(false) }
    }

    private func directoryList(_ matches: [LocalProject], current: String?, linked: Set<String>) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(matches) { item in
                        let active = item.id == current
                        Button { selected = item.id } label: {
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: active ? "folder.fill" : "folder")
                                    .foregroundStyle(active ? Palette.ink : Palette.fine)
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(verbatim: item.name).fontWeight(active ? .semibold : .medium).lineLimit(1)
                                        Spacer(minLength: 0)
                                        if item.active { Text("近期").scaledFont(.caption).foregroundStyle(Palette.fine) }
                                        if linked.contains(item.id) {
                                            Image(systemName: "link").scaledFont(.caption).accessibilityLabel("已收录")
                                        }
                                    }
                                    Text(verbatim: displayPath(item.id)).scaledFont(.caption).lineLimit(1).truncationMode(.head)
                                        .foregroundStyle(Palette.fine)
                                }
                            }
                            .padding(10).background(active ? Palette.tan : .clear, in: RoundedRectangle(cornerRadius: 8))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
                        .help(item.id).id(item.id)
                    }
                }
            }
            .onChange(of: query) { selected = nil; scrollToFirst(matches, proxy) }
            .onChange(of: recent) { selected = nil; scrollToFirst(matches, proxy) }
            .onChange(of: unfiled) { selected = nil; scrollToFirst(matches, proxy) }
            .onChange(of: busy) {
                if !busy, let current { proxy.scrollTo(current, anchor: .top) }
            }
        }
    }

    private func displayPath(_ path: String) -> String {
        let home = store.searchHome.standardizedFileURL.path
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    private func scrollToFirst(_ matches: [LocalProject], _ proxy: ScrollViewProxy) {
        if let first = matches.first { proxy.scrollTo(first.id, anchor: .top) }
    }

    private var searchOptions: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("只看未收录目录", isOn: $unfiled)
            if !index.coverage.isEmpty { Text(index.coverage).scaledFont(.callout) }
            Text("近期在做按最近 30 天的工作请求和文件更新判断。版本取自本地文件，未核实上线状态。")
                .scaledFont(.caption).foregroundStyle(Palette.fine)
            Divider()
            HStack {
                Text("扫描范围").scaledFont(.headline)
                Spacer()
                Text("已查 \(index.visited) 个目录").foregroundStyle(Palette.fine)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(index.roots, id: \.path) { root in
                        Text(verbatim: root.path).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }.frame(maxHeight: 150)
            Text("跳过隐藏目录、应用包、媒体库、依赖、构建缓存、敏感目录和符号链接。添加的目录仅本次有效。")
                .scaledFont(.callout).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("添加目录…") { options = false; choose() }
                Button("重新扫描") { options = false; revision += 1 }.disabled(busy)
            }
        }.padding(16).frame(width: 360)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "folder.badge.questionmark").scaledFont(.system(size: 30)).foregroundStyle(Palette.fine)
            Text(unfiled ? "没有匹配的未收录目录" : "没有找到匹配的目录").scaledFont(.headline)
            if unfiled || recent {
                Button("查看全部目录") { unfiled = false; recent = false }
            } else {
                Text("换个关键词，或选择其他文件夹查找。").foregroundStyle(Palette.fine)
                Button("添加目录…") { choose() }
            }
        }
    }

    private func scan() async {
        busy = true
        error = ""
        do {
            let (result, checked) = try await store.scanLocalProjects(extra: extra)
            try Task.checkCancellation()
            index = result
            if !checked {
                recent = false
                error = "会话索引不可用，当前只显示本地文件。"
            } else if !store.catalogUnread.isEmpty || store.catalogMissing > 0 {
                let tools = store.catalogUnread.map(\.rawValue).sorted().joined(separator: "、")
                error = "部分会话未同步 " + tools + "，未读取 \(store.catalogMissing) 个会话。"
            }
            if !added.isEmpty {
                if let match = result.preferredDirectory(in: added) {
                    selected = match.id
                } else {
                    error = "新目录中没有识别到项目。请检查目录权限或选择包含项目资料的文件夹。"
                }
                added = []
            }
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        if !Task.isCancelled { busy = false }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        added = panel.urls.map(\.standardizedFileURL)
        extra.append(contentsOf: added)
        query = ""
        unfiled = false
        recent = false
        revision += 1
    }
}

private struct LocalProjectDetail: View {
    let store: AppStore
    let item: LocalProject
    let open: (UUID) -> Void
    @State private var name = ""
    @State private var error = ""

    var body: some View {
        let book = store.business
        let key = ProductFinding.key(name)
        let existing = book.projectFiles?.first { $0.keys.contains(key) }
        let title = existing?.name ?? book.initiatives?.first { ProductFinding.key($0.title) == key }?.title
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(verbatim: item.name).scaledFont(.title2.bold()).textSelection(.enabled)
                    HStack(alignment: .top, spacing: 8) {
                        Text(verbatim: item.id).foregroundStyle(Palette.fine).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        Button { reveal(item.directory) } label: {
                            Image(systemName: "arrow.up.right.square").foregroundStyle(Palette.blue)
                        }.buttonStyle(.plain).help("在访达中定位").accessibilityLabel("在访达中定位")
                    }
                    let markers = item.markers.filter { $0 != "项目资料" }
                    if !markers.isEmpty {
                        Text("识别依据　" + markers.joined(separator: " · ")).scaledFont(.callout).foregroundStyle(Palette.fine)
                    }
                    HStack {
                        Text(item.activityLabel).fontWeight(.medium)
                        if let date = item.modified {
                            Text("文件更新 " + date.formatted(date: .numeric, time: .omitted)).foregroundStyle(Palette.fine)
                        }
                    }.scaledFont(.callout)
                    if let version = item.version {
                        Button { reveal(version.source) } label: {
                            Label((version.isDocument ? "设计文档版本 " : "本地版本 ") + version.label + " · " + version.source.lastPathComponent,
                                  systemImage: version.isDocument ? "doc.text" : "folder").lineLimit(2)
                        }.buttonStyle(.link).help(version.source.path)
                    }
                    if !item.signals.isEmpty {
                        DisclosureGroup("相关请求 · " + Set(item.signals.map(\.tool)).sorted().joined(separator: "、")) {
                            ProductEvidence(signals: item.signals).padding(.top, 6)
                        }.id(item.id)
                    }
                    if !item.materials.isEmpty {
                        Divider()
                        Text("项目资料 · \(item.materials.count)").scaledFont(.headline)
                        ForEach(item.materials, id: \.self) { file in
                            Button { reveal(item.directory.appendingPathComponent(file)) } label: {
                                Label { Text(verbatim: file).multilineTextAlignment(.leading) } icon: {
                                    Image(systemName: "doc.text").foregroundStyle(Palette.fine)
                                }
                            }.buttonStyle(.plain).help("在访达中定位文件")
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(22)
            }
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                if let linked = book.localFile(for: item) {
                    HStack {
                        Label("已收录到「\(linked.name)」", systemImage: "checkmark.circle")
                        Spacer()
                        Button("打开项目") { open(linked.initiative ?? linked.id) }
                            .buttonStyle(SoftButton(strong: true))
                    }
                } else {
                    if let title {
                        Text("已有同名项目「\(title)」。要单独收录，请修改下方名称。")
                            .foregroundStyle(alertOrange).fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 10) {
                        Text("项目名称")
                        TextField("填写项目名称", text: $name).textFieldStyle(.roundedBorder)
                            .onChange(of: name) { error = "" }
                        Button(title == nil ? "收录项目" : "关联已有项目") {
                            do {
                                var id: UUID?
                                try store.updateBusiness { id = try $0.collectLocalProject(item, as: title ?? name) }
                                if let id { open(id) }
                            } catch { self.error = error.localizedDescription }
                        }.buttonStyle(SoftButton(strong: true)).disabled(key.isEmpty)
                    }
                    Text("收录后可在「项目」中查看。只保存路径，不派单、不授权读写。")
                        .scaledFont(.callout).foregroundStyle(Palette.fine)
                    if !error.isEmpty { Text(error).foregroundStyle(alertOrange) }
                }
            }.padding(20)
        }.onAppear { name = item.name }
    }

    private func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}

struct ProjectLocations: View {
    let file: ProductFile
    var body: some View {
        if let folders = file.localFolders, !folders.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("本地目录").scaledFont(.headline)
                ForEach(folders, id: \.self) { path in
                    Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) } label: {
                        Label(path, systemImage: "folder")
                    }.buttonStyle(.link)
                }
            }
        }
    }
}

import AppKit
import SwiftUI
import MyteamCore

/// Shown the first time Myteam opens on a Mac. One confirmation, no terminal.
struct SetupPanel: View {
    @Bindable var store: AppStore
    @State private var share = true
    @State private var refused: Set<String> = []
    @State private var working = false

    @State private var added = Set<String>()
    @State private var scanning = false
    @State private var scanNote: String?

    @State private var preview: FirstImport?
    @State private var result: String?
    @State private var primaryProject = ""
    @State private var hiringError: String?

    init(store: AppStore, completed: String? = nil) {
        self.store = store
        _result = State(initialValue: completed)
    }

    private func addFolders() {
        let picker = NSOpenPanel()
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.allowsMultipleSelection = true
        guard picker.runModal() == .OK else { return }
        let paths = picker.urls.map { $0.resolvingSymlinksInPath().path }
        let selected = paths.filter(MacProjectFiles.validRoot)
        scanNote = selected.count == paths.count ? nil : "请选择具体项目，不要选择整个桌面、主目录或系统目录。"
        added.formUnion(selected)
        refused.subtract(selected)
    }

    private func discover() {
        scanning = true
        scanNote = nil
        Task {
            defer { scanning = false }
            do {
                let next = try await store.previewImport()
                guard store.showSetup else { return }
                preview = next
                added.formUnion(next.folders)
                scanNote = next.notice
            } catch { scanNote = error.localizedDescription }
        }
    }

    private func confirm(_ projects: Set<String>) {
        working = true
        Task {
            defer { working = false }
            guard await store.confirmSetup(share: share, projects: projects) else { return }
            do {
                if let preview, share, !projects.isEmpty {
                    result = try await store.finishImport(preview, selected: projects)
                } else if store.workspace.starterRoster {
                    result = share ? "已保存连接设置。可在「AI 状态」中补导项目记忆。" : "已保存设置，未导入历史记忆。"
                } else { store.showSetup = false }
                primaryProject = projects.sorted().first ?? ""
            } catch { scanNote = error.localizedDescription }
        }
    }

    var body: some View {
        Group {
            if let result { recommendation(result) }
            else { setup }
        }
        .interactiveDismissDisabled(working || scanning)
        .scaledFont(.system(size: 13)).padding(22).frame(width: 580).background(Palette.paper)
    }

    private var setup: some View {
        let projects = Set(store.boundProjects).union(store.sharedProjects).union(added).sorted()
        let selected = Set(projects).subtracting(refused)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Portrait(role: store.workspace.secretary, edge: 40)
                VStack(alignment: .leading, spacing: 4) {
                    Text(store.workspace.secretary.title).fontWeight(.semibold)
                    Text("我可以找回你的项目和 AI 对话。先在本机扫描，由你选择共享范围。")
                        .foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button(preview == nil ? "一键导入" : "重新扫描", action: discover)
                    .buttonStyle(.borderedProminent).tint(Palette.fine).disabled(scanning || working)
            }
            VStack(spacing: 0) {
                ForEach(Engine.localCases, id: \.self) { engine in
                    row(engine).padding(.vertical, 9).padding(.horizontal, 12)
                    if engine != Engine.localCases.last { Divider() }
                }
                Divider()
                HStack {
                    Text("Claude · Cage").fontWeight(.semibold)
                    Text(store.health(.claude).label).foregroundStyle(store.health(.claude).color)
                    Spacer()
                    Text("在「工作桌面」中连接").foregroundStyle(Palette.fine)
                }.padding(.vertical, 9).padding(.horizontal, 12)
            }.RPGFrame(Palette.page)
            Toggle(isOn: $share) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("三个 AI 共用同一份记忆").fontWeight(.semibold)
                    Text(preview == nil ? "连接已安装的 Codex 和 Cursor。Cage 员工通过 Myteam 接手，独立窗口需另装桥接。" : "为所选项目整理各会话最近答复和项目说明摘要。跳过敏感内容，按需交给使用中的 AI。Cage 独立窗口需另装桥接。")
                        .scaledFont(.callout).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
                }
            }
            if store.usesLocalFile && preview == nil {
                if store.setupConfirmed { DesktopGrantView() }
                else { DisclosureGroup("可选 · 桌面操作") { DesktopGrantView() } }
            }
            HStack {
                Text("全员共用 Mac 项目").fontWeight(.semibold)
                Spacer()
                Menu("添加项目") {
                    Button("选择文件夹…", action: addFolders)
                    Button("扫描本机开发项目", action: discover)
                }.fixedSize().disabled(working || scanning)
            }
            if scanning { ProgressView("正在匹配本机项目和会话…").controlSize(.small) }
            if let scanNote { Text(scanNote).scaledFont(.callout).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true) }
            if let preview {
                Text(preview.folders.isEmpty ? "没有找到项目，可手动选择工程文件夹。" : "已找到 \(preview.folders.count) 个工程 · 以下为可关联的本机会话")
                    .scaledFont(.callout).fontWeight(.medium)
            }
            if !projects.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("已选 \(selected.count) / \(projects.count) 个项目").fontWeight(.semibold)
                        Spacer()
                        Button("全选") { refused.removeAll() }.disabled(selected.count == projects.count)
                        Button("清空选择") { refused = Set(projects) }.disabled(selected.isEmpty)
                    }.buttonStyle(.link)
                    let folders = LazyVStack(alignment: .leading, spacing: 5) {
                        ForEach(projects, id: \.self) { path in
                            Toggle(isOn: Binding(get: { !refused.contains(path) }, set: { if $0 { refused.remove(path) } else { refused.insert(path) } })) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                                    .lineLimit(1).truncationMode(.middle).help(path)
                                    if let preview {
                                        Text(summary(path, preview)).foregroundStyle(Palette.fine).scaledFont(.caption)
                                    }
                                }
                            }
                        }
                    }
                    if projects.count > 3 {
                        ScrollView { folders.frame(maxWidth: .infinity, alignment: .leading) }
                            .frame(height: 114).scrollIndicators(.visible)
                    } else {
                        folders
                    }
                    Text("勾选的目录及子目录允许全员读写。取消勾选从下次任务生效，已导入的记忆可在共享记忆中管理。").scaledFont(.callout).foregroundStyle(Palette.fine)
                }
            }
            HStack {
                if store.checking { ProgressView().controlSize(.small); Text("正在检查").foregroundStyle(Palette.fine) }
                Spacer()
                Button(store.setupConfirmed ? "取消" : "以后再说") { store.showSetup = false }.keyboardShortcut(.cancelAction)
                Button(working ? "正在连接…" : preview != nil && share && !selected.isEmpty ? "确认导入并连接" : "确认并连接") {
                    confirm(selected)
                }.buttonStyle(.borderedProminent).tint(Palette.fine).keyboardShortcut(.defaultAction)
                    .disabled(!store.preparing.isEmpty)
            }
        }
        .disabled(working || scanning)
        .onAppear {
            guard store.setupConfirmed else { return }
            refused = Set(projects.filter { !store.isTrusted($0) })
            share = store.settings.sharesMemory || Engine.localCases.contains { ToolSetup().isConnected($0) }
        }
    }

    private func summary(_ path: String, _ preview: FirstImport) -> String {
        var labels = Engine.allCases.compactMap { tool in
            preview.counts[path]?[tool].map { "\(tool.rawValue) \($0)" }
        }
        if preview.guest.contains(path) { labels.append("Cage 已共享") }
        return labels.isEmpty ? "项目文件" : labels.joined(separator: " · ")
    }

    @ViewBuilder private func recommendation(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(message, systemImage: "folder.badge.checkmark").fixedSize(horizontal: false, vertical: true)
            if store.workspace.starterRoster, let hr = store.workspace.employees.first {
                let tools = Engine.allCases.filter { store.health($0).usable }
                let form = FirstImport.candidate(project: primaryProject.isEmpty ? nil : primaryProject, available: tools)
                HStack {
                    Portrait(role: hr, edge: 36)
                    VStack(alignment: .leading) {
                        Text(hr.title).fontWeight(.semibold)
                        Text("我推荐耿鬼来负责技术开发。要让他接手第一个项目吗？")
                    }
                }
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        Portrait(index: form.avatar, edge: 52)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(form.name).scaledFont(.title3.bold())
                            Text("技术负责人 · 软件开发、架构和代码审查").foregroundStyle(Palette.fine)
                        }
                    }
                    if !store.sharedProjects.isEmpty {
                        Picker("工作项目", selection: $primaryProject) {
                            ForEach(store.sharedProjects.sorted(), id: \.self) { path in
                                Text(path.replacingOccurrences(of: NSHomeDirectory(), with: "~")).tag(path)
                            }
                        }
                    }
                    Text(tools.isEmpty ? "请先返回连接可用的 AI。" : "主用 " + form.engine.displayName +
                         form.backups.map { "   →   " + $0.engine.displayName }.joined())
                        .foregroundStyle(Palette.fine)
                }.padding(16).RPGFrame(Palette.page)
                if let hiringError { Text(hiringError).foregroundStyle(.red) }
                HStack {
                    Button("返回设置") { result = nil; hiringError = nil }
                    Spacer()
                    Button("暂不招聘") { store.showSetup = false }.keyboardShortcut(.cancelAction)
                    Button("确认入职") {
                        do {
                            guard store.workspace.starterRoster else { return }
                            let role = try store.saveEmployee(form)
                            store.showSetup = false
                            store.openChat(role)
                        } catch { hiringError = error.localizedDescription }
                    }.buttonStyle(.borderedProminent).tint(Palette.fine).disabled(tools.isEmpty)
                }
            } else {
                Button("完成") { store.showSetup = false }.keyboardShortcut(.defaultAction)
            }
        }
    }

    private func row(_ engine: Engine) -> some View {
        let health = store.health(engine)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Circle().fill(health.color).frame(width: 8, height: 8)
                Text(engine.rawValue).fontWeight(.semibold)
                Text(health.label).foregroundStyle(health.color)
                Spacer()
                ToolFix(store: store, engine: engine)
            }
            if let note = store.setupNotes[engine] { Text(note).scaledFont(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
        }
    }
}

/// The one thing that gets this tool working: install it or sign in.
struct ToolFix: View {
    let store: AppStore
    let engine: Engine

    var body: some View {
        if let label = store.preparing[engine] {
            ProgressView().controlSize(.small)
            Text(label).foregroundStyle(Palette.fine)
            Button("取消") { store.cancelSetup(engine) }.controlSize(.small)
        } else if store.health(engine) == .missing {
            Button("安装") { store.install(engine) }.help("从 \(ToolSetup.source(of: engine)) 下载并运行 \(engine.rawValue) 的官方安装程序")
        } else if store.health(engine) == .signedOut {
            Button("登录") { store.signIn(engine) }.help("在浏览器里打开 \(engine.rawValue) 的登录页")
        }
    }
}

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
        Task {
            defer { scanning = false }
            do {
                let paths = try await Task.detached(priority: .utility) {
                    try MacProjectFiles.discovered(home: FileManager.default.homeDirectoryForCurrentUser)
                }.value
                added.formUnion(paths)
                scanNote = "找到 \(paths.count) 个开发目录。请核对勾选，确认后生效。"
            } catch { scanNote = error.localizedDescription }
        }
    }

    var body: some View {
        let projects = Set(store.boundProjects).union(store.sharedProjects).union(added).sorted()
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("连接你的 AI").font(.title2.weight(.semibold))
                Text("此处连接本机 Codex 和 Cursor。Claude Code 仅通过 Cage 运行，请在「电脑」中配置。").foregroundStyle(Palette.fine)
            }
            VStack(spacing: 0) {
                ForEach(Engine.localCases, id: \.self) { engine in
                    row(engine).padding(.vertical, 9).padding(.horizontal, 12)
                    if engine != Engine.localCases.last { Divider() }
                }
            }.RPGFrame(Palette.page)
            Toggle(isOn: $share) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("三个 AI 共用同一份记忆").fontWeight(.semibold)
                    Text("在它们的设置里各加一条名为 myteam 的连接，并允许它们直接读取和记录这份记忆，不再逐次询问。其他设置不变。项目的记忆和对话会发给你正在用的那个 AI。取消勾选并确认即可断开。")
                        .font(.callout).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
                }
            }
            if store.usesLocalFile { DesktopGrantView() }
            HStack {
                Text("全员共用 Mac 项目").fontWeight(.semibold)
                Spacer()
                Menu("添加项目") {
                    Button("选择文件夹…", action: addFolders)
                    Button("扫描本机开发项目", action: discover)
                }.fixedSize().disabled(working || scanning)
            }
            if scanning { ProgressView("扫描中…").controlSize(.small) }
            if let scanNote { Text(scanNote).font(.callout).foregroundStyle(Palette.fine) }
            if !projects.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("项目目录及其子目录（已选 \(projects.filter { !refused.contains($0) }.count)/\(projects.count)）").fontWeight(.semibold)
                    let folders = LazyVStack(alignment: .leading, spacing: 5) {
                        ForEach(projects, id: \.self) { path in
                            Toggle(isOn: Binding(get: { !refused.contains(path) }, set: { if $0 { refused.remove(path) } else { refused.insert(path) } })) {
                                Text(path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                                    .lineLimit(1).truncationMode(.middle).help(path)
                            }
                        }
                    }
                    if projects.count > 5 {
                        ScrollView { folders.frame(maxWidth: .infinity, alignment: .leading) }
                            .frame(height: 120).scrollIndicators(.visible)
                    } else {
                        folders
                    }
                    Text("确认后全员可通过 Codex、Cursor 和 Claude · Cage 读写勾选的项目及子目录。取消勾选从下次任务生效。").font(.callout).foregroundStyle(Palette.fine)
                }
            }
            HStack {
                if store.checking { ProgressView().controlSize(.small); Text("正在检查").foregroundStyle(Palette.fine) }
                Spacer()
                Button(store.setupConfirmed ? "取消" : "以后再说") { store.showSetup = false }.keyboardShortcut(.cancelAction)
                Button(working ? "正在连接…" : "确认并连接") {
                    working = true
                    Task {
                        let complete = await store.confirmSetup(share: share, projects: Set(projects).subtracting(refused))
                        working = false
                        if complete { store.showSetup = false }
                    }
                }.buttonStyle(.borderedProminent).tint(Palette.fine).keyboardShortcut(.defaultAction)
                    .disabled(working || scanning || !store.preparing.isEmpty)
            }
        }
        .font(.system(size: 13)).foregroundStyle(Palette.ink).padding(22).frame(width: 560).background(Palette.paper)
        .onAppear {
            guard store.setupConfirmed else { return }
            refused = Set(projects.filter { !store.isTrusted($0) })
            share = Engine.localCases.contains { ToolSetup().isConnected($0) }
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
            if let note = store.setupNotes[engine] { Text(note).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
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

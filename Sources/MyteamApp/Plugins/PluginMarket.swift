import AppKit
import MyteamCore
import MyteamPlugins
import SwiftUI

/// 插件市场: add or take out a feature. Records always stay.
struct PluginMarket: View {
    let store: AppStore
    @State private var query = ""
    @State private var removing: PluginManifest?
    @State private var configuring: PluginPackage?
    @State private var copying = false

    var body: some View {
        let host = store.pluginHost
        let external = host.packages.map { PackagePlugin($0, views: host.views[$0.name] ?? []).manifest }
        let installed = store.installedPlugins.union(external.map(\.id))
        let words = query.trimmingCharacters(in: .whitespaces)
        let all = (PluginCatalog.all.map(\.manifest) + external).filter {
            words.isEmpty || ($0.displayName + $0.description + $0.name + $0.provides.joined()).localizedCaseInsensitiveContains(words)
        }
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Text("插件市场").scaledFont(.title2.bold())
                Text("已安装 \(installed.count)/\(PluginCatalog.all.count + external.count)").foregroundStyle(Palette.fine)
                Spacer()
                TextField("搜索插件", text: $query).textFieldStyle(.roundedBorder).frame(width: 220)
                Button(copying ? "正在检查…" : "从文件夹安装…") { choose() }.buttonStyle(SoftButton()).disabled(copying || !host.available)
                    .help("选择 Claude Code 或 Codex 的插件文件夹，安装前由你决定给它哪些权限").accessibilityIdentifier("install-from-folder")
            }.frame(maxWidth: 900).frame(maxWidth: .infinity)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    section("已安装", all.filter { installed.contains($0.id) }, installed: true)
                    section("可安装", all.filter { !installed.contains($0.id) }, installed: false)
                    broken(host)
                    if all.isEmpty { Text("没有找到「\(words)」。").foregroundStyle(Palette.fine) }
                }.frame(maxWidth: 900, alignment: .leading).frame(maxWidth: .infinity)
            }
        }
        .sheet(item: Binding(get: { host.reviewing }, set: { if $0 == nil { host.cancelReview() } })) { PluginReview(store: store, staged: $0) }
        .sheet(isPresented: Binding(get: { host.offers != nil }, set: { if !$0 { host.offers = nil } })) {
            PluginOffers(entries: host.offers ?? [], close: { host.offers = nil }) { host.offers = nil; review($0) }
        }
        .sheet(item: $configuring) { PluginSettings(host: host, package: $0) }
        .confirmationDialog("卸载「\(removing?.displayName ?? "")」？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { item in
            Button("卸载", role: .destructive) { store.uninstallPlugin(item.id) }
            Button("取消", role: .cancel) {}
        } message: { Text("会移除：\($0.provides.joined(separator: "、"))。\n\($0.keeps)\($0.external ? "" : "重新安装后恢复。")") }
    }

    private func choose() {
        let panel = NSOpenPanel()
        (panel.canChooseDirectories, panel.canChooseFiles) = (true, false)
        panel.prompt = "检查插件"
        panel.message = "选择 Claude Code 或 Codex 的插件文件夹，也可以选含 marketplace.json 的插件目录"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        review(url)
    }

    private func review(_ url: URL) {
        copying = true
        Task {
            defer { copying = false }
            do { try await store.pluginHost.review(url) } catch { store.warning = error.localizedDescription }
        }
    }

    /// A damaged package is not loaded, and can still be taken out.
    @ViewBuilder private func broken(_ host: PluginHost) -> some View {
        ForEach(host.problems.sorted { $0.key < $1.key }, id: \.key) { name, problem in
            HStack {
                Label("「\(name)」无法加载：\(problem)", systemImage: "exclamationmark.triangle").fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("移除") { do { try host.remove(name) } catch { store.warning = error.localizedDescription } }.buttonStyle(SoftButton())
            }
        }
    }

    @ViewBuilder private func section(_ title: String, _ items: [PluginManifest], installed: Bool) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("\(title) · \(items.count)").foregroundStyle(Palette.fine)
                ForEach(items) { row($0, installed: installed) }
            }
        }
    }

    private func row(_ item: PluginManifest, installed: Bool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            PluginIcon(symbol: item.symbol, file: item.icon).frame(width: 40, height: 40)
                .background(Palette.tan.opacity(0.7), in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(item.displayName).fontWeight(.semibold)
                    Text(item.version).scaledFont(.caption).foregroundStyle(Palette.fine)
                    if item.external { Text("外部").scaledFont(.caption).foregroundStyle(Palette.fine).help("从文件夹安装，不是 Myteam 自带的") }
                }
                Text(item.description).fixedSize(horizontal: false, vertical: true)
                Group {
                    Text("包含：" + (item.provides.isEmpty ? "没有页面或技能" : item.provides.joined(separator: "、"))).lineLimit(4)
                    Text("用到：" + (item.permissions.isEmpty ? "无额外权限" : item.permissionNames.joined(separator: "、")))
                    if let problem = store.pluginHost.trouble[item.id] { Text("没能读取页面：" + problem).foregroundStyle(.red) }
                }.scaledFont(.caption).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if let package = store.pluginHost.packages.first(where: { $0.name == item.id }) {
                Button("设置…") { configuring = package }.buttonStyle(SoftButton())
            }
            if installed {
                Button("卸载…") { removing = item }.buttonStyle(SoftButton()).accessibilityIdentifier("uninstall-\(item.id)")
            } else {
                Button("安装") { store.installPlugin(item.id) }.buttonStyle(SoftButton(strong: true)).accessibilityIdentifier("install-\(item.id)")
            }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.page, in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(store.settings.marketFocus == item.id ? Palette.blue : Palette.rule.opacity(0.4)) }
    }
}

private struct PluginIcon: View {
    let symbol: String
    let file: URL?
    var body: some View {
        if let image = file.flatMap(NSImage.init(contentsOf:)) {
            Image(nsImage: image).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 9)).accessibilityHidden(true)
        } else {
            Image(systemName: symbol).scaledFont(.system(size: 20)).frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Palette.tan.opacity(0.7), in: RoundedRectangle(cornerRadius: 9)).accessibilityHidden(true)
        }
    }
}

/// The plugins of a marketplace folder.
private struct PluginOffers: View {
    let entries: [PluginMarketplace.Entry]
    let close: () -> Void
    let choose: (URL) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("选择要安装的插件").scaledFont(.title3.bold())
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(entries) { item in
                        HStack(alignment: .top, spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name).fontWeight(.semibold)
                                if !item.summary.isEmpty { Text(item.summary).scaledFont(.caption).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true) }
                            }
                            Spacer(minLength: 8)
                            if let folder = item.folder { Button("选择") { choose(folder) }.buttonStyle(SoftButton()) }
                            else { Text("需从网上下载").scaledFont(.caption).foregroundStyle(Palette.fine) }
                        }
                    }
                }
            }.frame(height: 320)
            HStack { Spacer(); Button("取消", action: close).keyboardShortcut(.cancelAction) }
        }.padding(22).frame(width: 480).foregroundStyle(Palette.ink).background(Palette.paper)
    }
}

/// The public formats have no field for these, so the user decides. Everything starts off.
private struct PermissionToggles: View {
    let hosts: [String]
    @Binding var given: Set<PluginPackage.Permission>

    private static let meaning: [(PluginPackage.Permission, String)] = [
        (.network, "联网。它能读到的内容都可能被发送出去"),
        (.files, "读写主目录和外接磁盘里的文件。不含资源库和 .ssh 这类隐藏设置"),
        (.commands, "运行这台 Mac 上的命令行程序，受同样的限制"),
        (.screen, "查看屏幕内容"),
        (.input, "控制键盘和鼠标"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("允许它").fontWeight(.semibold)
            ForEach(Self.meaning, id: \.0) { item, text in
                Toggle(isOn: Binding(get: { given.contains(item) }, set: { if $0 { given.insert(item) } else { given.remove(item) } })) {
                    Text(text).fixedSize(horizontal: false, vertical: true)
                }.accessibilityIdentifier("allow-" + item.rawValue)
            }
            Text((hosts.isEmpty ? "" : "作者说明它要联网：\(hosts.joined(separator: "、"))。") + "不勾选时只能读写自己的数据文件夹。以后可以在「设置…」里改。")
                .scaledFont(.caption).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// What a package contains, before any of its code runs, and what the user allows it.
struct PluginReview: View {
    let store: AppStore
    let staged: PluginFolder.Staged
    @State private var given: Set<PluginPackage.Permission>

    init(store: AppStore, staged: PluginFolder.Staged) {
        (self.store, self.staged) = (store, staged)
        _given = State(initialValue: Set(staged.package.permissions))
    }

    var body: some View {
        let package = staged.package
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                PluginIcon(symbol: "puzzlepiece.extension", file: package.iconFile).frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(staged.replaces == nil ? "安装「\(package.displayName)」？" : "更新「\(package.displayName)」？").scaledFont(.title3.bold())
                    Text([staged.replaces.map { "\($0.version) → \(package.version)" } ?? package.version, package.format.rawValue + " 插件"].filter { !$0.isEmpty }.joined(separator: " · ")).foregroundStyle(Palette.fine)
                }
            }
            Text(package.summary).fixedSize(horizontal: false, vertical: true)
            if !package.servers.isEmpty {
                PermissionToggles(hosts: package.hosts, given: $given)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(package.servers, id: \.name) { Text("运行程序：" + PluginPackage.line($0.line, max: 300)) }
                    if !package.skills.isEmpty { Text("技能：" + package.skills.map { "/\(package.name):\($0.name)" }.joined(separator: "、")) }
                    if !package.skills.isEmpty { Text("发消息时写上技能名，它的说明会交给员工照做，按员工自己的权限执行。") }
                    if !package.unused.isEmpty { Text("Myteam 不会使用：" + package.unused.joined(separator: "、")) }
                    Text("标识 \(package.name) · \(staged.files) 个文件")
                }.scaledFont(.caption).foregroundStyle(Palette.fine).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 130).fixedSize(horizontal: false, vertical: true)
            Text("只安装你信任的插件。macOS 沙盒会限制它的程序，但不能保证拦住恶意程序。").scaledFont(.caption).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("取消") { store.pluginHost.cancelReview() }.keyboardShortcut(.cancelAction)
                Button(staged.replaces == nil ? "安装" : "更新") { store.installReviewed(permissions: Array(given)) }.buttonStyle(SoftButton(strong: true)).accessibilityIdentifier("confirm-install")
            }
        }.padding(22).frame(width: 480).foregroundStyle(Palette.ink).background(Palette.paper)
    }
}

private struct PluginSettings: View {
    let host: PluginHost
    let package: PluginPackage
    @State private var values: [String: String]
    @State private var keys: [String: String] = [:]
    @State private var problem: String?
    @State private var given: Set<PluginPackage.Permission>
    @Environment(\.dismiss) private var dismiss

    init(host: PluginHost, package: PluginPackage) {
        (self.host, self.package) = (host, package)
        let saved = host.values(of: package)
        _values = State(initialValue: Dictionary(package.settings.filter { !$0.sensitive }.map { ($0.id, saved[$0.id] ?? $0.fallback ?? "") }) { $1 })
        _given = State(initialValue: Set(package.permissions))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("\(package.displayName)设置").scaledFont(.title3.bold())
            if !package.settings.isEmpty {
                Form {
                    ForEach(package.settings) { item in
                        field(item)
                        Text(item.detail).scaledFont(.caption).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if !package.servers.isEmpty { PermissionToggles(hosts: package.hosts, given: $given) }
            if let problem { Text(problem).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    do { try host.save(values, keys: keys, permissions: Array(given), for: package); dismiss() } catch { problem = error.localizedDescription }
                }.buttonStyle(SoftButton(strong: true))
            }
        }.padding(22).frame(width: 460).foregroundStyle(Palette.ink).background(Palette.paper)
    }

    @ViewBuilder private func field(_ item: PluginPackage.Setting) -> some View {
        let title = item.title + (item.required ? "（必填）" : ""), value = binding($values, item.id)
        if item.sensitive {
            SecureField(title, text: binding($keys, item.id), prompt: Text(host.hasKey(item, of: package) ? "已保存，留空不变" : "存入 macOS 钥匙串"))
        } else if !item.choices.isEmpty {
            Picker(title, selection: value) {
                if !item.choices.contains(value.wrappedValue) { Text("请选择").tag(value.wrappedValue) }
                ForEach(item.choices, id: \.self) { Text($0).tag($0) }
            }
        } else {
            switch item.kind {
            case .string, .number: TextField(title, text: value)
            case .boolean: Toggle(title, isOn: Binding(get: { value.wrappedValue == "true" }, set: { value.wrappedValue = $0 ? "true" : "false" }))
            case .directory, .file:
                LabeledContent(title) {
                    HStack {
                        Text(value.wrappedValue.isEmpty ? "未选择" : value.wrappedValue).lineLimit(1).truncationMode(.middle)
                        Button("选择…") { pick(item, value) }.buttonStyle(SoftButton())
                    }
                }.help("插件可以读写你选的位置")
            }
        }
    }

    private func pick(_ item: PluginPackage.Setting, _ value: Binding<String>) {
        let panel = NSOpenPanel()
        (panel.canChooseDirectories, panel.canChooseFiles) = (item.kind == .directory, item.kind == .file)
        panel.message = "插件可以读写你选的位置"
        if panel.runModal() == .OK, let url = panel.url { value.wrappedValue = url.path }
    }

    private func binding(_ all: Binding<[String: String]>, _ id: String) -> Binding<String> {
        Binding(get: { all.wrappedValue[id] ?? "" }, set: { all.wrappedValue[id] = $0 })
    }
}

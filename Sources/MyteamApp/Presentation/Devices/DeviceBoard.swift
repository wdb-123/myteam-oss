import MyteamDevices
import SwiftUI
import MyteamCore

/// One card per machine, with its logins. Passwords are shown to the user only; members see the cards without them.
struct DeviceBoard: View {
    let store: AppStore
    @State private var query = ""
    @State private var onlyWithLogin = false
    @State private var shown: [UUID: String] = [:]
    @State private var copied: UUID?
    @State private var editing: DeviceCard?
    @State private var binding: Credential?
    @State private var adding: String?
    @State private var code: String?
    @State private var entering = false
    @State private var entered = ""
    private var devices: DeviceStore { store.devices }
    private var allShown: Bool { !shown.isEmpty }

    var body: some View {
        let words = query.lowercased()
        let cards = devices.cards.filter { card in
            let logins = devices.placed[card.id] ?? []
            return (!onlyWithLogin || logins.contains { $0.kind == .password }) && (words.isEmpty || card.text.lowercased().contains(words) || logins.contains { $0.user.lowercased().contains(words) || $0.note.lowercased().contains(words) })
        }
        let loose = onlyWithLogin && words.isEmpty ? [] : devices.loose.filter { words.isEmpty || ($0.place + $0.user + $0.note + $0.kind.rawValue).lowercased().contains(words) }
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                TextField("搜索设备、地址、用途", text: $query).textFieldStyle(.roundedBorder).frame(minWidth: 120)
                if allShown {
                    Button("隐藏密码") { shown = [:] }.buttonStyle(SoftButton())
                }
                if devices.busy || devices.loading { ProgressView().controlSize(.small) }
                Button(devices.started ? "检查更新" : "开始收集") { Task { await devices.collect() } }.buttonStyle(SoftButton(strong: !devices.started)).disabled(devices.busy || !store.live)
                    .help("从三个软件的会话和这台 Mac 的连接配置里找设备、账号和密码。全部在本机完成。")
                Menu {
                    Toggle("只看有密码的", isOn: $onlyWithLogin)
                    Divider()
                    if !allShown {
                        Button("显示全部密码") { Task { shown = await devices.secrets() } }.disabled(devices.items.isEmpty)
                    }
                    Button("添加密码…") { adding = "" }
                    Button("恢复码…") { Task { code = await devices.code() } }.disabled(!devices.started)
                    if let folder = devices.project?.appendingPathComponent(DeviceCard.folder), !devices.cards.isEmpty {
                        Button("在访达中打开卡片文件夹") { NSWorkspace.shared.open(folder) }
                    }
                } label: {
                    Label(onlyWithLogin ? "只看有密码的" : "更多", systemImage: onlyWithLogin ? "line.3.horizontal.decrease.circle.fill" : "ellipsis.circle")
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("设备筛选、密码与恢复码")
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 10) {
                    let passwords = devices.items.filter { $0.kind == .password }
                    Text("\(devices.cards.count) 台设备 · \(passwords.count) 个密码 · \(devices.items.count { $0.kind == .key }) 把钥匙")
                    if let keeper = store.workspace.deviceKeeper {
                        Text("由\(keeper.shortName)维护").lineLimit(1).truncationMode(.middle).help(keeper.title)
                    }
                    Spacer(minLength: 0)
                    if devices.needsCode { Button("输入恢复码") { entered = ""; entering = true }.buttonStyle(.link).fixedSize() }
                }
                if devices.busy { Text("正在本机查找，约需一分钟") }
                if let message = devices.message { Text(message).foregroundStyle(Palette.blue).lineLimit(2).help(message) }
            }.scaledFont(.callout).foregroundStyle(Palette.fine)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if devices.loading && devices.cards.isEmpty { Text("正在读取设备卡片…").foregroundStyle(Palette.fine) }
                    else if devices.cards.isEmpty && devices.items.isEmpty {
                        Text("还没有设备卡片。点「开始收集」，会从你的会话和连接配置里找出设备、账号和密码。").foregroundStyle(Palette.fine).frame(maxWidth: .infinity).padding(.top, 50)
                    } else if cards.isEmpty && loose.isEmpty {
                        Text("没有符合条件的设备。").foregroundStyle(Palette.fine).frame(maxWidth: .infinity).padding(.top, 50)
                    }
                    if !cards.isEmpty {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 330), spacing: 10, alignment: .top)], alignment: .leading, spacing: 10) {
                            ForEach(cards) { card in Scope { panel(card) } }
                        }.padding(2)
                    }
                    if !loose.isEmpty {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            Text("没有对上设备的 \(loose.count) 项").fontWeight(.semibold)
                            ForEach(loose) { item in Scope { login(item, placed: false) } }
                        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).RPGFrame(Palette.page).padding(2)
                    }
                }
            }
        }
        .disabled(devices.loading)
        .task(id: store.running) { await store.loadDevices() }
        .onChange(of: store.live) {
            shown = [:]
            code = nil
            entered = ""
            Task { await store.loadDevices() }
        }
        .onDisappear { shown = [:] }
        .sheet(item: $binding) { LoginBinding(devices: devices, item: $0) }
        .sheet(item: $editing) { DeviceEditor(devices: devices, card: $0) }
        .sheet(isPresented: Binding(get: { adding != nil }, set: { if !$0 { adding = nil } })) { PasswordForm(devices: devices, place: adding ?? "") }
        .sheet(isPresented: Binding(get: { code != nil }, set: { if !$0 { code = nil } })) { recovery }
        .alert("输入恢复码", isPresented: $entering) {
            TextField("恢复码", text: $entered)
            Button("取消", role: .cancel) {}
            Button("确定") { let text = entered; entered = ""; Task { _ = await devices.enter(text) } }
        } message: { Text("换电脑或重装系统后，用它打开以前保存的密码。") }
    }

    private func panel(_ card: DeviceCard) -> some View {
        let logins = devices.placed[card.id] ?? []
        let hidden: Set<String> = ["状态", "用途", "地址", "登录名", "连接名", "钥匙"]
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Image(systemName: "server.rack")
                Text(card.name).scaledFont(.system(size: 14, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if !card["状态"].isEmpty { Text(card["状态"]).scaledFont(.caption).foregroundStyle(Palette.fine).lineLimit(1) }
                Menu {
                    Button("编辑卡片…") { editing = card }
                    Button("添加密码…") { adding = card.places.first ?? "" }
                    Button("打开文件") { NSWorkspace.shared.open(card.file) }
                } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("\(card.name) 的操作")
            }
            Text(card["用途"].isEmpty ? "用途还没写" : card["用途"]).foregroundStyle(card["用途"].isEmpty ? Palette.fine : Palette.ink).lineLimit(2)
            line("地址", card.places.joined(separator: "、"))
            line("登录名", card["登录名"])
            if card.names.count > 1 || card.names.first != card.name.lowercased() { line("连接名", card["连接名"]) }
            ForEach(Array(card.fields.filter { !hidden.contains($0.name) && !$0.value.isEmpty }.enumerated()), id: \.offset) { _, field in line(field.name, field.value) }
            if card.exposed { Label("文件里像是写了密码，请改用「添加密码」并从文件里删掉", systemImage: "exclamationmark.triangle").scaledFont(.caption).foregroundStyle(alertOrange) }
            if !logins.isEmpty { Divider(); ForEach(logins) { login($0, placed: true) } }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).RPGFrame(Palette.page)
    }

    @ViewBuilder private func line(_ name: String, _ value: String) -> some View {
        if !value.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(name).foregroundStyle(Palette.fine).frame(width: 46, alignment: .leading)
                Text(value).textSelection(.enabled).lineLimit(2)
            }.scaledFont(.callout)
        }
    }

    private func login(_ item: Credential, placed: Bool) -> some View {
        let count = devices.shared(item)
        let title = item.kind == .key ? item.host : placed ? (item.user.isEmpty ? "密码" : item.user) : [item.user, item.place].filter { !$0.isEmpty }.joined(separator: "@")
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Image(systemName: item.kind == .key ? "key" : item.kind == .password ? "lock" : "link").foregroundStyle(Palette.fine).frame(width: 16)
                Text(title.isEmpty ? item.kind.rawValue : title).lineLimit(1).truncationMode(.middle).help(title)
                if item.kind != .key {
                    Text(verbatim: shown[item.id] ?? "••••••••").scaledFont(.system(size: 13, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                        .strikethrough(item.state == .old).textSelection(.enabled).layoutPriority(1)
                }
                Spacer(minLength: 4)
                if item.kind != .key {
                    Button { if shown[item.id] != nil { shown[item.id] = nil } else { Task { shown[item.id] = await devices.secret(of: item) } } } label: { Image(systemName: shown[item.id] == nil ? "eye" : "eye.slash") }
                        .buttonStyle(.borderless).help("显示或隐藏").accessibilityLabel("显示或隐藏 \(title) 的密码")
                }
                Button {
                    Task {
                        guard let secret = await devices.secret(of: item) else { return }
                        DeviceClipboard.copy(secret)
                        copied = item.id
                        try? await Task.sleep(for: .seconds(2))
                        if copied == item.id { copied = nil }
                    }
                } label: { Image(systemName: copied == item.id ? "checkmark" : "doc.on.doc") }.buttonStyle(.borderless).help("复制，一分钟后从剪贴板清除").accessibilityLabel("复制 \(title) 的\(item.kind.rawValue)")
                Menu {
                    if item.kind == .password {
                        Button("编辑 SSH 账号和地址…") { binding = item }
                    }
                    if item.state != .kept { Button("确认在用") { devices.change(item) { $0.state = .kept } } }
                    if item.state != .old { Button("已停用") { devices.change(item) { $0.state = .old } } }
                    if item.kind != .key {
                        Button("这不是密码") { shown[item.id] = nil; devices.change(item) { $0.state = .ignored } }
                        Menu("归到设备") {
                            ForEach(devices.cards) { card in
                                if let place = card.places.first { Button(card.name) { move(item, to: place) } }
                            }
                        }
                    }
                } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("更多")
            }
            HStack(spacing: 8) {
                if item.kind != .key || item.state == .old { Text(item.state.rawValue).foregroundStyle(item.state == .found ? alertOrange : Palette.fine) }
                if let seen = item.seen { HStack(spacing: 3) { Text(item.kind == .key ? "文件日期" : "最近提到"); Text(seen, format: .dateTime.year().month().day()) } }
                if count > 1 { Text("同一密码用在 \(count) 处").foregroundStyle(alertOrange) }
                if let title = item.sources.last?.title, item.kind != .key { Text(title).lineLimit(1).help(item.sources.map(\.title).joined(separator: "\n")) }
            }.scaledFont(.caption).foregroundStyle(Palette.fine).padding(.leading, 24)
        }
    }
    private func move(_ item: Credential, to place: String) {
        let parts = place.split(separator: ":").map(String.init)
        devices.change(item) { ($0.host, $0.port) = (parts[0], parts.count == 2 ? parts[1] : "22") }
    }

    private var recovery: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("恢复码").scaledFont(.title3.weight(.semibold))
            Text("换电脑、重装系统或钥匙串丢失时，只有它能打开保存的密码。请抄在纸上，或存进你自己的密码软件。不要发给任何人，也不要发到聊天里。").fixedSize(horizontal: false, vertical: true)
            Text(code ?? "").scaledFont(.system(size: 16, design: .monospaced)).textSelection(.enabled).padding(12).frame(maxWidth: .infinity, alignment: .leading).RPGFrame(Palette.page)
            HStack { Button("复制") { if let code { DeviceClipboard.copy(code) } }.buttonStyle(SoftButton()); Spacer(); Button("已经存好") { code = nil }.buttonStyle(SoftButton(strong: true)).keyboardShortcut(.defaultAction) }
        }.padding(20).frame(width: 460).foregroundStyle(Palette.ink).background(Palette.canvas)
    }
}

private struct DeviceEditor: View {
    let devices: DeviceStore
    let card: DeviceCard
    @Environment(\.dismiss) private var dismiss
    @State private var values: [String: String] = [:]
    private let names = ["用途", "状态", "配置", "地址", "登录名"]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(card.name).scaledFont(.title3.weight(.semibold))
            Form { ForEach(names, id: \.self) { name in TextField(name, text: Binding(get: { values[name] ?? card[name] }, set: { values[name] = $0 })) } }
            if !card.notes.isEmpty { ScrollView { MarkdownReply(card.notes).equatable().frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 200) }
            Text("卡片会被员工读到，不要在这里写密码。").scaledFont(.caption).foregroundStyle(Palette.fine)
            HStack {
                Button("打开文件") { NSWorkspace.shared.open(card.file) }.buttonStyle(SoftButton())
                Spacer()
                Button("取消") { dismiss() }.buttonStyle(SoftButton()).keyboardShortcut(.cancelAction)
                Button("保存") { devices.save(card, names.compactMap { name in values[name].map { (name, $0) } }); dismiss() }.buttonStyle(SoftButton(strong: true)).keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 480).foregroundStyle(Palette.ink).background(Palette.canvas)
    }
}

private struct LoginBinding: View {
    let devices: DeviceStore
    let item: Credential
    @State private var endpoint = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let request = DeviceRequest(endpoint: endpoint, check: .login)
        VStack(alignment: .leading, spacing: 12) {
            Text("编辑 SSH 账号和地址").scaledFont(.headline)
            TextField("用户名@主机:端口", text: $endpoint).textFieldStyle(.roundedBorder)
            Text("例如 ops@gpu.local:22。只修改这条密码对应的登录目标。技术员工仍需你逐次批准。")
                .scaledFont(.callout).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
            if let message = devices.message { Text(message).foregroundStyle(alertOrange) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    guard let request, devices.items.contains(item) else { return }
                    devices.message = nil
                    devices.change(item) {
                        ($0.user, $0.host, $0.port) = (request.user, request.host, String(request.port))
                    }
                    if devices.message == nil { dismiss() }
                }.keyboardShortcut(.defaultAction).disabled(request == nil || !devices.items.contains(item))
            }
        }.padding(20).frame(width: 420)
        .onAppear { endpoint = item.user + "@" + item.place }
    }
}

private struct PasswordForm: View {
    let devices: DeviceStore
    @State var place: String
    @Environment(\.dismiss) private var dismiss
    @State private var user = ""
    @State private var value = ""
    @State private var kind = Credential.Kind.password

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("添加密码").scaledFont(.title3.weight(.semibold))
            Form {
                Picker("类型", selection: $kind) { ForEach([Credential.Kind.password, .token, .link], id: \.self) { Text($0.rawValue).tag($0) } }
                TextField("设备地址或网站", text: $place, prompt: Text("10.0.0.2:22"))
                TextField("登录名", text: $user)
                SecureField("密码", text: $value)
            }
            if let message = devices.message { Text(message).scaledFont(.callout).foregroundStyle(alertOrange) }
            Text("加密存在这台 Mac，员工和 AI 看不到。").scaledFont(.caption).foregroundStyle(Palette.fine)
            HStack {
                Spacer()
                Button("取消") { dismiss() }.buttonStyle(SoftButton()).keyboardShortcut(.cancelAction)
                Button("保存") { Task { if await devices.add(value, kind: kind, place: place, user: user) { dismiss() } } }.buttonStyle(SoftButton(strong: true)).keyboardShortcut(.defaultAction).disabled(value.isEmpty)
            }
        }.padding(20).frame(width: 420).foregroundStyle(Palette.ink).background(Palette.canvas)
    }
}

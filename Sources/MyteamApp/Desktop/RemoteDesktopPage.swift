import SwiftUI
import MyteamCore
import MyteamDesktop

extension AppStore {
    /// `/desktop [名称]` opens the mode; the same command closes it.
    func toggleRemoteDesktop(_ query: String) {
        if let open = remoteDesktop {
            open.close()
            remoteDesktop = nil
            return
        }
        let mode = RemoteDesktopMode()
        remoteDesktop = mode
        if let target = RemoteDesktopMode.match(query, in: RemoteDesktopMode.profiles) { mode.open(target) }
    }
    func closeRemoteDesktop() {
        remoteDesktop?.close()
        remoteDesktop = nil
    }
}

/// Live remote screen on the left, the operator chat and action log on the right.
struct RemoteDesktopPage: View {
    let store: AppStore
    @Bindable var mode: RemoteDesktopMode
    @State private var draft = ""
    @State private var settings = false
    @FocusState private var typing: Bool

    var body: some View {
        Group {
            if let profile = mode.profile {
                HStack(spacing: 0) {
                    screen(profile).frame(maxWidth: .infinity, maxHeight: .infinity)
                    Divider()
                    conversation.frame(width: 380).background(Palette.paper)
                }
            } else { picker }
        }
        .background(Palette.canvas)
        .onChange(of: mode.agent?.entries.count ?? 0) { mode.speakNew() }
    }

    // MARK: Picker

    private var picker: some View {
        let list = RemoteDesktopMode.profiles
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("远程桌面模式 · 选一台电脑").font(.title3.weight(.semibold))
                Spacer()
                Button("关闭") { store.closeRemoteDesktop() }.buttonStyle(SoftButton())
            }
            Text("AI 用你自己 GPU 上的本地模型看屏幕、点鼠标、打字。你随时可以在画面上点一下接管，或按停止。")
                .foregroundStyle(Palette.fine)
            if list.isEmpty {
                Text("还没有电脑。请先在「电脑」页添加并配对。").foregroundStyle(Palette.fine)
            }
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(list) { profile in
                        let usable = RemoteDesktopMode.paired(profile)
                        Button { mode.open(profile) } label: {
                            HStack {
                                Image(systemName: "desktopcomputer")
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(profile.name.isEmpty ? profile.host : profile.name).fontWeight(.medium)
                                    Text(usable ? "\(profile.user)@\(profile.host)" : "未配对，先在「电脑」页配对")
                                        .font(.caption).foregroundStyle(Palette.fine)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").foregroundStyle(Palette.fine)
                            }
                            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                            .background(Palette.page, in: RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain).disabled(!usable).opacity(usable ? 1 : 0.5)
                    }
                }
            }
        }
        .padding(24).frame(maxWidth: 620).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // MARK: Screen

    private func screen(_ profile: DesktopProfile) -> some View {
        let session = mode.session
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "desktopcomputer")
                Text(profile.name.isEmpty ? profile.host : profile.name).fontWeight(.semibold)
                if let phase = mode.agent?.phase { PhaseChip(phase: phase) }
                Spacer()
                if session.control || mode.agent?.phase.isPaused == true {
                    Button("继续让 AI 做") { mode.resume() }.buttonStyle(SoftButton())
                } else {
                    Button("接管") { mode.takeOver() }.buttonStyle(SoftButton()).disabled(session.frame == nil)
                }
                Button("停止") { mode.agent?.stop() }.buttonStyle(SoftButton())
                    .disabled(!(mode.agent?.phase.busy ?? false) && mode.agent?.pending == nil)
                Button { settings.toggle() } label: { Image(systemName: "gearshape") }
                    .buttonStyle(.borderless).help("本地模型设置")
                    .popover(isPresented: $settings) { ModelSettings(mode: mode) }
                Button { store.closeRemoteDesktop() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless).help("退出远程桌面模式（或再输入 /desktop）")
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            Divider()
            ZStack {
                Color.black
                if let image = session.frame {
                    DesktopViewport(session: session, frame: image, control: session.control)
                } else if let error = session.error {
                    VStack(spacing: 10) {
                        Text(error).foregroundStyle(.white).multilineTextAlignment(.center)
                        Button("重新连接") { mode.open(profile) }.buttonStyle(SoftButton())
                    }.padding(30)
                } else {
                    VStack(spacing: 12) {
                        ProgressView().controlSize(.small)
                        Text(session.phase.isEmpty ? "正在连接…" : session.phase).foregroundStyle(.white.opacity(0.8))
                    }
                }
            }
            HStack(spacing: 12) {
                if session.frame != nil && !session.mayControl {
                    Label("远端只允许查看。请在「电脑」页用配对直连，并确认远端装了 libXtst。", systemImage: "eye")
                        .foregroundStyle(.orange)
                } else if session.control {
                    Text("你在操作远程电脑。按 Esc 交还，或点「继续让 AI 做」。")
                } else {
                    Text("在画面上点一下或按键，AI 立即暂停，由你接管。")
                }
                Spacer()
                if let agent = mode.agent {
                    if let seconds = agent.lastStepSeconds { Text(String(format: "上一步思考 %.1f 秒", seconds)) }
                    Text("已执行 \(agent.steps) 步")
                }
            }
            .font(.caption).foregroundStyle(Palette.fine).padding(.horizontal, 12).padding(.vertical, 7)
        }
    }

    // MARK: Conversation

    private var conversation: some View {
        VStack(spacing: 0) {
            HStack {
                Text("和 AI 说").fontWeight(.semibold)
                Spacer()
                Toggle("朗读", isOn: $mode.speak).toggleStyle(.switch).controlSize(.mini)
                if let profile = mode.profile {
                    Button { NSWorkspace.shared.open(RemoteDesktopMode.logFolder(profile).deletingLastPathComponent()) } label: {
                        Image(systemName: "folder")
                    }.buttonStyle(.borderless).help("打开动作记录和截图")
                }
            }.padding(12)
            Divider()
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        if mode.agent?.entries.isEmpty ?? true {
                            Text(mode.setupError ?? "告诉 AI 要在这台电脑上做什么，例如「打开浏览器搜索 vLLM 文档」。说话可以用 Mac 自带的听写。")
                                .foregroundStyle(mode.setupError == nil ? Palette.fine : .red).font(.callout)
                        }
                        ForEach(mode.agent?.entries ?? []) { entry in EntryRow(entry: entry) }
                        Color.clear.frame(height: 1).id("end")
                    }.padding(12)
                }
                .onChange(of: mode.agent?.entries.count ?? 0) { reader.scrollTo("end", anchor: .bottom) }
            }
            if let agent = mode.agent { status(agent) }
            Divider()
            HStack(spacing: 8) {
                TextField("说点什么，AI 做到一半也会马上听", text: $draft, axis: .vertical)
                    .textFieldStyle(.plain).lineLimit(1...4).focused($typing)
                    .onSubmit(submit)
                Button("发送", action: submit).buttonStyle(SoftButton())
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty || mode.agent == nil)
            }.padding(12)
        }
    }

    @ViewBuilder private func status(_ agent: RemoteOperator) -> some View {
        switch agent.phase {
        case .confirming(let reason):
            VStack(alignment: .leading, spacing: 8) {
                Label("需要你确认", systemImage: "exclamationmark.shield").fontWeight(.semibold)
                Text(reason)
                if let step = agent.pending {
                    Text(step.action.label).font(.callout.monospaced())
                    if !step.intent.isEmpty { Text("AI 的说明：\(step.intent)").font(.callout).foregroundStyle(Palette.fine) }
                }
                HStack {
                    Button("允许这一步") { agent.approve() }.buttonStyle(SoftButton())
                    Button("不要") { agent.decline() }.buttonStyle(SoftButton())
                }
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Color.orange.opacity(0.12))
        case .asking(let text), .done(let text), .failed(let text), .paused(let text):
            Text(text).font(.callout).padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.tan.opacity(0.5))
        default: EmptyView()
        }
    }

    private func submit() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let agent = mode.agent else { return }
        if RemoteDesktopMode.command(text) != nil { draft = ""; store.closeRemoteDesktop(); return }
        draft = ""
        if mode.session.control { mode.session.releaseControl() }
        agent.tell(text)
        typing = true
    }
}

private struct PhaseChip: View {
    let phase: OperatorPhase
    var body: some View {
        let color: Color = switch phase {
        case .thinking, .acting: .green
        case .confirming, .asking: .orange
        case .failed: .red
        default: Palette.fine
        }
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(phase.label).font(.caption)
        }
        .padding(.horizontal, 8).padding(.vertical, 3).background(color.opacity(0.12), in: Capsule())
    }
}

private struct EntryRow: View {
    let entry: OperatorEntry
    var body: some View {
        switch entry.kind {
        case .owner(let text):
            Text(text).padding(8).background(Palette.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                .frame(maxWidth: .infinity, alignment: .trailing).textSelection(.enabled)
        case .say(let text):
            Text(text).padding(8).background(Palette.page, in: RoundedRectangle(cornerRadius: 8)).textSelection(.enabled)
        case .note(let text):
            Text(text).font(.caption).foregroundStyle(Palette.fine)
        case .action(let label, let intent, let confirmed):
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: confirmed ? "checkmark.shield" : "cursorarrow.click")
                    Text(label).font(.caption.monospaced())
                    Spacer()
                    Text(entry.date, style: .time).font(.caption2).foregroundStyle(Palette.fine)
                }
                if !intent.isEmpty { Text(intent).font(.caption).foregroundStyle(Palette.fine) }
                HStack(spacing: 6) {
                    Shot(url: entry.before)
                    Shot(url: entry.after)
                }
            }
            .padding(8).background(Palette.canvas, in: RoundedRectangle(cornerRadius: 6))
        }
    }
}

/// Small thumbnail; opens the full screenshot in Preview.
private struct Shot: View {
    let url: URL?
    @State private var image: NSImage?
    var body: some View {
        if let url {
            Button { NSWorkspace.shared.open(url) } label: {
                Group {
                    if let image { Image(nsImage: image).resizable().aspectRatio(contentMode: .fit) }
                    else { Color.gray.opacity(0.15) }
                }.frame(width: 96, height: 60).clipShape(RoundedRectangle(cornerRadius: 4))
            }
            .buttonStyle(.plain)
            .task(id: url) { image = await Task.detached { NSImage(contentsOf: url) }.value }
        }
    }
}

private struct ModelSettings: View {
    let mode: RemoteDesktopMode
    @State private var endpoint = RemoteDesktopMode.Settings.endpointValue
    @State private var model = RemoteDesktopMode.Settings.modelValue
    @State private var token = ""
    @State private var note: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("本地模型").font(.headline)
            Text("填你自己 GPU 上的 OpenAI 兼容服务（vLLM、SGLang、Ollama）。只接受本机、局域网或 HTTPS 地址，不调用任何付费接口。")
                .font(.caption).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
            TextField("地址，如 http://127.0.0.1:8000/v1", text: $endpoint)
            TextField("模型名，如 holo4-35b-a3b（与 --served-model-name 一致）", text: $model)
            SecureField("访问口令（服务设了 --api-key 才填，存在钥匙串）", text: $token)
            if let note { Text(note).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("保存并重新开始") {
                    do {
                        _ = try LocalOperatorModel(base: endpoint, model: model)
                        UserDefaults.standard.set(endpoint, forKey: RemoteDesktopMode.Settings.endpoint)
                        UserDefaults.standard.set(model, forKey: RemoteDesktopMode.Settings.model)
                        if !token.isEmpty { try OperatorToken.save(token, for: endpoint) }
                        note = nil
                        mode.start()
                    } catch { note = error.localizedDescription }
                }.buttonStyle(SoftButton())
            }
        }
        .textFieldStyle(.roundedBorder).padding(16).frame(width: 380)
    }
}

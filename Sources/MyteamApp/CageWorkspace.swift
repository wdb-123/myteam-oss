import AppKit
import SwiftUI
import MyteamCore

/// Lives inside the computer directory. No VM activity on ordinary navigation.
struct CageWorkspace: View {
    @State private var expanded = false
    @State private var state: CageRuntime.State?
    @State private var activity: Task<Void, Never>?
    @State private var progress = ""
    @State private var issue = ""

    init(initialState: CageRuntime.State? = nil) {
        _expanded = State(initialValue: initialState != nil)
        _state = State(initialValue: initialState)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "shippingbox").font(.title2).foregroundStyle(Palette.blue)
                    .frame(width: 38, height: 38).background(Palette.blue.opacity(0.09), in: RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Claude Code 虚拟环境").font(.headline)
                    Text("Cage · 在本机 Debian 虚拟机中运行").font(.callout).foregroundStyle(Palette.fine)
                }
                Spacer()
                Button(expanded ? "收起" : "连接设置") {
                    expanded.toggle()
                    if expanded { perform() }
                }.buttonStyle(SoftButton(strong: !expanded))
                    .disabled(activity != nil).accessibilityIdentifier("cage-settings")
            }
            if expanded {
                Divider()
                if let state, state.step != .install {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 118), alignment: .leading)], spacing: 8) {
                        mark("本机虚拟化", state.virtualization)
                        mark("Cage 解锁", state.unlocked)
                        mark("虚拟机", state.guest)
                        mark("网络", state.online)
                        mark("Claude Code", state.step == .connected)
                    }.font(.callout)
                }
                if activity != nil {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(progress)
                        Spacer()
                        Button("取消等待") { activity?.cancel() }.buttonStyle(SoftButton())
                    }
                } else {
                    Text(issue.isEmpty ? state?.message ?? "请检查环境状态。" : issue)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    HStack {
                        Button("重新检查") { perform() }.buttonStyle(SoftButton())
                        Spacer()
                        if let step = state?.step {
                            if step == .install {
                                Link("下载 Cage 完整版", destination: URL(string: "https://github.com/Lee-xeo/Claude-Cage/releases")!)
                            } else {
                                Button(actionLabel(step)) { perform(step) }.buttonStyle(SoftButton(strong: true))
                            }
                        }
                    }
                }
                Text("Cage 本机账户用于解锁环境，可选「记住我」或在支持的设备上使用 Touch ID。Claude 授权在 Cage 内完成。")
                    .font(.caption).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
                Text("在聊天模型或员工「执行工具」里选 Claude Code，即通过 Cage 运行。聊天使用专用空目录，同一环境内的项目共用系统和账号。")
                    .font(.caption).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
            }
        }
        .foregroundStyle(Palette.ink).card()
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if expanded && activity == nil { perform() }
        }
        .onDisappear { activity?.cancel() }
    }

    private func mark(_ name: String, _ done: Bool) -> some View {
        Label(name, systemImage: done ? "checkmark.circle.fill" : "circle")
            .foregroundStyle(done ? Palette.blue : Palette.fine)
            .accessibilityValue(done ? "已验证" : "待验证")
    }

    private func actionLabel(_ step: CageRuntime.Step) -> String {
        switch step {
        case .configure: "打开 Cage 设置"
        case .unlock: "去 Cage 解锁"
        case .network: "查看网络设置"
        case .start: "启动虚拟机"
        case .login: "登录 Claude Code"
        case .connected: "打开隔离工作台"
        default: "打开 Cage"
        }
    }

    private func perform(_ action: CageRuntime.Step? = nil) {
        guard activity == nil else { return }
        progress = switch action {
        case .login: "请在 Cage 浏览器完成 Claude 授权…"
        case .start: "正在启动虚拟机，首次安装请查看 Cage…"
        case nil: "正在检查本机环境与登录状态…"
        default: "正在打开 Cage…"
        }
        issue = ""
        activity = Task { @MainActor in
            defer { activity = nil }
            guard let runtime = CageRuntime.locate() else { state = .missing; return }
            do {
                switch action {
                case .login, .start:
                    if let action { state = try await runtime.advance(action) }
                case nil:
                    state = try await runtime.inspect()
                default:
                    let app = try await runtime.verifiedApp()
                    try Task.checkCancellation()
                    _ = try await NSWorkspace.shared.openApplication(at: app, configuration: .init())
                }
            } catch is CancellationError {
                state = nil
                issue = "已取消等待。请重新检查 Cage 的实际状态。"
            } catch {
                state = nil
                issue = error.localizedDescription
            }
        }
    }
}

import CoreImage.CIFilterBuiltins
import SwiftUI
import MyteamCore

/// 「设置 → 账号」：用邮箱验证码登录 Myteam 账号（和官网同一个），并控制是否发送启动统计。
struct AccountPanel: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(UsageReporter.enabledKey) private var usageStats = true
    @State private var user: AccountUser?
    @State private var emailEnabled = false
    @State private var showCode = false
    @State private var sessionProblem = false
    @State private var email = ""
    @State private var name = ""
    @State private var code = ""
    @State private var codeSent = false
    @State private var resendIn = 0
    @State private var working = false
    @State private var message: String?
    @State private var checking = true
    @State private var needsAccess = false
    @State private var confirmingDelete = false
    @State private var deleteEmail = ""
    private let api = AccountAPI()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("连接 iPhone").font(.title2.weight(.semibold))
                Text("手机扫码或输入配对码，在这台 Mac 确认一次。无需邮箱。").foregroundStyle(Palette.fine)
            }
            if checking {
                ProgressView().controlSize(.small)
            } else if needsAccess {
                Text("钥匙串尚未允许访问。点击下方按钮，在系统窗口核对「Myteam 登录和手机遥控」后授权。已有配对会保留，无需重新扫码。").foregroundStyle(Palette.fine)
                Button("授权并恢复") { Task { await refresh(authorize: true) } }
                    .disabled(working)
            } else if let user {
                RemoteSection(showCode: $showCode)
                if !user.email.isEmpty {
                    Divider()
                    signedIn(user)
                } else {
                    Button("退出设备会话并解除配对", role: .destructive) { confirmingDelete = true }
                        .buttonStyle(.link).disabled(working)
                        .confirmationDialog("解除所有手机配对？下次需要重新扫码。", isPresented: $confirmingDelete) {
                            Button("解除并退出", role: .destructive) { Task { await signOut() } }
                        }
                }
            } else if sessionProblem {
                Button("重试连接") { Task { await refresh() } }
            } else {
                Button { Task { await startPairing() } } label: {
                    Label("开启遥控并配对 iPhone", systemImage: "qrcode")
                }.buttonStyle(.borderedProminent).disabled(working)
                Text("允许后，手机可查看对话和资料、派发任务。桌面查看需要单独开启。").font(.callout).foregroundStyle(Palette.fine)
                if emailEnabled {
                    DisclosureGroup("已有邮箱账号登录") { signIn.padding(.top, 8) }.disabled(working)
                }
            }
            Divider()
            Toggle(isOn: $usageStats) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("发送使用统计").fontWeight(.semibold)
                    Text("登录后，每次启动发送应用版本、macOS 版本、芯片类型和随机安装编号，用来统计活跃用户和版本分布。不发送聊天、任务、项目文件或 AI 工具账号。")
                        .font(.callout).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let message {
                Text(message).font(.callout).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Text(api.server.host() ?? "").font(.caption).foregroundStyle(Palette.fine).help(api.server.absoluteString)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(width: 460)
        .task { await refresh() }
    }

    private func signedIn(_ user: AccountUser) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            account(user)
            if confirmingDelete {
                VStack(alignment: .leading, spacing: 8) {
                    Text("注销后账号和登录状态立即删除，官网也会退出登录。匿名统计会保留但不再关联你的邮箱。无法撤销。")
                        .font(.callout).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
                    TextField("输入 \(user.email) 确认", text: $deleteEmail).textFieldStyle(.roundedBorder)
                    HStack {
                        Button("取消") { confirmingDelete = false; deleteEmail = "" }
                        Spacer()
                        Button("永久注销", role: .destructive) { Task { await deleteAccount() } }
                            .disabled(working || deleteEmail.trimmingCharacters(in: .whitespaces).lowercased() != user.email)
                    }
                }
            } else {
                Button("注销账号…") { confirmingDelete = true }.buttonStyle(.link).font(.callout)
            }
        }
    }

    private func account(_ user: AccountUser) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "person.crop.circle.fill").font(.system(size: 34)).foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(user.name.isEmpty ? user.email : user.name).fontWeight(.semibold)
                if !user.name.isEmpty { Text(user.email).font(.callout).foregroundStyle(Palette.fine) }
            }
            Spacer()
            Button("退出登录") { Task { await signOut() } }.disabled(working)
        }
    }

    private var signIn: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("邮箱", text: $email).disabled(codeSent)
            if codeSent {
                HStack {
                    TextField("6 位验证码", text: $code).textContentType(.oneTimeCode)
                        .onSubmit { Task { await verify() } }
                    Button(resendIn > 0 ? "重新发送（\(resendIn)s）" : "重新发送") { Task { await sendCode() } }
                        .disabled(resendIn > 0 || working)
                }
                HStack {
                    Button("换个邮箱") { codeSent = false; code = ""; message = nil }.buttonStyle(.link)
                    Spacer()
                    Button("登录") { Task { await verify() } }
                        .keyboardShortcut(.defaultAction)
                        .disabled(working || code.filter(\.isNumber).count != 6)
                }
            } else {
                TextField("怎么称呼你（选填）", text: $name)
                HStack {
                    Spacer()
                    Button("获取验证码") { Task { await sendCode() } }
                        .keyboardShortcut(.defaultAction)
                        .disabled(working || AccountAPI.validEmail(email) == nil)
                }
            }
        }
        .textFieldStyle(.roundedBorder)
    }

    private func startPairing() async {
        guard !working else { return }
        working = true
        message = nil
        defer { working = false }
        do {
            guard try await AccountSession.shared.token() == nil else {
                sessionProblem = true
                return
            }
            let login = try await api.startPairing()
            do { try await AccountSession.shared.setToken(login.token) }
            catch { await api.logout(token: login.token); throw error }
            user = login.user
            RemoteControl.shared.setEnabled(true)
            showCode = true
        } catch { message = error.localizedDescription }
    }

    private func refresh(authorize: Bool = false) async {
        guard !working else { return }
        checking = true
        working = true
        message = nil
        defer { checking = false; working = false }
        let session: String?
        do {
            session = try await AccountSession.shared.token(authorize: authorize)
            needsAccess = false
        } catch {
            needsAccess = true
            message = error.localizedDescription
            return
        }
        sessionProblem = false
        guard let token = session else {
            checking = false
            working = false
            emailEnabled = await api.emailAvailable()
            return
        }
        do {
            user = try await api.currentUser(token: token)
            if user == nil {
                try await AccountSession.shared.setToken(nil)
                RemoteControl.shared.stop()
                emailEnabled = await api.emailAvailable()
            } else {
                RemoteControl.shared.start()
            }
        } catch {
            sessionProblem = true
            message = error.localizedDescription
        }
    }

    private func sendCode() async {
        working = true
        defer { working = false }
        do {
            let wait = try await api.requestCode(email: email)
            codeSent = true
            message = "验证码已发到 \(email.trimmingCharacters(in: .whitespaces))，10 分钟内有效。"
            Task { await countdown(wait) }
        } catch {
            message = error.localizedDescription
        }
    }

    private func countdown(_ seconds: Int) async {
        resendIn = seconds
        while resendIn > 0 {
            try? await Task.sleep(for: .seconds(1))
            resendIn -= 1
        }
    }

    private func verify() async {
        working = true
        defer { working = false }
        do {
            let login = try await api.verify(email: email, code: code, name: name, device: UsageReporter.deviceName,
                                             appVersion: UsageReporter.appVersion, installID: UsageReporter.installID)
            try await AccountSession.shared.setToken(login.token)
            RemoteControl.shared.start()
            user = login.user
            code = ""
            codeSent = false
            resendIn = 0
            message = login.isNew ? "注册成功，欢迎加入 Myteam。" : "已登录。"
        } catch {
            message = error.localizedDescription
        }
    }

    private func deleteAccount() async {
        working = true
        defer { working = false }
        do {
            guard let token = try await AccountSession.shared.token() else { return }
            try await api.deleteAccount(token: token, confirm: deleteEmail)
            try await AccountSession.shared.setToken(nil)
            RemoteControl.shared.stop()
            user = nil
            confirmingDelete = false
            deleteEmail = ""
            message = "账号已注销。"
        } catch {
            message = error.localizedDescription
        }
    }

    private func signOut() async {
        working = true
        defer { working = false }
        do {
            if let token = try await AccountSession.shared.token() { await api.logout(token: token) }
            try await AccountSession.shared.setToken(nil)
        } catch {
            message = error.localizedDescription
            return
        }
        RemoteControl.shared.stop()   // 服务器在退出登录时已经撤销这台 Mac 的遥控登记
        user = nil
        message = "已退出登录。"
        emailEnabled = await api.emailAvailable()
    }
}

/// 「设置 → 账号」里的手机遥控：开关、连接状态、申请连接和已配对的手机。
private struct RemoteSection: View {
    @Binding var showCode: Bool
    @State private var remote = RemoteControl.shared
    @State private var on = RemoteControl.shared.enabled

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: $on) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("允许手机遥控").fontWeight(.semibold)
                    Text("连接后可查看对话和资料、派发任务。内容加密转发，Mac 需保持联网。关闭遥控会解除配对。")
                        .font(.callout).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
                }
            }
            .onChange(of: on) { _, value in remote.setEnabled(value) }
            if on {
                Text(statusText).font(.callout).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
                if remote.status == .online, let id = remote.selfID, let key = remote.macKey, let api = remote.pairingAPI {
                    Button { showCode = true } label: { Label("配对 iPhone", systemImage: "qrcode") }
                        .popover(isPresented: $showCode) { PairingCode(mac: id, key: key, api: api) }
                        .onChange(of: remote.phones) { _, phones in
                            if phones.contains(where: { $0.link == .pending }) { showCode = false }
                        }
                }
                ForEach(remote.phones) { phone in row(phone) }
            }
        }
    }

    private var statusText: String {
        switch remote.status {
        case .off, .connecting: "正在连接…"
        case .authorization(let reason): reason
        case .signedOut: "登录已失效，请重新登录。"
        case .online: remote.phones.isEmpty ? "已就绪。用 iPhone 上的 Myteam 扫码或输入配对码。" : "已就绪。"
        case .retrying(let reason): "暂时连不上，会自动重试。\(reason)"
        }
    }

    private func row(_ phone: RemoteDevice) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "iphone").foregroundStyle(phone.online ? Color.accentColor : Palette.fine)
            VStack(alignment: .leading, spacing: 1) {
                Text(phone.name.isEmpty ? "手机" : phone.name)
                if phone.link == .pending, let code = remote.code(for: phone) {
                    Text("申请连接 · 确认码 \(code.prefix(3)) \(code.suffix(3))，和手机上一致再允许").font(.caption).foregroundStyle(Palette.fine)
                } else {
                    Text(phone.online ? "已配对 · 在线" : "已配对 · 离线").font(.caption).foregroundStyle(Palette.fine)
                }
            }
            Spacer()
            if phone.link == .pending {
                Button("拒绝") { remote.remove(phone) }
                Button("允许") { remote.approve(phone) }
            } else {
                if remote.mayView(phone) && !CGPreflightScreenCaptureAccess() {
                    Button("开启屏幕录制") {
                        if !CGRequestScreenCaptureAccess(), let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
                Toggle("允许查看桌面", isOn: Binding(get: { remote.mayView(phone) },
                    set: { remote.allowDisplay($0, for: phone) }))
                    .help("允许这台手机查看 Mac 主屏和工作桌面中已配对电脑的画面。关闭时立即断开。")
                Button("解除") { remote.remove(phone) }
            }
        }
    }
}

private struct PairingCode: View {
    let mac: String
    let key: String
    let api: RemoteAPI
    @State private var issued = Date()
    @State private var code: String?
    @State private var image: CGImage?
    @State private var errorText: String?
    @State private var refresh = 0

    var body: some View {
        VStack(spacing: 10) {
            Text("连接这台 Mac").font(.headline)
            if let code, let image {
                TimelineView(.periodic(from: issued, by: 1)) { tick in
                    let seconds = 120 - Int(tick.date.timeIntervalSince(issued))
                    if seconds > 0 {
                        Image(decorative: image, scale: 1)
                            .interpolation(.none).resizable().frame(width: 220, height: 220)
                            .padding(18).background(.white, in: RoundedRectangle(cornerRadius: 12))
                        Text("\(code.prefix(4)) \(code.suffix(4))").font(.system(size: 28, weight: .semibold, design: .monospaced))
                        Text("\(seconds) 秒内有效 · 仅可使用一次").monospacedDigit().foregroundStyle(.secondary)
                    } else { Text("配对码已失效") }
                }
            } else if let errorText { Text(errorText) }
            else { ProgressView("正在获取配对码…") }
            if code != nil || errorText != nil {
                Button("刷新配对码") { refresh += 1 }
            }
            Text("用 Myteam 扫码或输入上方 8 位数字。核对两端随后显示的 6 位数字，再点「允许」。")
                .fixedSize(horizontal: false, vertical: true)
        }.frame(width: 270).padding(20)
            .task(id: refresh) {
                code = nil
                errorText = nil
                issued = Date()
                do {
                    let value = try await api.issueCode()
                    guard !Task.isCancelled else { await api.cancelCode(value); return }
                    code = value
                    image = qr(value)
                } catch { if !Task.isCancelled { errorText = error.localizedDescription } }
            }
            .onDisappear { if let code { Task { await api.cancelCode(code) } } }
    }

    private func qr(_ value: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(RemoteInvite(mac: mac, publicKey: key, now: issued, code: value).string.utf8)
        guard let output = filter.outputImage else { return nil }
        return CIContext().createCGImage(output, from: output.extent)
    }
}

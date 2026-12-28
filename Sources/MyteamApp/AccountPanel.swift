import CoreImage.CIFilterBuiltins
import SwiftUI
import MyteamCore

/// 「设置 → 账号」：用邮箱验证码登录 Myteam 账号（和官网同一个），并控制是否发送启动统计。
struct AccountPanel: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(UsageReporter.enabledKey) private var usageStats = true
    @State private var user: AccountUser?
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
                Text("Myteam 账号").font(.title2.weight(.semibold))
                Text("和官网共用同一个账号。第一次用邮箱验证即自动注册。").foregroundStyle(Palette.fine)
            }
            if checking {
                ProgressView().controlSize(.small)
            } else if needsAccess {
                Text("钥匙串尚未允许访问。点击下方按钮，在系统窗口核对「Myteam 登录和手机遥控」后授权。已有配对会保留，无需重新扫码。").foregroundStyle(Palette.fine)
                Button("授权并恢复") { Task { await refresh(authorize: true) } }
                    .disabled(working)
            } else if let user {
                signedIn(user)
                Divider()
                RemoteSection(host: api.server.host() ?? "")
            } else {
                signIn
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
        guard let token = session else { return }
        do {
            user = try await api.currentUser(token: token)
            if user == nil {
                try await AccountSession.shared.setToken(nil)
                RemoteControl.shared.stop()
            } else {
                RemoteControl.shared.start()
            }
        } catch {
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
        message = "已退出登录，不再发送使用统计。"
    }
}

/// 「设置 → 账号」里的手机遥控：开关、连接状态、申请连接和已配对的手机。
private struct RemoteSection: View {
    let host: String
    @State private var remote = RemoteControl.shared
    @State private var on = RemoteControl.shared.enabled
    @State private var showCode = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: $on) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("允许手机遥控").fontWeight(.semibold)
                    Text("用同一个邮箱在手机上登录后，可以查看对话、文件看板和报告关联的项目文档，给在岗员工派文字任务。每台手机第一次连接都要在这台 Mac 上确认。对话和资料加密后经 Myteam 服务器转发，服务器看不到内容。Mac 需要开机联网。")
                        .font(.callout).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
                }
            }
            .onChange(of: on) { _, value in remote.setEnabled(value) }
            if on {
                Text(statusText).font(.callout).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
                if remote.status == .online, let id = remote.selfID, let key = remote.macKey {
                    Button { showCode = true } label: { Label("配对 iPhone", systemImage: "qrcode") }
                        .popover(isPresented: $showCode) { PairingCode(mac: id, key: key) }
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
        case .online: remote.phones.isEmpty ? "已就绪。用 Myteam 手机 App 扫码，或在手机浏览器打开 \(host)/remote。" : "已就绪。"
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
    @State private var issued = Date()
    @State private var image: CGImage?

    var body: some View {
        VStack(spacing: 10) {
            Text("连接这台 Mac").font(.headline)
            TimelineView(.periodic(from: issued, by: 1)) { tick in
                let seconds = 120 - Int(tick.date.timeIntervalSince(issued))
                if seconds > 0, let image {
                    Image(decorative: image, scale: 1)
                        .interpolation(.none).resizable().frame(width: 220, height: 220)
                        .padding(18).background(.white, in: RoundedRectangle(cornerRadius: 12))
                    Text("二维码 \(seconds) 秒后失效").monospacedDigit().foregroundStyle(.secondary)
                } else {
                    Text("二维码已失效")
                    Button("刷新二维码") { issued = Date() }
                }
            }
            Text("在 iPhone 的 Myteam 里登录同一邮箱，点「扫码连接 Mac」。核对两端的六位数字后，在这里允许连接。")
                .fixedSize(horizontal: false, vertical: true)
        }.frame(width: 270).padding(20)
            .onChange(of: issued, initial: true) { image = qr }
    }

    private var qr: CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(RemoteInvite(mac: mac, publicKey: key, now: issued).string.utf8)
        guard let output = filter.outputImage else { return nil }
        return CIContext().createCGImage(output, from: output.extent)
    }
}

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
            } else if let user {
                signedIn(user)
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

    private func refresh() async {
        defer { checking = false }
        guard let token = AccountKeychain.token() else { return }
        do {
            user = try await api.currentUser(token: token)
            if user == nil { AccountKeychain.remove() }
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
            try AccountKeychain.save(login.token)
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
        guard let token = AccountKeychain.token() else { return }
        working = true
        defer { working = false }
        do {
            try await api.deleteAccount(token: token, confirm: deleteEmail)
            AccountKeychain.remove()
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
        if let token = AccountKeychain.token() { await api.logout(token: token) }
        AccountKeychain.remove()
        user = nil
        message = "已退出登录，不再发送使用统计。"
    }
}

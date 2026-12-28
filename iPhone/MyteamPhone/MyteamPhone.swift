import SwiftUI
import AVFoundation
import VisionKit

@main
struct MyteamPhone: App {
    init() { OfficeReader.clearInterruptedPreviews() }
    @State private var model = PhoneModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            NavigationStack {
                Group {
                    if !model.signedIn { SignIn() }
                    else if model.paired { Chat() }
                    else { Connections() }
                }
                .toolbar {
                    if model.signedIn && !model.paired {
                        ToolbarItem(placement: .topBarTrailing) { AccountMenu() }
                    }
                }
                .background(Color.paper.ignoresSafeArea())
                .safeAreaInset(edge: .top, spacing: 0) {
                    if model.retrying && model.signedIn {
                        Button("连接中断，正在重试 · 立即重连") { model.restart() }.font(.footnote).padding(8)
                    }
                    if !model.notice.isEmpty {
                        HStack {
                            Text(model.notice).font(.callout)
                            Spacer()
                            Button("关闭", systemImage: "xmark") { model.notice = "" }.labelStyle(.iconOnly)
                        }.padding().background(Color.orange.opacity(0.16))
                    }
                }
            }
            .preferredColorScheme(.light)
            .foregroundStyle(Color.ink)
            .environment(model)
            .tint(Color.blueInk)
            .task(id: "\(model.generation)-\(phase == .active)") {
                if phase == .active { await model.listen() } else { model.pause() }
            }
            .overlay { if phase == .background { Color.paper.ignoresSafeArea() } }
        }
    }
}

extension Color {
    // Same values as MyteamApp/Presentation/Shell/Theme.swift.
    static let paper = Color(red: 0.995, green: 0.978, blue: 0.935)
    static let page = Color(red: 0.999, green: 0.991, blue: 0.964)
    static let rule = Color(red: 0.67, green: 0.55, blue: 0.41)
    static let tan = Color(red: 0.94, green: 0.88, blue: 0.77)
    static let ink = Color(red: 0.19, green: 0.16, blue: 0.13)
    static let fine = Color(red: 0.39, green: 0.33, blue: 0.27)
    static let blueInk = Color(red: 0.12, green: 0.35, blue: 0.78)
}

struct Primary: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline).frame(maxWidth: .infinity).padding(.vertical, 15)
            .foregroundStyle(Color.paper).background(Color.ink, in: RoundedRectangle(cornerRadius: 16))
            .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
    }
}

private struct SignIn: View {
    @Environment(PhoneModel.self) private var model
    @State private var email = ""
    @State private var code = ""
    @State private var retry = Date.distantPast
    @FocusState private var enteringCode: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Image("Brand").resizable().frame(width: 86, height: 86).padding(.leading, -6)
                Text("Myteam").font(.system(size: 38, weight: .bold, design: .rounded))
                Text("随时接上 Mac 里的工作").font(.title3.bold())
                Text("用 Mac 上的 Myteam 账号登录，再扫码连接工作台。").foregroundStyle(.secondary)
                VStack(spacing: 0) {
                    TextField("Myteam 账号邮箱", text: $email)
                        .keyboardType(.emailAddress).textContentType(.emailAddress)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().padding()
                    Divider().padding(.horizontal)
                    HStack {
                        TextField("邮箱验证码", text: $code).keyboardType(.numberPad)
                            .textContentType(.oneTimeCode).focused($enteringCode)
                        TimelineView(.periodic(from: .now, by: 1)) { tick in
                            let left = Int(ceil(retry.timeIntervalSince(tick.date)))
                            Button(left > 0 ? "\(left) 秒后重发" : "获取验证码") {
                                model.perform {
                                    let wait = try await AccountAPI(server: AccountAPI.defaultServer).requestCode(email: email)
                                    retry = Date().addingTimeInterval(Double(wait))
                                    enteringCode = true
                                }
                            }.disabled(left > 0 || email.isEmpty || model.busy)
                        }
                    }.padding()
                }.background(Color.page, in: RoundedRectangle(cornerRadius: 18))
                Text("点「获取验证码」，再到账号邮箱查收 6 位登录码。配对时显示的数字只需核对。")
                    .font(.footnote).foregroundStyle(.secondary)
                Button(model.busy ? "请稍候…" : "登录并连接") {
                    UIApplication.shared.endTyping()
                    model.perform { try await model.login(email: email, code: code) }
                }.buttonStyle(Primary()).disabled(model.busy || code.count != 6 || email.isEmpty)
                Label("对话端到端加密，任务在你的 Mac 上执行。", systemImage: "lock.shield")
                    .font(.footnote).foregroundStyle(.secondary)
            }.padding(24).padding(.top, 28)
        }.scrollDismissesKeyboard(.immediately)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("收起键盘") { UIApplication.shared.endTyping() }
            }
        }
    }
}

private struct Connections: View {
    @Environment(PhoneModel.self) private var model
    @State private var scanning = false
    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                Image(systemName: "laptopcomputer.and.iphone").font(.system(size: 56)).foregroundStyle(Color.blueInk).padding(.top, 32)
                if let mac = model.mac, let code = model.code {
                    Text("等待 \(mac.name) 确认").font(.title2.bold())
                    Text("\(code.prefix(3)) \(code.suffix(3))").font(.system(size: 44, weight: .bold, design: .monospaced))
                    Text("核对 Mac 和 iPhone 上的数字。完全一致时，在 Mac 上点「允许」。")
                    Button("取消配对申请") { model.perform { try await model.unlink() } }.disabled(model.busy)
                } else {
                    Text("连接你的 Mac").font(.title.bold())
                    Text("在 Mac 打开 Myteam → 设置 → Myteam 账号，开启「允许手机遥控」。选择下方的电脑，或点 Mac 上的「配对 iPhone」扫码。")
                        .foregroundStyle(.secondary)
                    Button {
                        Task {
                            guard DataScannerViewController.isSupported,
                                  await AVCaptureDevice.requestAccess(for: .video),
                                  DataScannerViewController.isAvailable else {
                                model.notice = "相机不可用，请从下方选择同账号的 Mac。"
                                return
                            }
                            scanning = true
                        }
                    } label: { Label("扫码连接 Mac", systemImage: "qrcode.viewfinder") }
                    .buttonStyle(Primary()).disabled(!model.registered || model.busy)
                    HStack {
                        Text("同账号的 Mac").font(.headline)
                        Spacer()
                        Button("刷新", systemImage: "arrow.clockwise") { model.restart() }.labelStyle(.iconOnly)
                    }.padding(.top, 12)
                    if !model.registered { ProgressView("正在连接…") }
                    else if model.macs.isEmpty { Text("还没找到 Mac，请确认两端登录邮箱一致。").foregroundStyle(.secondary) }
                    ForEach(model.macs) { peer in
                        Button { model.perform { try await model.pair(selected: peer) } } label: {
                            HStack {
                                Label(peer.name, systemImage: "desktopcomputer")
                                Spacer()
                                Text(peer.online ? "连接" : "离线")
                                Image(systemName: "chevron.right").font(.caption)
                            }.padding().background(Color.page, in: RoundedRectangle(cornerRadius: 14))
                        }.disabled(!peer.online || !model.registered || model.busy)
                    }
                }
            }.padding(24)
        }
        .sheet(isPresented: $scanning) {
            ZStack(alignment: .top) {
                Scanner { result in
                    scanning = false
                    if let result { model.perform { try await model.pair(scan: result) } }
                    else { model.notice = "相机暂时不可用，请从列表选择 Mac。" }
                }.ignoresSafeArea()
                HStack {
                    Text("扫描 Myteam 配对码").bold()
                    Spacer()
                    Button("取消") { scanning = false }
                }.padding().background(.regularMaterial)
            }
        }
    }
}

struct AccountMenu: View {
    @Environment(PhoneModel.self) private var model
    @State private var confirm = false
    @State private var logout = false
    var body: some View {
        Menu {
            if let mac = model.mac { Text(mac.name) }
            Button("重新连接", systemImage: "arrow.clockwise") { model.restart() }
            if model.paired {
                Button("解除配对", systemImage: "link.badge.minus", role: .destructive) { logout = false; confirm = true }
            }
            Button("退出登录", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) { logout = true; confirm = true }
        } label: { Label("连接设置", systemImage: "ellipsis.circle") }
        .disabled(model.busy)
        .confirmationDialog(logout ? "退出后需要重新登录并配对" : "下次连接需重新确认", isPresented: $confirm, titleVisibility: .visible) {
            Button(logout ? "退出登录" : "解除配对", role: .destructive) {
                model.perform { if logout { try await model.logout() } else { try await model.unlink() } }
            }
        }
    }
}

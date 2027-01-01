import SwiftUI
import MyteamCore
import MyteamStudio

struct WeChatAccountPanel: View {
    let visible: Bool
    @State private var alias = ""
    @State private var appID = ""
    @State private var secret = ""
    @State private var status = ""
    @State private var accounts: [String] = []
    @State private var checked = Set<String>()
    @State private var remove: String?
    @State private var running: Task<Void,Never>?
    @State private var success = false
    @State private var updating: String?

    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                PlatformIcon(outlet:.officialAccount)
                Text("微信公众号 · 官方接口").scaledFont(.headline)
                Spacer()
                Link("打开公众号后台 ↗",destination:URL(string:Outlet.officialAccount.portal)!)
            }
            Text("自有公众号使用 AppID 和 AppSecret 验证。网页版扫码由默认浏览器处理，网页登录不会绑定接口。")
                .foregroundStyle(Palette.fine).fixedSize(horizontal:false,vertical:true)
            Grid(alignment:.leading,horizontalSpacing:14,verticalSpacing:10) {
                GridRow {
                    Text("账号代号")
                    TextField("例如 myteam_mp",text:$alias).disabled(updating != nil)
                }
                GridRow {
                    Text("AppID")
                    TextField("wx 开头的公众号 AppID",text:$appID)
                }
                GridRow {
                    Text("AppSecret")
                    SecureField("只填写在这里，不要发给员工或粘贴到对话",text:$secret)
                        .privacySensitive()
                }
            }.textFieldStyle(.roundedBorder).disabled(running != nil)
            HStack {
                Image(systemName:"lock.shield")
                Text("仅发往微信官方接口。验证成功后存入这台 Mac 的钥匙串。")
                    .scaledFont(.callout).foregroundStyle(Palette.fine)
                Spacer()
                if running != nil {
                    ProgressView().controlSize(.small)
                    Button("取消") { running?.cancel() }
                } else {
                    if updating != nil { Button("取消更新") { clear() } }
                    Button(updating == nil ? "验证并保存" : "验证并更新") { verify(alias,new:true) }
                        .buttonStyle(SoftButton(strong:true))
                        .disabled(secret.isEmpty || appID.isEmpty || alias.isEmpty || !visible)
                }
            }
            if !status.isEmpty {
                Text(status).foregroundStyle(success ? moneyGreen : alertOrange).fixedSize(horizontal:false,vertical:true)
            }
        }.card()
        if !accounts.isEmpty {
            Text("已连接的公众号").scaledFont(.headline)
            ForEach(accounts,id:\.self) { name in
                HStack {
                    Text(name).fontWeight(.semibold)
                    Text(checked.contains(name) ? "本次验证通过" : "已存入钥匙串").foregroundStyle(Palette.fine)
                    Spacer()
                    Button("校验") { verify(name,new:false) }
                    Menu("更多") {
                        Button("更新密钥") { clear(); updating = name; alias = name; status = "" }
                        Button("移除…",role:.destructive) { remove = name }
                    }.menuStyle(.borderlessButton).fixedSize()
                }.card().disabled(running != nil)
            }
        }
        Text("仅支持保存草稿，不会群发。请先在微信开发设置中确认接口权限和出口 IP 白名单。")
            .scaledFont(.callout).foregroundStyle(Palette.fine)
            .onAppear { accounts = WeChatOfficial.aliases }
            .onChange(of:visible) { _, value in if !value { reset() } }
            .onDisappear { reset() }
            .alert("移除此公众号的本机授权？",isPresented:Binding(get:{remove != nil},set:{if !$0 {remove = nil}}),presenting:remove) { name in
                Button("取消",role:.cancel) {}
                Button("移除",role:.destructive) {
                    do {
                        try WeChatOfficial.forget(name)
                        accounts = WeChatOfficial.aliases
                        checked.remove(name)
                        clear()
                        status = "已移除本机凭证。"
                        success = true
                    } catch { status = error.localizedDescription; success = false }
                }
            } message: { name in Text("仅移除 \(name) 在钥匙串的记录。微信后台的密钥和草稿保持不变。") }
    }

    private func clear() { alias = ""; appID = ""; secret = ""; updating = nil }
    private func reset() { running?.cancel(); clear(); status = "" }
    private func verify(_ name: String, new: Bool) {
        guard running == nil, visible else { return }
        success = false
        guard !new || updating == name || !accounts.contains(name) else {
            secret = ""
            status = "已有该代号，请在已连接账号中选择「更新密钥」。"
            return
        }
        let value = new ? secret : "", id = appID
        secret = ""
        status = "正在验证微信接口…"
        checked.remove(name)
        running = Task {
            defer { running = nil; accounts = WeChatOfficial.aliases }
            do {
                if new { try await WeChatOfficial().connect(alias:name,appID:id,secret:value) }
                else { try await WeChatOfficial().check(name) }
                try Task.checkCancellation()
                checked.insert(name)
                success = true
                status = "\(name) 官方接口验证通过。保存草稿还需要对应接口权限。"
                if new { clear() }
            } catch { status = Task.isCancelled ? "已取消验证。" : error.localizedDescription }
        }
    }
}

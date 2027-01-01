import MyteamStudio
import SwiftUI
import MyteamCore

struct OverseasAccounts: View {
    let session: OverseasSession
    let visible: Bool
    let web: (Outlet) -> Void
    @State private var secret = ""
    @State private var selection: String?
    @State private var updating = false
    @State private var removing = false
    @State private var operation: Task<Void,Never>?

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Label("海外平台",systemImage:"globe").scaledFont(.headline)
                if let profile = session.current {
                    Text("\(profile.name) · \(profile.channels.count)/\(OverseasProfile.outlets.count) 已绑定")
                        .foregroundStyle(Palette.fine).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                if session.loading { ProgressView().controlSize(.small) }
                if session.saved {
                    Button("刷新") { operation = Task { await session.restore(interactive: true) } }.disabled(updating)
                }
                Menu("网页版") {
                    ForEach(OverseasProfile.outlets) { outlet in
                        Button(outlet.title) { web(outlet) }
                    }
                }.fixedSize().disabled(updating || !session.choices.isEmpty)
                Link("管理绑定 ↗",destination:URL(string:"https://app.upload-post.com/manage-users")!)
            }
            if !session.saved || updating {
                Text("在 Upload-Post 创建 Profile，填一次 API Key。已绑定的账号会自动载入，其他账号首次使用时逐个授权。")
                    .fixedSize(horizontal:false,vertical:true)
                HStack {
                    SecureField("Upload-Post API Key",text:$secret).privacySensitive().textFieldStyle(.roundedBorder)
                        .disabled(!session.choices.isEmpty)
                    Link("获取密钥 ↗",destination:URL(string:"https://app.upload-post.com/api-keys")!)
                    if updating || !session.choices.isEmpty {
                        Button("取消") { clear(); operation = Task { await session.restore() } }
                    }
                    Button(updating ? "确认替换授权" : "验证并连接") {
                        operation = Task {
                            await session.connect(secret:secret,selection:selection,replacing:updating)
                            if !Task.isCancelled && session.choices.isEmpty { clear() }
                        }
                    }.buttonStyle(SoftButton(strong:true))
                        .disabled(secret.isEmpty || (!session.choices.isEmpty && selection == nil))
                }
                if !session.choices.isEmpty {
                    Picker("Profile",selection:$selection) {
                        Text("选择账号组").tag(String?.none)
                        ForEach(session.choices,id:\.self) { Text($0).tag(Optional($0)) }
                    }
                }
                Text("密钥仅发往 Upload-Post，验证后保存在本机钥匙串。第三方服务可能收费。连接时不上传作品。")
                    .scaledFont(.callout).foregroundStyle(Palette.fine).fixedSize(horizontal:false,vertical:true)
            } else {
                HStack {
                    Label("已存入本机钥匙串",systemImage:"lock").foregroundStyle(Palette.fine)
                    Spacer()
                    Menu("本机授权") {
                        Button("更换授权") { updating = true }
                        Button("移除本机授权…",role:.destructive) { removing = true }
                    }.menuStyle(.borderlessButton).fixedSize()
                }.scaledFont(.callout)
            }
            if !session.message.isEmpty {
                Text(session.message).foregroundStyle(alertOrange).fixedSize(horizontal:false,vertical:true)
            }
            ForEach(OverseasProfile.outlets) { outlet in
                Divider()
                HStack(spacing:10) {
                    PlatformIcon(outlet:outlet)
                    Text(outlet.title).frame(width:82,alignment:.leading)
                    let name = session.current?.channels[outlet]
                    let expired = session.current?.expired.contains(outlet) == true
                    let missing = session.current == nil ? (session.saved ? "待核对" : "待连接 Upload-Post") : "未绑定"
                    Text(name ?? (expired ? "授权已失效" : missing))
                        .foregroundStyle(name != nil ? moneyGreen : expired ? alertOrange : Palette.fine)
                        .lineLimit(1).truncationMode(.middle).help(name ?? "")
                    Spacer()
                    if name == nil && session.current != nil && !updating {
                        Button(expired ? "重新授权 ↗" : "去授权 ↗") {
                            operation = Task { await session.authorize(outlet) { NSWorkspace.shared.open($0) } }
                        }.help("在浏览器通过 Upload-Post 授权 " + outlet.title + "，请勿分享授权网址")
                    }
                }
            }
        }.card().disabled(session.loading || !visible)
            .onDisappear { operation?.cancel(); clear(); session.clearSelection() }
            .onChange(of:visible) { _, active in if !active { operation?.cancel(); clear() } }
            .confirmationDialog("仅移除此 Mac 上的 Upload-Post 密钥？平台端绑定将保留。",isPresented:$removing) {
                Button("移除",role:.destructive) { Task { await session.forget() } }
            }
    }

    private func clear() { secret = ""; selection = nil; updating = false }
}

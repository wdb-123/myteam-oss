import SwiftUI
import MyteamCore
import MyteamAccounts

struct StudioAccountsPanel: View {
    @Bindable var studio: StudioSession
    let showsAccounts: Bool
    @Binding var channelPane: ChannelDesk.Pane

    var body: some View {
        HStack {
            VStack(alignment:.leading,spacing:4) {
                Text("账号与登录").font(.headline)
                Text("网页与接口授权独立。绑定成功后仍需确认才能发布。").foregroundStyle(Palette.fine)
            }
            Spacer()
            Button("连接运营工具") { channelPane = .accounts; studio.tab = .channels }.buttonStyle(SoftButton())
            Menu("账号管理") {
                SwiftUI.Section("国内代发授权") {
                    ForEach(Publisher.allCases.filter { $0 != .overseas },id:\.self) { service in
                        Button(service.rawValue) {
                            studio.provider = service; studio.key = ""; studio.profile = ""; studio.status = ""; studio.showAuth = true
                        }
                    }
                }
                Divider()
                Button { openPasswords() } label: { Label("管理 Mac 密码",systemImage:"key.fill") }
            }.fixedSize()
        }
        OverseasAccounts(session:studio.overseas,visible:showsAccounts) { studio.accountPage = $0 }
        Text("国内平台").font(.headline)
        VStack(spacing:0) {
            ForEach(Outlet.allCases.filter { $0.provider != .overseas },id:\.self) { p in
                Button {
                    if p == .officialAccount { channelPane = .official; studio.tab = .channels }
                    else { studio.accountPage = p }
                } label: {
                    HStack(spacing:12) {
                        PlatformIcon(outlet:p)
                        Text(p.title).fontWeight(.medium).frame(width:85,alignment:.leading)
                        let name = p == .officialAccount ? (studio.accounts.hasOfficialAccount ? "管理官方授权" : "连接官方接口") : studio.destinations[p]
                        Text(name ?? (p.provider == nil ? "手动发布" : p.provider.map(studio.accounts.storedDomestic.contains) == true ? "授权已保存，待载入" : "未连接代发"))
                            .lineLimit(1).truncationMode(.middle).foregroundStyle(name == nil ? Palette.fine : moneyGreen)
                            .help(name ?? "打开网页登录，或配置代发")
                        Spacer()
                        Image(systemName:"chevron.right").foregroundStyle(Palette.fine)
                    }.padding(.horizontal,14).frame(height:53).contentShape(Rectangle())
                }.buttonStyle(.plain).help("登录或管理" + p.title + "账号")
                Divider().padding(.leading,56)
            }
        }.background(Palette.page,in:RoundedRectangle(cornerRadius:12))
    }
}

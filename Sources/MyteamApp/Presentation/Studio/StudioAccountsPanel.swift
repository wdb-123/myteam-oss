import SwiftUI
import MyteamCore
import MyteamStudio

struct StudioAccountsPanel: View {
    @Bindable var studio: StudioSession
    let showsAccounts: Bool
    /// Less used channels open inside 账号, with a way back.
    enum Pane: String { case official = "公众号授权", accounts = "扫码账号", cloud = "AiToEarn" }
    @Binding var pane: Pane?

    var body: some View {
        if let pane { detail(pane) } else { overview }
    }

    @ViewBuilder private func detail(_ item: Pane) -> some View {
        HStack {
            Button { pane = nil } label: { Label("账号",systemImage:"chevron.left") }.buttonStyle(.link)
            Text(item.rawValue).scaledFont(.headline)
            Spacer()
        }
        switch item {
        case .official: WeChatAccountPanel(visible: studio.host.activePage == .studio)
        case .accounts: LocalSessions()
        case .cloud: CloudChannels()
        }
    }

    @ViewBuilder private var overview: some View {
        HStack {
            Text("网页登录与接口授权分开管理，绑定后发布前仍需确认。").foregroundStyle(Palette.fine)
            Spacer()
            Menu {
                SwiftUI.Section("国内代发授权") {
                    ForEach(Publisher.allCases.filter { $0 != .overseas },id:\.self) { service in
                        Button(service.rawValue) {
                            studio.provider = service; studio.key = ""; studio.profile = ""; studio.status = ""; studio.showAuth = true
                        }
                    }
                }
                SwiftUI.Section("更多渠道") {
                    Button(Pane.official.rawValue) { pane = .official }
                    Button(Pane.accounts.rawValue) { pane = .accounts }
                    Button(Pane.cloud.rawValue) { pane = .cloud }
                }
                Divider()
                Button { openPasswords() } label: { Label("管理 Mac 密码",systemImage:"key.fill") }
            } label: { Label("更多",systemImage:"ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
        }
        OverseasAccounts(session:studio.overseas,visible:showsAccounts) { studio.accountPage = $0 }
        Text("国内平台").scaledFont(.headline)
        VStack(spacing:0) {
            ForEach(Outlet.allCases.filter { $0.provider != .overseas },id:\.self) { p in
                Button {
                    if p == .officialAccount { pane = .official }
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

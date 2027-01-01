import SwiftUI
import MyteamCore
import MyteamStudio

struct StudioAuthorizationPanel: View {
    @Bindable var studio: StudioSession
    @State private var disconnect = false

    var body: some View {
        VStack(alignment:.leading,spacing:13) {
            HStack {
                Text("代发授权 · \(studio.provider.rawValue)").scaledFont(.title2.bold())
                Spacer()
                Button("完成") { studio.showAuth = false }.keyboardShortcut(.cancelAction)
            }
            authorization
            Text(studio.status).foregroundStyle(Palette.fine)
        }.card().disabled(studio.busy)
            .onDisappear { studio.key = ""; studio.profile = "" }
    }

    private var authorization:some View {
        VStack(alignment:.leading,spacing:14) {
            if studio.provider == .kuaishou {
                Text("使用快手开放平台 app_id 和已获 user_info、user_video_publish 授权的 access_token。自动取视频首帧为封面；上传仅支持 HTTPS 网关。")
                Link("快手开放平台 · 发布授权 ↗",destination:URL(string:"https://open.kuaishou.com/platformDocs/openAbility/contentManagement/createAVideo")!)
            } else {
                Text("使用已获得 video.create.bind 权限的应用和创作者授权。请填同一授权返回的 open_id 和 access_token；保存仅校验格式，令牌过期后需更换。")
                Link("抖音开放平台 · 申请发布权限 ↗",destination:URL(string:"https://developer.open-douyin.com/docs/resource/zh-CN/dop/develop/openapi/video-management/douyin/create-video/video-create")!)
            }
            HStack {
                TextField(studio.provider == .douyin ? "open_id" : "app_id",text:$studio.profile)
                SecureField("access_token",text:$studio.key)
            }.textFieldStyle(.roundedBorder)
            HStack {
                let exists = studio.accounts.storedDomestic.contains(studio.provider)
                Button(exists ? "更新本机授权" : "保存并连接") { studio.connect(studio.provider,new:true) }
                    .buttonStyle(SoftButton(strong:true)).disabled(studio.profile.isEmpty || studio.key.isEmpty)
                if exists {
                    Button("载入已有授权") { studio.connect(studio.provider,new:false) }
                    Button("移除本机授权") { disconnect = true }.foregroundStyle(alertOrange)
                        .confirmationDialog("仅删除本机钥匙串里的此项授权？",isPresented:$disconnect) {
                            Button("移除",role:.destructive) {
                                studio.removeAuthorization(studio.provider)
                            }
                        }
                }
                Spacer()
                Text(exists ? "已存入钥匙串" : "未配置").foregroundStyle(Palette.fine)
            }
            ForEach(Outlet.allCases.filter { $0.provider == studio.provider },id:\.self) { p in
                HStack {
                    Text(p.title).frame(width:108,alignment:.leading)
                    Text(studio.destinations[p] ?? "未载入或未绑定").lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(studio.destinations[p] == nil ? Palette.fine : moneyGreen)
                }
            }
        }.card()
    }
}

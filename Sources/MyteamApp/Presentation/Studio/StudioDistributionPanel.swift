import SwiftUI
import MyteamCore
import MyteamPublishing
import MyteamAccounts

struct StudioDistributionPanel: View {
    @Bindable var studio: StudioSession
    @Binding var channelPane: ChannelDesk.Pane

    var body: some View {
        HStack {
            Label("公众号、小红书、视频号",systemImage:"square.stack").font(.headline)
            Spacer()
            Button("分平台改稿与排期 →") { channelPane = .plans; studio.tab = .channels }.buttonStyle(SoftButton())
        }
        if studio.draft.project != nil {
            if let candidate = studio.candidate {
                Toggle("已核对当前成片、标题和文案与项目审核版一致", isOn: Binding(
                    get: { studio.selection.reviewedCopy == candidate }, set: { studio.selection.reviewedCopy = $0 ? candidate : nil }))
            } else {
                Text("请先在项目中审核本轮材料，再选择成片。").foregroundStyle(Palette.fine)
            }
        }
        VStack(alignment:.leading,spacing:8) {
            HStack {
                TextField("作品标题",text:$studio.draft.title).textFieldStyle(.roundedBorder).disabled(studio.frozen)
                Button("选 MP4…") { studio.choose(.film) }
                if let video = studio.video { Button("预览") { NSWorkspace.shared.open(video) } }
            }
            TextField("发布文案",text:$studio.draft.caption,axis:.vertical).lineLimit(2...5).textFieldStyle(.roundedBorder).disabled(studio.frozen)
            Text(studio.film?.name ?? "未选成片").foregroundStyle(Palette.fine).lineLimit(1)
        }.card()
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text("一键发布").font(.headline)
                Spacer()
                if !studio.accounts.storedDomestic.isEmpty {
                    Button("载入国内授权") {
                        studio.loadDomestic()
                    }
                }
                Button("管理授权") { studio.tab = .accounts }.buttonStyle(SoftButton())
            }
            if studio.overseas.loading {
                Text("正在核对海外账号…").foregroundStyle(Palette.fine)
            } else if !studio.overseas.message.isEmpty {
                Text(studio.overseas.message).foregroundStyle(alertOrange)
            }
            LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],alignment:.leading,spacing:11) {
                ForEach(Outlet.allCases.filter { $0.provider != nil },id:\.self) { p in
                    let ready = studio.draft.available(p)
                    Toggle(isOn:Binding(get:{ studio.selection.chosen.contains(p) },set:{ if $0 { studio.selection.chosen.insert(p) } else { studio.selection.chosen.remove(p) } })) {
                        Text(p.title).fontWeight(.medium)
                        Text(ready ? studio.destinations[p] ?? (studio.overseas.current?.expired.contains(p) == true ? "需重新授权" : "未载入") : "已有记录").foregroundStyle(Palette.fine).lineLimit(1).truncationMode(.middle).help(studio.destinations[p] ?? "")
                    }.disabled(!ready || studio.destinations[p] == nil || (p.provider == .overseas && studio.overseas.loading))
                }
            }
        }.card()
        HStack {
            VStack(alignment:.leading,spacing:4) {
                Text("人工发布").font(.headline)
                Text("选择平台后复制文案并打开创作中心，由你手动发布。").foregroundStyle(Palette.fine)
            }
            Spacer()
            Menu("选择平台…") {
                ForEach(Outlet.allCases.filter { $0.provider != .overseas },id:\.self) { p in
                    Button(p.title + " ↗") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(studio.draft.copy,forType:.string)
                        if let video = studio.video { NSWorkspace.shared.activateFileViewerSelecting([video]) }
                        NSWorkspace.shared.open(URL(string:p.portal)!)
                        studio.selection.manual = p
                        studio.status = "已复制文案，请在平台自行上传；发布后到发布记录登记链接。"
                    }
                }
            }.fixedSize().disabled(!studio.titled || !studio.canDistribute)
        }.card()
    }
}

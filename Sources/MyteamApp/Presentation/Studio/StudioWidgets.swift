import SwiftUI
import MyteamCore
import MyteamStudio
@preconcurrency import AVFoundation

struct PlatformIcon:View {
    let outlet:Outlet
    var body:some View {
        Text(String(outlet.title.prefix(1))).scaledFont(.headline).foregroundStyle(Palette.ink)
            .frame(width:30,height:30).background(Palette.ink.opacity(0.09),in:RoundedRectangle(cornerRadius:9))
    }
}

struct StudioThumbnail:View {
    let file:URL
    let isImage:Bool
    var height:CGFloat = 110
    @State private var frame:CGImage?
    var body:some View {
        ZStack {
            if let frame { Image(decorative:frame,scale:1).resizable().scaledToFit() }
            else { Image(systemName:"photo.on.rectangle.angled").foregroundStyle(.white) }
        }.frame(maxWidth:.infinity).frame(height:height).background(Color.black.opacity(0.82),in:RoundedRectangle(cornerRadius:8))
            .clipShape(RoundedRectangle(cornerRadius:8))
            .task(id:file) {
                if isImage { frame = await Task.detached { [file] in try? StudioSlide.photo(file) }.value }
                else {
                    let generator = AVAssetImageGenerator(asset:AVURLAsset(url:file))
                    generator.maximumSize = CGSize(width:480,height:270)
                    generator.appliesPreferredTrackTransform = true
                    frame = try? await generator.image(at:.zero).image
                }
            }
    }
}

func openPasswords() {
    NSWorkspace.shared.open(URL(fileURLWithPath:"/System/Applications/Passwords.app"))
}

extension Outlet: Identifiable {
    public var id:String { rawValue }
}

struct PublishedWork:View {
    let day:Date
    let dismiss: () -> Void
    let save:(String,ReleaseRecord) throws -> Void
    @State private var title = ""
    @State private var outlet = Outlet.douyin
    @State private var link = ""
    @State private var message = ""
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            Text("登记已发布作品").scaledFont(.title2.bold())
            Text("登记日 " + StudioDay.key(day) + " · 只添加记录，不会对外发布。")
            TextField("作品标题",text:$title)
            Picker("发布平台",selection:$outlet) { ForEach(Outlet.allCases) { Text($0.title).tag($0) } }
            TextField("作品链接 https://…",text:$link)
            if !message.isEmpty { Text(message).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("登记") {
                    let address = link.trimmingCharacters(in:.whitespacesAndNewlines)
                    let name = title.trimmingCharacters(in:.whitespacesAndNewlines)
                    guard !name.isEmpty, let url = URL(string:address), url.scheme == "https",
                          url.host?.isEmpty == false, url.user == nil, url.password == nil else {
                        message = "请填标题和完整的 HTTPS 作品链接。"; return
                    }
                    var receipt = ReleaseRecord(outlet)
                    receipt.date = day
                    receipt.state = .published
                    receipt.link = address
                    do { try save(name,receipt); dismiss() }
                    catch { message = error.localizedDescription }
                }.buttonStyle(SoftButton(strong:true))
            }
        }.textFieldStyle(.roundedBorder).card()
    }
}

struct WebsiteAccount: View {
    let outlet: Outlet
    let dismiss: () -> Void
    @State private var label = ""
    @State private var aliases:[String] = []
    private var key:String { "studio.aliases." + outlet.rawValue }
    var body:some View {
        VStack(alignment:.leading,spacing:15) {
            HStack {
                PlatformIcon(outlet:outlet)
                Text(outlet.title + " · 登录账号").scaledFont(.title3.bold())
                Spacer()
                Button("完成") { dismiss() }
            }
            Text("这里仅记本机账号名或用途。密码在 Mac「密码」中按网站保存，网页登录时用浏览器自动填充；切换登录不会修改代发授权。")
                .foregroundStyle(Palette.fine).fixedSize(horizontal:false,vertical:true)
            HStack {
                TextField("账号名或备注，例如品牌主号（不要填密码）",text:$label)
                Button("添加") {
                    let name = label.trimmingCharacters(in:.whitespacesAndNewlines)
                    guard !name.isEmpty,!aliases.contains(name) else { return }
                    aliases.append(name); label = ""
                    UserDefaults.standard.set(aliases,forKey:key)
                }
            }
            ScrollView {
                ForEach(aliases,id:\.self) { name in
                    HStack {
                        Text(name).textSelection(.enabled)
                        Spacer()
                        Button("移除备注") {
                            aliases.removeAll { $0 == name }
                            UserDefaults.standard.set(aliases,forKey:key)
                        }.buttonStyle(.link)
                    }.padding(.vertical,4)
                }
            }.frame(height:95)
            HStack {
                Button("管理密码") { openPasswords() }
                Spacer()
                Link("登录 " + (URL(string:outlet.portal)?.host ?? outlet.title) + " ↗",destination:URL(string:outlet.portal)!)
            }
        }.card().onAppear { aliases = UserDefaults.standard.stringArray(forKey:key) ?? [] }
    }
}

struct DailyEditor:View {
    let record:ReleaseRecord
    let day:Date
    let dismiss: () -> Void
    let save:(ReleaseRecord) throws -> Void
    @State private var views = ""
    @State private var interactions = ""
    @State private var leads = ""
    @State private var qualified = ""
    @State private var cost = ""
    @State private var memo = ""
    @State private var error = ""
    var body:some View {
        VStack(alignment:.leading,spacing:15) {
            Text(record.outlet.title + " · " + StudioDay.key(day)).scaledFont(.title2.bold())
            Text("只填当天增量，不填作品累计。未知留空，同日重复保存会更新原记录。").foregroundStyle(Palette.fine)
            Form {
                TextField("播放",text:$views)
                TextField("互动（赞、评、分享）",text:$interactions)
                TextField("新增线索",text:$leads)
                TextField("其中有效线索",text:$qualified)
                TextField("投放费用 ¥",text:$cost)
                TextField("当天内容 / 跟进备注",text:$memo,axis:.vertical).lineLimit(2...5)
            }.textFieldStyle(.roundedBorder)
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("保存日报") {
                    do {
                        var row = StudioDay()
                        row.views = try Reach.count(views)
                        row.interactions = try Reach.count(interactions)
                        row.leads = try Reach.count(leads)
                        row.qualified = try Reach.count(qualified)
                        row.cost = try readNumber(cost)
                        row.memo = memo
                        try row.validate()
                        var next = record
                        if next.daily == nil { next.daily = [:] }
                        next.daily?[StudioDay.key(day)] = row == StudioDay() ? nil : row
                        try save(next)
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }.buttonStyle(SoftButton(strong:true))
            }
        }.card().onAppear {
            guard let row = record.daily?[StudioDay.key(day)] else { return }
            views = row.views.map(String.init) ?? ""
            interactions = row.interactions.map(String.init) ?? ""
            leads = row.leads.map(String.init) ?? ""
            qualified = row.qualified.map(String.init) ?? ""
            cost = row.cost.map { "\($0)" } ?? ""
            memo = row.memo
        }
    }
}

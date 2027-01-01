import SwiftUI
import MyteamCore

struct ReachEditor: View {
    let entry: ReleaseRecord
    let dismiss: () -> Void
    let save: (ReleaseRecord) throws -> Void
    @State private var url = ""
    @State private var views = ""
    @State private var likes = ""
    @State private var comments = ""
    @State private var shares = ""
    @State private var spend = ""
    @State private var error = ""
    @State private var failed = false

    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Text(entry.outlet.title + " · 作品数据").scaledFont(.title2.bold())
            Link("打开平台核对 ↗",destination:URL(string:entry.outlet.portal)!)
            if !entry.account.isEmpty {
                Text(entry.remoteID.isEmpty ? (entry.requestID.isEmpty ? entry.id.uuidString : entry.requestID) : entry.remoteID)
                    .lineLimit(3).textSelection(.enabled)
                if entry.state != .published { Toggle("我已核实平台未发布、没有排队任务，允许重试",isOn:$failed) }
            }
            Form {
                TextField("作品链接",text:$url,prompt:Text("https://…"))
                TextField("播放",text:$views)
                TextField("点赞",text:$likes)
                TextField("评论",text:$comments)
                TextField("分享",text:$shares)
                TextField("作品累计投入 ¥",text:$spend)
            }.textFieldStyle(.roundedBorder).disabled(failed)
            Text("填写最新累计值，覆盖上次记录。未知留空。").foregroundStyle(Palette.fine)
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button(failed ? "标为失败" : "确认已发布并保存") { submit() }.buttonStyle(SoftButton(strong:true))
            }
        }.card()
        .onAppear {
            url = entry.link
            let m = entry.reach
            views = m.views.map(String.init) ?? ""
            likes = m.likes.map(String.init) ?? ""
            comments = m.comments.map(String.init) ?? ""
            shares = m.shares.map(String.init) ?? ""
            spend = m.spent.map { "\($0)" } ?? ""
        }
    }
    private func submit() {
        do {
            var record = entry
            if failed {
                record.state = .rejected
                record.note = "已人工核实未发布。"
            } else {
                guard let link = URL(string:url), link.scheme == "https", link.host != nil, link.user == nil, link.password == nil else { throw ClientError("请填 HTTPS 作品链接。") }
                record.link = url
                record.state = .published
                record.note = ""
                var m = Reach()
                m.views = try Reach.count(views)
                m.likes = try Reach.count(likes)
                m.comments = try Reach.count(comments)
                m.shares = try Reach.count(shares)
                m.spent = try readNumber(spend)
                m.updated = Date()
                record.reach = m
            }
            try save(record)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

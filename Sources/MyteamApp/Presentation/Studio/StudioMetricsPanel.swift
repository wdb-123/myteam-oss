import SwiftUI
import MyteamCore
import MyteamStudio

struct StudioMetricsPanel: View {
    @Bindable var studio: StudioSession
    @Binding var lead: ProjectsPanel.LeadForm?

    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text(studio.titled ? studio.draft.title : "请先在「创作」中保存作品").scaledFont(.headline).lineLimit(1)
                Spacer()
                let open = Outlet.allCases.filter { studio.draft.available($0) }
                if studio.titled && !open.isEmpty {
                    Menu("登记已发布作品") {
                        ForEach(open,id:\.self) { p in
                            Button(p.title) { studio.selection.manual = p; studio.editing = ReleaseRecord(p) }
                        }
                    }.fixedSize()
                }
            }
            if studio.draft.releases.isEmpty { Text("这份内容还没有回执。可以先登记已发布的链接。").foregroundStyle(Palette.fine) }
            ForEach(studio.draft.releases) { item in
                Divider()
                HStack {
                    VStack(alignment:.leading,spacing:5) {
                        HStack {
                            Text(item.outlet.title).fontWeight(.semibold)
                            Text(item.state.rawValue).foregroundStyle(item.state == .published ? moneyGreen : alertOrange)
                            Text(item.account.isEmpty ? "手工登记" : item.account).lineLimit(1).truncationMode(.middle)
                            if let url = URL(string:item.link), url.scheme == "https" { Link("作品 ↗",destination:url) }
                        }
                        Text(item.note.isEmpty ? dayText(item.date) + " · " + detail(item.reach) : item.note).foregroundStyle(Palette.fine)
                    }
                    Spacer()
                    if item.officialDraftID != nil && item.state == .checking {
                        Button("回读草稿") {
                            studio.checkDraft(item)
                        }
                    }
                    if item.outlet.provider == .overseas && !item.account.isEmpty && item.state != .rejected {
                        Button(item.state == .published ? "拉取数据" : "刷新回执") { studio.refresh(item) }
                    }
                    if item.state == .published {
                        Menu("录入") {
                            Button("录入数据") { studio.editing = item }
                            Button("记线索") { lead = .init(project:studio.draft.project,platform:item.outlet.title,origin:item.id) }
                        }.fixedSize()
                    } else if item.state != .rejected {
                        Button("手动核实") { studio.editing = item }
                    }
                }
            }
        }.card()
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text("渠道表现").scaledFont(.headline)
                Text(studio.draft.project == nil ? "所有项目 · 累计" : "当前项目 · 累计").foregroundStyle(Palette.fine)
                Spacer()
                Button("客户与回款 →") {
                    if studio.saveIfNeeded() { studio.host.navigate(to: .customers) }
                }.buttonStyle(.link)
                if studio.member != nil { Button("请市场复盘") { studio.review() }.buttonStyle(SoftButton(strong:true)) }
            }
            ScrollView(.horizontal) {
                Grid(alignment:.leading,horizontalSpacing:20,verticalSpacing:9) {
                    GridRow {
                        ForEach(["渠道","已发布","播放","互动","登记线索","付费客户","回款 ¥","投入 ¥","获客 ¥"],id:\.self) { Text($0).foregroundStyle(Palette.fine) }
                    }
                    ForEach(Outlet.allCases,id:\.self) { p in
                        let f = studio.figures(p)
                        if f.posts > 0 || f.leads > 0 || studio.draft.releases.contains(where:{ $0.outlet == p }) {
                            GridRow {
                                Text(p.title)
                                Text("\(f.posts)")
                                Text(f.views.map(String.init) ?? "—")
                                Text(f.interactions.map(String.init) ?? "—")
                                Text("\(f.leads)")
                                Text("\(f.paying)")
                                Text(number(f.received))
                                Text(number(f.spend))
                                Text(number(f.cac))
                            }
                        }
                    }
                }.monospacedDigit().fixedSize(horizontal:true,vertical:false)
            }.fixedSize(horizontal:false,vertical:true)
            Text("按最新累计值统计，互动 = 赞 + 评论 + 分享；缺值不补零。客户按项目及来源匹配，每个客户档案只算一次，净回款 > 0 计付费。获客成本 = 已登记作品投入 ÷ 付费客户数，非财务入账。").foregroundStyle(Palette.fine).fixedSize(horizontal:false,vertical:true)
        }.card()
    }
    private func detail(_ m: Reach) -> String {
        guard let date = m.updated else { return "暂无指标" }
        return (m.imported ? "接口" : "手填") + " " + dayText(date) + " · 播放 " + (m.views.map(String.init) ?? "—") + " · 互动 " + (m.interactions.map(String.init) ?? "—")
    }
}

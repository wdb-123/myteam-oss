import SwiftUI
import MyteamCore

struct StudioDailyPanel: View {
    @Bindable var studio: StudioSession
    @Binding var lead: ProjectsPanel.LeadForm?

    var body: some View {
        let campaigns = studio.host.business.campaigns ?? []
        let releases = campaigns.flatMap(\.releases).filter { $0.state == .published }
        let rows = releases.compactMap { $0.daily?[StudioDay.key(studio.day)] }
        let total = StudioDay.total(rows)
        return VStack(alignment:.leading,spacing:14) {
            HStack {
                DatePicker("登记日期",selection:$studio.day,in:...Date(),displayedComponents:.date).fixedSize()
                if !Calendar.current.isDateInToday(studio.day) { Button("今天") { studio.day = Date() }.buttonStyle(.link) }
                Spacer()
                Text("已填 \(rows.count) 条").foregroundStyle(Palette.fine)
                Button("登记新作品") { studio.registering = true }.buttonStyle(SoftButton())
            }
            HStack(spacing:10) {
                stat("新增播放", total.views)
                stat("新增互动", total.interactions)
                stat("新增线索", total.leads)
                stat("有效线索", total.qualified)
            }
            HStack {
                Text("各平台作品").scaledFont(.headline)
                Spacer()
                Text("只统计当天已登记作品 · 缺项显示 —").scaledFont(.caption).foregroundStyle(Palette.fine)
            }
            if releases.isEmpty {
                ContentUnavailableView("还没有已发布作品",systemImage:"calendar.badge.plus",description:Text("点右上角「登记新作品」，也可以直接登记在其他地方发布的视频。")).frame(height:210)
            }
            ForEach(campaigns) { work in
                ForEach(work.releases.filter { $0.state == .published }) { entry in
                    let row = entry.daily?[StudioDay.key(studio.day)]
                    HStack {
                        PlatformIcon(outlet:entry.outlet)
                        VStack(alignment:.leading,spacing:5) {
                            Text(work.title + " · " + entry.outlet.title).fontWeight(.medium).lineLimit(1)
                            Text(row.map { "播放 \($0.views.map(String.init) ?? "—")    互动 \($0.interactions.map(String.init) ?? "—")    线索 \($0.leads.map(String.init) ?? "—")    有效 \($0.qualified.map(String.init) ?? "—")    投入 ¥\(number($0.cost))" } ?? "当天未填")
                                .foregroundStyle(Palette.fine).scaledFont(.callout)
                        }
                        Spacer()
                        Button(row == nil ? "录入" : "修改") { studio.dailyRecord = entry }.buttonStyle(SoftButton(strong:row == nil))
                        Menu { Button("记客户") { lead = .init(project:work.project,platform:entry.outlet.title,origin:entry.id,day:studio.day) } }
                            label: { Image(systemName:"ellipsis") }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    }.padding(12).background(Palette.page,in:RoundedRectangle(cornerRadius:10))
                }
            }
        }
    }
    private func stat(_ title:String,_ value:Int?) -> some View {
        VStack(alignment:.leading,spacing:6) {
            Text(title).foregroundStyle(Palette.fine)
            Text(value.map(String.init) ?? "—").scaledFont(.title2.bold()).monospacedDigit()
        }.padding(13).frame(maxWidth:.infinity,alignment:.leading).background(Palette.page,in:RoundedRectangle(cornerRadius:10))
    }
}

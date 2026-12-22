import AppKit
import SwiftUI
import MyteamCore

/// Public posts that look like leads. Sales scores them; the user replies on the platform in person.
struct RadarPanel: View {
    let store: DemoStore
    /// The new customer, so the page can show it.
    let added: (UUID) -> Void
    @State private var material = ""
    @State private var settings = false

    var body: some View {
        let radar = store.radar
        let leads = radar.open
        let member = store.radarMember
        let blocked = store.radarBlocked
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("客户雷达").font(.system(size: 18, weight: .bold))
                    Text(summary(radar, member: member)).foregroundStyle(Palette.fine).lineLimit(1)
                }
                Spacer()
                Button("关键词") { settings = true }.buttonStyle(SoftButton())
            }
            HStack(alignment: .bottom) {
                TextField("粘贴帖子链接或搜索结果页的文字", text: $material, axis: .vertical)
                    .lineLimit(1...4).textFieldStyle(.roundedBorder)
                Button("交给\(member?.shortName ?? "销售")判断") {
                    do { try store.reviewLeads(material); material = "" } catch { store.warning = error.localizedDescription }
                }.buttonStyle(SoftButton(strong: true))
                    .disabled(blocked != nil || material.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let blocked { Text(blocked).font(.callout).foregroundStyle(alertOrange) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if leads.isEmpty {
                        Text("还没有待处理的线索。粘贴链接，或在「关键词」里打开每天汇总。")
                            .foregroundStyle(Palette.fine).padding(.vertical, 24).frame(maxWidth: .infinity)
                    }
                    ForEach(leads) { lead in row(lead, blocked: blocked) }
                }.padding(1)
            }
            Text(Radar.notice).font(.caption).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
        }
        .sheet(isPresented: $settings) { RadarSettings(store: store) }
    }

    private func summary(_ radar: Radar, member: Role?) -> String {
        let words = radar.keywords.isEmpty ? "还没设关键词" : "关键词 " + radar.keywords.prefix(6).joined(separator: "、") + (radar.keywords.count > 6 ? " 等" : "")
        guard let routine = store.radarRoutine else { return words + " · 只看你粘贴的链接" }
        return words + " · \(routine.rhythm) \(routine.time) 由\(member?.shortName ?? "销售")汇总打分" + (routine.paused ? "（已暂停）" : "")
    }

    private func row(_ lead: Lead, blocked: String?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("\(lead.score)").font(.system(size: 15, weight: .bold)).monospacedDigit()
                    .foregroundStyle(lead.score >= 70 ? moneyGreen : lead.score >= 40 ? Palette.ink : Palette.fine)
                    .help("评分：越高越可能付钱")
                Text(lead.platform).fontWeight(.semibold)
                if !lead.name.isEmpty { Text(lead.name).lineLimit(1) }
                if lead.company { Text("公司").font(.caption).foregroundStyle(Palette.fine) }
                Spacer()
                Text(projectDay(lead.found)).font(.caption).foregroundStyle(Palette.fine)
            }
            if !lead.excerpt.isEmpty { Text("“\(lead.excerpt)”").textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            if !lead.reason.isEmpty { Text(lead.reason).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true) }
            if let contact = lead.contact { Text("公开商务联系：\(contact)").font(.callout).foregroundStyle(Palette.fine).textSelection(.enabled) }
            if let reply = lead.reply {
                VStack(alignment: .leading, spacing: 4) {
                    Text("回复草稿 · 请自己到平台上发").font(.caption).foregroundStyle(Palette.fine)
                    Text(reply).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }.padding(8).frame(maxWidth: .infinity, alignment: .leading).background(Palette.paper, in: RoundedRectangle(cornerRadius: 6))
            }
            HStack(spacing: 8) {
                if let url = URL(string: lead.link), url.scheme == "https" || url.scheme == "http" {
                    Link("打开原文", destination: url).help(lead.link)
                }
                Spacer()
                if let reply = lead.reply {
                    Button("复制回复") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(reply, forType: .string)
                    }.buttonStyle(SoftButton())
                } else {
                    Button("起草回复") {
                        do { try store.draftReply(lead) } catch { store.warning = error.localizedDescription }
                    }.buttonStyle(SoftButton()).disabled(blocked != nil)
                }
                Button("加入客户") {
                    do { added(try store.addLead(lead)) } catch { store.warning = error.localizedDescription }
                }.buttonStyle(SoftButton(strong: true))
                Button("忽略") { store.ignoreLead(lead) }.buttonStyle(SoftButton())
            }
        }.card(0.6)
    }
}

private struct RadarSettings: View {
    let store: DemoStore
    @State private var keywords: String
    @State private var excluded: String
    @State private var daily: Bool
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    init(store: DemoStore) {
        self.store = store
        let radar = store.radar
        _keywords = State(initialValue: radar.keywords.joined(separator: "、"))
        _excluded = State(initialValue: radar.excluded.joined(separator: "、"))
        _daily = State(initialValue: store.radarRoutine != nil)
    }

    var body: some View {
        let member = store.radarMember
        VStack(alignment: .leading, spacing: 14) {
            Text("客户雷达关键词").font(.title2.bold())
            Form {
                TextField("关键词", text: $keywords, prompt: Text("如：求推荐 CRM、有没有自动记账工具"), axis: .vertical).lineLimit(2...4)
                TextField("排除词", text: $excluded, prompt: Text("如：招聘、代理、广告"))
                Toggle("每天 9:00 由\(member?.shortName ?? "销售")用公开搜索汇总打分", isOn: $daily).disabled(member == nil || !store.live)
            }
            Text("用顿号或逗号分隔。写对方会怎么说，例如「有没有…推荐」，比写产品名更容易找到要买的人。每天汇总只用公开搜索，每个平台最多搜 3 次，结果也会存到「每日任务」。")
                .font(.callout).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    do { try store.saveRadar(keywords: keywords, excluded: excluded, daily: daily); dismiss() }
                    catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
            }
        }.textFieldStyle(.roundedBorder).padding(22).frame(width: 520).foregroundStyle(Palette.ink).background(Palette.paper)
    }
}

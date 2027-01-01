import AppKit
import SwiftUI
import MyteamCore
import MyteamRadar

/// Public posts that look like leads. Sales scores them; the user replies on the platform in person.
struct RadarPanel: View {
    let store: AppStore
    /// The new customer, so the page can show it.
    let added: (UUID) -> Void
    @State private var material = ""
    @State private var settings = false
    @State private var outcome: String?

    var body: some View {
        let radar = store.radar
        let leads = radar.open
        let member = store.radarMember
        let blocked = store.radarBlocked
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("客户雷达").scaledFont(.system(size: 18, weight: .bold))
                    Text(summary(radar, member: member)).foregroundStyle(Palette.fine).lineLimit(1)
                }
                Spacer()
                Button("设置") { settings = true }.buttonStyle(SoftButton())
                if radar.daily == true {
                    Button(store.radarSearching ? "搜索中…" : "现在搜一轮") {
                        Task { outcome = await store.searchRadar() }
                    }.buttonStyle(SoftButton(strong: true))
                        .disabled(blocked != nil || store.radarSearching || radar.terms.isEmpty)
                        .help("用全部搜索词，在 \(store.radarSources.map(\.rawValue).joined(separator: "、")) 上搜上次之后的新内容，交给\(member?.shortName ?? "销售")打分")
                } else {
                    Button("开启自动搜索") {
                        do {
                            try store.startRadar()
                            outcome = radar.terms.isEmpty ? "已请\(member?.shortName ?? "销售")根据公司的产品想搜索词，想好后会自动搜第一轮。" : "已开启，正在搜第一轮。"
                        } catch { store.warning = error.localizedDescription }
                    }.buttonStyle(SoftButton(strong: true)).disabled(blocked != nil)
                        .help("\(member?.shortName ?? "销售")自己想搜索词，Myteam 每天搜一轮，\(member?.shortName ?? "销售")调整搜索词后再搜，每天最多 \(Radar.roundLimit) 轮")
                }
            }
            ForEach(store.radarWanted, id: \.source) { item in RadarKeyCard(store: store, source: item.source, reason: item.reason, member: member) }
            if let outcome { Text(outcome).scaledFont(.callout).foregroundStyle(Palette.fine) }
            HStack(alignment: .bottom) {
                TextField("粘贴帖子链接或搜索结果页的文字", text: $material, axis: .vertical)
                    .lineLimit(1...4).textFieldStyle(.roundedBorder)
                Button("交给\(member?.shortName ?? "销售")判断") {
                    do { try store.reviewLeads(material); material = "" } catch { store.warning = error.localizedDescription }
                }.buttonStyle(SoftButton())
                    .disabled(blocked != nil || material.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let blocked { Text(blocked).scaledFont(.callout).foregroundStyle(alertOrange) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if leads.isEmpty {
                        Text(radar.daily == true ? "还没有待处理的线索。自动搜索开着，有新线索会出现在这里。" : "还没有待处理的线索。点「开启自动搜索」，销售会自己想搜索词并开始找。")
                            .foregroundStyle(Palette.fine).padding(.vertical, 24).frame(maxWidth: .infinity)
                    }
                    ForEach(leads) { lead in row(lead, blocked: blocked) }
                }.padding(1)
            }
            Text(Radar.notice).scaledFont(.caption).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
        }
        .sheet(isPresented: $settings) { RadarSettings(store: store) }
    }

    private func summary(_ radar: Radar, member: Role?) -> String {
        let who = member?.shortName ?? "销售"
        let terms = radar.terms
        let last = radar.searched.map { " · 上次搜索 " + $0.formatted(date: .abbreviated, time: .shortened) } ?? ""
        if radar.daily == true {
            if terms.isEmpty { return "自动搜索 · \(who)正在想搜索词" }
            return "自动搜索 · \(terms.count) 个搜索词 · 每天 \(Radar.sweepHour):00 起，\(who)调整后再搜" + last
        }
        if let routine = store.radarRoutine { return "\(routine.rhythm) \(routine.time) 由\(who)上网汇总（旧方式，点「开启自动搜索」换成新方式）" }
        return (terms.isEmpty ? "还没开启" : "\(terms.count) 个搜索词 · 自动搜索没开") + last
    }

    private func row(_ lead: Lead, blocked: String?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("\(lead.score)").scaledFont(.system(size: 15, weight: .bold)).monospacedDigit()
                    .foregroundStyle(lead.score >= 70 ? moneyGreen : lead.score >= 40 ? Palette.ink : Palette.fine)
                    .help("评分：越高越可能付钱")
                Text(lead.platform).fontWeight(.semibold)
                if !lead.name.isEmpty { Text(lead.name).lineLimit(1) }
                if lead.company { Text("公司").scaledFont(.caption).foregroundStyle(Palette.fine) }
                Spacer()
                Text(projectDay(lead.found)).scaledFont(.caption).foregroundStyle(Palette.fine)
            }
            if !lead.excerpt.isEmpty { Text("“\(lead.excerpt)”").textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            if !lead.reason.isEmpty { Text(lead.reason).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true) }
            if let contact = lead.contact { Text("公开商务联系：\(contact)").scaledFont(.callout).foregroundStyle(Palette.fine).textSelection(.enabled) }
            if let reply = lead.reply {
                VStack(alignment: .leading, spacing: 4) {
                    Text("回复草稿 · 请自己到平台上发").scaledFont(.caption).foregroundStyle(Palette.fine)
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
    let store: AppStore
    @State private var keywords: String
    @State private var excluded: String
    @State private var queries: String
    @State private var daily: Bool
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    init(store: AppStore) {
        self.store = store
        let radar = store.radar
        _keywords = State(initialValue: radar.keywords.joined(separator: "、"))
        _excluded = State(initialValue: radar.excluded.joined(separator: "、"))
        _queries = State(initialValue: (radar.queries ?? []).joined(separator: "、"))
        _daily = State(initialValue: radar.daily == true || store.radarRoutine != nil)
    }

    var body: some View {
        let member = store.radarMember
        VStack(alignment: .leading, spacing: 14) {
            Text("客户雷达设置").scaledFont(.title2.bold())
            Form {
                TextField("关键词", text: $keywords, prompt: Text("可不填，\(member?.shortName ?? "销售")会根据公司产品自己想"), axis: .vertical).lineLimit(2...4)
                TextField("搜索词", text: $queries, prompt: Text("\(member?.shortName ?? "销售")看完结果后会自动补充"), axis: .vertical).lineLimit(2...4)
                TextField("排除词", text: $excluded, prompt: Text("如：招聘、代理、广告"))
                Toggle("自动搜索：每天 \(Radar.sweepHour):00 起搜一轮，\(member?.shortName ?? "销售")调整搜索词后再搜", isOn: $daily).disabled(member == nil || !store.live)
            }
            Text("用顿号或逗号分隔，最多搜 \(Radar.termLimit) 个词。写对方会怎么说，例如「有没有…推荐」「looking for …」，比写产品名更容易找到要买的人。批量搜索只用 \(store.radarSources.map(\.rawValue).joined(separator: "、")) 的公开接口，不登录任何平台；在「岗位能力」的「信息来源」里加上 Brave 全网搜索的密钥，就能用「site:zhihu.com …」这类搜索词搜知乎、V2EX、小红书、Reddit。")
                .scaledFont(.callout).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    do { try store.saveRadar(keywords: keywords, excluded: excluded, queries: queries, daily: daily); dismiss() }
                    catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
            }
        }.textFieldStyle(.roundedBorder).padding(22).frame(width: 520).foregroundStyle(Palette.ink).background(Palette.paper)
    }
}

/// Sales asked for a source. The user only signs in and allows it; Myteam opens the page and keeps the key.
private struct RadarKeyCard: View {
    let store: AppStore
    let source: CollectRequest.Source
    let reason: String
    let member: Role?
    @State private var key = ""
    @State private var error: String?

    var body: some View {
        let setup = Radar.setup(source)
        VStack(alignment: .leading, spacing: 8) {
            Text("\(member?.shortName ?? "销售")建议开通 \(source.rawValue)").fontWeight(.semibold)
            if !reason.isEmpty { Text(reason).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true) }
            ForEach(Array(setup.steps.enumerated()), id: \.offset) { index, step in
                Text("\(index + 1). \(step)").fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                if let url = URL(string: setup.page) {
                    Button("打开网页") { NSWorkspace.shared.open(url) }.buttonStyle(SoftButton(strong: key.isEmpty))
                }
                SecureField("粘贴密钥", text: $key).textFieldStyle(.roundedBorder)
                Button("保存") {
                    do { try store.saveRadarKey(key, for: source); key = "" } catch { self.error = error.localizedDescription }
                }.buttonStyle(SoftButton(strong: !key.isEmpty)).disabled(key.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Text("密钥只存进这台 Mac 的钥匙串，只发给 \(source.rawValue)，AI 看不到。不需要填账号密码。").scaledFont(.caption).foregroundStyle(Palette.fine)
            if let error { Text(error).scaledFont(.callout).foregroundStyle(.red) }
        }.card(0.6)
    }
}

import SwiftUI
import MyteamCore

struct ChannelDesk: View {
    enum Pane: String, CaseIterable { case plans = "发布计划", official = "公众号授权", accounts = "扫码账号", cloud = "AiToEarn" }
    let visible: Bool
    let campaign: Campaign
    let replies: [String]
    let campaigns: [Campaign]
    let review: UUID?
    let save: (Campaign) throws -> Void
    let activate: (Campaign) -> Void
    let handoff: (ChannelPlan,UUID?) -> Void
    let verify: (ReleaseRecord) -> Void
    let ask: () -> Void
    let choose: () -> Void
    @Binding var pane: Pane
    @Binding var edit: ChannelPlan?
    @Binding var confirm: ChannelPlan?
    @State private var remove: ChannelPlan?
    @State private var checked: UUID?
    @State private var message = ""
    @State private var all = false

    var body: some View {
        if let item = edit {
            PlanEditor(plan:item,campaign:campaign,replies:replies,dismiss:{ edit = nil }) { updated in
                var copy = campaign
                if copy.title.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { copy.title = updated.title }
                try copy.putPlan(updated)
                try save(copy)
                message = ""
            }
        } else if let item = confirm {
            VStack(alignment:.leading,spacing:14) {
                Text(item.action).font(.title2.bold())
                Text([item.outlet.title,item.route.rawValue,item.route == .cloud ? (item.international ? "国际站" : "中国站") : "",item.account].filter{ !$0.isEmpty }.joined(separator:" · "))
                    .foregroundStyle(Palette.ink)
                if item.route == .official { Text("封面素材 ID　" + (item.coverID ?? "")).lineLimit(2) }
                if item.outlet == .wechat {
                    Text("成片　" + (campaign.assets?.first{ $0.id == item.filmID }?.name ?? "未选择")).lineLimit(2)
                }
                ScrollView {
                    Text(item.copy).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
                }.frame(height:175).card()
                Text(item.notice).foregroundStyle(Palette.fine).fixedSize(horizontal:false,vertical:true)
                if campaign.project != nil {
                    Toggle("已核对本次文案及素材与项目审核版一致", isOn:Binding(get:{ checked != nil && checked == review },set:{ checked = $0 ? review : nil }))
                }
                HStack {
                    Button("取消") { confirm = nil }
                    Spacer()
                    Button("确认并继续") {
                        confirm = nil
                        handoff(item,checked)
                    }.buttonStyle(SoftButton(strong:true)).disabled(campaign.project != nil && (checked == nil || checked != review))
                }
            }.card()
        } else {
            HStack {
                Picker("渠道运营",selection:$pane) {
                    ForEach(Pane.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().pickerStyle(.segmented).frame(maxWidth:370,alignment:.leading)
                Spacer()
            }
            if !message.isEmpty { Text(message).foregroundStyle(alertOrange) }
            switch pane {
            case .plans: plans
            case .official: WeChatAccountPanel(visible:visible)
            case .accounts: LocalSessions()
            case .cloud: CloudChannels()
            }
        }
    }

    private var schedule: [(Campaign,ChannelPlan)] {
        let works = all ? [campaign] + campaigns.filter { $0.id != campaign.id } : [campaign]
        return works.flatMap { work in (work.channelPlans ?? []).map { (work,$0) } }
            .sorted { ($0.1.planned ?? .distantFuture) < ($1.1.planned ?? .distantFuture) }
    }

    private var plans: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                VStack(alignment:.leading,spacing:4) {
                    Text(campaign.title.isEmpty ? "新作品" : campaign.title).font(.title3.bold()).lineLimit(1)
                    Text("排期时间仅作提醒，不会自动发送。").foregroundStyle(Palette.fine)
                }
                Spacer()
                Button("请市场改稿",action:ask).buttonStyle(SoftButton())
                Button("选择成片",action:choose).buttonStyle(SoftButton())
            }
            HStack(spacing:10) {
                ForEach(Outlet.studioChannels) { outlet in
                    let plan = campaign.channelPlans?.first { $0.outlet == outlet }
                    Button {
                        edit = plan ?? ChannelPlan(outlet,campaign:campaign)
                    } label: {
                        VStack(alignment:.leading,spacing:12) {
                            HStack {
                                PlatformIcon(outlet:outlet)
                                Text(outlet.title).fontWeight(.semibold)
                                Spacer()
                                Image(systemName:plan == nil ? "plus.circle" : "square.and.pencil").foregroundStyle(Palette.ink)
                            }
                            Text(outlet == .officialAccount ? "文章 · 官方草稿" : outlet == .wechat ? "视频 · 存入草稿" : "笔记 · 人工确认")
                                .font(.callout).foregroundStyle(Palette.fine)
                        }.frame(maxWidth:.infinity,alignment:.leading).padding(10)
                        .background(Palette.paper,in:RoundedRectangle(cornerRadius:9))
                        .overlay(RoundedRectangle(cornerRadius:9).stroke(Palette.rule.opacity(0.45)))
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(!campaign.available(outlet))
                }
            }
            HStack {
                Text("排期与核对").font(.headline)
                Spacer()
                Picker("范围",selection:$all) {
                    Text("本作品").tag(false); Text("全部作品").tag(true)
                }.labelsHidden().frame(width:120)
            }
            if schedule.isEmpty {
                VStack(spacing:9) {
                    Image(systemName:"calendar.badge.plus").font(.title2).foregroundStyle(Palette.ink)
                    Text("还没有发布计划").fontWeight(.semibold)
                    Text("点上方平台创建第一份稿件，也可以先让市场总监准备三个版本。").foregroundStyle(Palette.fine)
                }.frame(maxWidth:.infinity).padding(.vertical,20).card()
            }
            ForEach(schedule,id:\.1.id) { work, plan in
                row(work,plan)
            }
        }
        .alert("删除这份本地计划？",isPresented:Binding(get:{ remove != nil },set:{ if !$0 { remove = nil } }),presenting:remove) { p in
            Button("取消",role:.cancel) {}
            Button("删除",role:.destructive) {
                var copy = campaign
                copy.channelPlans?.removeAll { $0.id == p.id }
                do { try save(copy) } catch { message = error.localizedDescription }
            }
        } message: { p in Text(p.title + " · 不影响平台内容和已有回执。") }
    }

    private func row(_ work: Campaign,_ plan: ChannelPlan) -> some View {
        let pending = work.releases.first { $0.outlet == plan.outlet && $0.state != .rejected }
        return HStack(spacing:12) {
            PlatformIcon(outlet:plan.outlet)
            VStack(alignment:.leading,spacing:5) {
                Text(plan.title).fontWeight(.semibold).lineLimit(1)
                HStack {
                    Text(plan.planned?.formatted(.dateTime.locale(Locale(identifier:"zh_CN")).month().day().hour().minute()) ?? "未排期")
                    Text(plan.outlet.title)
                    Text(plan.route == .local && plan.account.isEmpty ? "待选账号" : plan.account.isEmpty ? plan.route.rawValue : plan.account)
                    if pending == nil && work.receipt(for:plan)?.state == .rejected { Text("已核实未发布").foregroundStyle(alertOrange) }
                    if let pending { Text(pending.state.rawValue).foregroundStyle(pending.state == .published ? moneyGreen : alertOrange) }
                }.foregroundStyle(Palette.fine).font(.callout).lineLimit(1)
            }
            Spacer()
            if work.id != campaign.id {
                Button("切换作品") { activate(work) }
            } else if let pending {
                Button(pending.state == .published ? "查看数据" : "核实回执") { verify(pending) }
            } else {
                Button("核对交接") {
                    message = ""
                    do {
                        try plan.validate()
                        if plan.route == .official && !WeChatOfficial.aliases.contains(plan.account) {
                            throw ClientError("请到「公众号授权」连接账号后再选择。")
                        }
                        if plan.route == .local && !SocialUpload.aliases(for:plan.outlet).contains(plan.account) {
                            throw ClientError("请到「扫码账号」连接，然后在计划中重新选择代号。")
                        }
                        if campaign.project != nil && (review == nil || plan.title != campaign.title || plan.body != campaign.caption || plan.filmID != campaign.selectedFilm) {
                            throw ClientError("请先完成项目审核，并让计划与当前作品标题、文案及成片一致。")
                        }
                        checked = nil
                        confirm = plan
                    } catch { message = error.localizedDescription }
                }.buttonStyle(SoftButton(strong:true))
                Menu {
                    Button("编辑计划") { edit = plan }
                    Button("删除本地计划…",role:.destructive) { remove = plan }
                } label: {
                    Label("计划操作",systemImage:"ellipsis.circle").labelStyle(.iconOnly)
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("编辑或删除计划")
            }
        }.card()
    }
}

private struct PlanEditor: View {
    @State var plan: ChannelPlan
    let campaign: Campaign
    let replies: [String]
    let dismiss: () -> Void
    let save: (ChannelPlan) throws -> Void
    @State private var error = ""
    @State private var covers: [WeChatOfficial.Cover] = []
    @State private var loading = false
    @State private var request: Task<Void,Never>?
    var body: some View {
        VStack(alignment:.leading,spacing:13) {
            HStack {
                PlatformIcon(outlet:plan.outlet)
                Text(plan.outlet.title + " · 编辑计划").font(.title3.bold())
                Spacer()
                let versions = replies.compactMap { ChannelCopy.extract($0,outlet:plan.outlet) }
                Menu("导入市场稿") {
                    ForEach(versions.indices,id:\.self) { n in
                        Button(versions[n].title) {
                            plan.title = versions[n].title
                            plan.body = versions[n].body
                        }
                    }
                }.fixedSize().disabled(versions.isEmpty).help("从最近十条市场回复中提取该平台的标题和正文")
                Button("沿用作品文案") { plan.title = campaign.title; plan.body = campaign.caption }
            }
            TextField("标题",text:$plan.title).textFieldStyle(.roundedBorder)
            Text(plan.outlet == .officialAccount ? "文章正文 · 纯文本" : "发布文案")
            TextEditor(text:$plan.body).font(.body).padding(6).frame(height:125)
                .scrollContentBackground(.hidden).background(Palette.page,in:RoundedRectangle(cornerRadius:7))
            Picker("交接方式",selection:$plan.route) {
                ForEach(ChannelPlan.Route.allCases.filter { plan.outlet == .officialAccount ? $0 != .local : $0 != .official },id:\.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).onChange(of:plan.route) { _,_ in plan.account = "" }
            if plan.route == .official {
                Picker("官方授权账号",selection:$plan.account) {
                    Text("请选择已授权的公众号").tag("")
                    ForEach(WeChatOfficial.aliases,id:\.self) { Text($0).tag($0) }
                }
                coverSelection
                Text("可先保存计划，再到「公众号授权」连接。封面需使用同一账号的永久素材。").foregroundStyle(Palette.fine)
            } else if plan.route == .local {
                Picker("本机账号",selection:$plan.account) {
                    Text("请选择已扫码的代号").tag("")
                    ForEach(SocialUpload.aliases(for:plan.outlet),id:\.self) { Text($0).tag($0) }
                }
                if !SocialUpload.aliases(for:plan.outlet).contains(plan.account) { Text("可先保存，稍后到「扫码账号」连接。").foregroundStyle(Palette.fine) }
            } else {
                HStack {
                    if plan.route == .cloud {
                        Picker("站点",selection:$plan.international) { Text("中国站").tag(false); Text("国际站").tag(true) }.frame(width:155)
                    }
                    TextField("目标账号备注（可选，勿填密码）",text:$plan.account).textFieldStyle(.roundedBorder)
                }
            }
            if plan.outlet == .wechat {
                Text("当前成片　" + (campaign.assets?.first{ $0.id == campaign.selectedFilm }?.name ?? "请在多平台发布页选择 MP4")).lineLimit(1)
            }
            Text(plan.notice).foregroundStyle(Palette.fine).fixedSize(horizontal:false,vertical:true)
            HStack {
                Toggle("安排时间",isOn:Binding(get:{plan.planned != nil},set:{plan.planned = $0 ? Date() : nil}))
                if plan.planned != nil { DatePicker("",selection:Binding(get:{plan.planned ?? Date()},set:{plan.planned = $0})).labelsHidden() }
                Spacer()
                Text("仅作排期").foregroundStyle(Palette.fine)
            }
            if !error.isEmpty { Text(error).foregroundStyle(alertOrange) }
            HStack {
                Button("取消") { dismiss() }
                Spacer()
                Button("保存计划") {
                    plan.filmID = campaign.selectedFilm
                    do { try save(plan); dismiss() } catch { self.error = error.localizedDescription }
                }.buttonStyle(SoftButton(strong:true)).disabled(plan.title.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            }
        }.card()
        .onDisappear { request?.cancel() }
        .onChange(of:plan.account) { _,_ in
            request?.cancel()
            covers = []
            plan.coverID = nil
        }
        .onAppear {
            if plan.outlet == .officialAccount && plan.route == .local {
                plan.route = .official
                plan.account = ""
                error = "旧版公众号模拟登录已停用，请重新选择官方授权账号。"
            }
        }
    }
    private var coverSelection: some View {
        HStack {
            TextField("封面永久图片素材 ID",text:Binding(get:{ plan.coverID ?? "" },set:{ plan.coverID = $0 }))
                .textFieldStyle(.roundedBorder)
            if !covers.isEmpty {
                Menu("选择封面") {
                    ForEach(covers) { cover in
                        Button(cover.name + " · " + String(cover.id.suffix(6))) { plan.coverID = cover.id }
                    }
                }.fixedSize()
            }
            Button(loading ? "正在读取…" : "读取最近 20 张") {
                let alias = plan.account
                loading = true
                error = ""
                request = Task {
                    defer { loading = false }
                    do {
                        let items = try await WeChatOfficial().covers(alias)
                        guard !Task.isCancelled, plan.account == alias else { return }
                        covers = items
                        if items.isEmpty { error = "公众号还没有永久图片素材，请先在微信后台添加。" }
                    } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
                }
            }.buttonStyle(SoftButton()).disabled(loading || plan.account.isEmpty)
        }
    }
}

private struct LocalSessions: View {
    @State private var outlet = Outlet.rednote
    @State private var alias = ""
    @State private var accounts: [String] = []
    @State private var checked = Set<String>()
    @State private var forget: String?
    @State private var status = ""
    @State private var running: Task<Void,Never>?
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Text("Social Auto Upload").font(.headline)
                Spacer()
                Text(SocialUpload.installed ? "本机已安装" : "未安装").foregroundStyle(SocialUpload.installed ? moneyGreen : alertOrange)
                Link("项目说明 ↗",destination:URL(string:"https://github.com/dreammis/social-auto-upload")!)
            }
            Text("小红书和视频号扫码后，会话保存在本机钥匙串。微信公众号请使用「公众号授权」。").foregroundStyle(Palette.fine)
            if !SocialUpload.legacyAliases(for:outlet).isEmpty {
                Button("将旧会话迁入 Mac 钥匙串") {
                    do {
                        let count = try SocialUpload.migrate()
                        accounts = SocialUpload.aliases(for:outlet)
                        status = "已迁移 \(count) 个会话并校验。"
                    } catch { status = error.localizedDescription }
                }.buttonStyle(SoftButton()).disabled(running != nil)
            }
            Picker("平台",selection:$outlet) {
                ForEach([Outlet.rednote, .wechat]) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented).labelsHidden().disabled(running != nil)
            HStack {
                TextField("新账号代号，如 brand_cn",text:$alias).textFieldStyle(.roundedBorder)
                    .disabled(running != nil)
                Button("扫码连接") { connect(alias,true) }.buttonStyle(SoftButton(strong:true))
                    .disabled(!SocialUpload.installed || running != nil || alias.isEmpty || accounts.contains(alias))
            }
            if !SocialUpload.installed {
                Text("在项目根目录运行 bash scripts/install-studio-sau.sh 后重新进入。").textSelection(.enabled)
            }
            if accounts.isEmpty { Text("尚无本机会话").foregroundStyle(Palette.fine) }
            ForEach(accounts,id:\.self) { name in
                HStack {
                    PlatformIcon(outlet:outlet)
                    Text(name).fontWeight(.semibold)
                    Text(checked.contains(name) ? "本次校验通过" : "待校验").foregroundStyle(checked.contains(name) ? moneyGreen : Palette.fine)
                    Spacer()
                    Button("校验") { connect(name,false) }
                    Menu("更多") {
                        Button("重新连接") { connect(name,true) }
                        Button("移除…",role:.destructive) { forget = name }
                    }.menuStyle(.borderlessButton).fixedSize()
                }.disabled(running != nil)
            }
            HStack {
                if running != nil { ProgressView().controlSize(.small) }
                Text(status).foregroundStyle(Palette.ink)
                Spacer()
                if running != nil { Button("取消等待") { running?.cancel() } }
            }
        }.card()
        .onAppear { accounts = SocialUpload.aliases(for:outlet) }
        .onChange(of:outlet) { _,_ in accounts = SocialUpload.aliases(for:outlet); checked = []; alias = ""; status = "" }
        .onDisappear { running?.cancel() }
        .alert("移除此账号的本机会话？",isPresented:Binding(get:{ forget != nil },set:{ if !$0 { forget = nil } }),presenting:forget) { name in
            Button("取消",role:.cancel) {}
            Button("移除",role:.destructive) {
                do {
                    try SocialUpload.forget(outlet,alias:name)
                    accounts = SocialUpload.aliases(for:outlet)
                    checked.remove(name)
                    status = "本机会话已移除。"
                } catch { status = "无法移除，请检查文件权限。" }
            }
        } message: { name in Text(outlet.title + " · " + name + "，不会撤销平台端授权或删除平台作品。") }
    }

    private func connect(_ name: String,_ login: Bool) {
        guard running == nil else { return }
        checked.remove(name)
        status = login ? "请在弹出的窗口完成登录，随后将自动校验。" : "正在校验…"
        running = Task {
            defer { running = nil; accounts = SocialUpload.aliases(for:outlet) }
            do {
                try await SocialUpload.connect(outlet,alias:name,login:login)
                checked.insert(name)
                status = name + " 已通过校验。发布前请核实平台内显示的账号。"
                alias = ""
            } catch { status = Task.isCancelled ? "已取消等待。" : error.localizedDescription }
        }
    }
}

private struct CloudChannels: View {
    @State private var site = AiToEarn.Site.china
    @State private var result = ""
    @State private var status = ""
    @State private var running: Task<Void,Never>?
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Text("AiToEarn").font(.title3.bold())
                Picker("站点",selection:$site) {
                    ForEach(AiToEarn.Site.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().frame(width:112).disabled(running != nil)
                Spacer()
                Link("打开站点 ↗",destination:site.home)
                Button("浏览器授权") { load(.platforms,login:true) }.buttonStyle(SoftButton(strong:true)).disabled(running != nil)
            }
            Text("使用 Codex OAuth 和本机钥匙串。两站分别连接，当前仅查询渠道、账号和发布记录。结果不发送给 AI，也不写入作品。").foregroundStyle(Palette.fine)
            HStack {
                Menu("查询") {
                    ForEach(AiToEarn.Query.allCases,id:\.self) { q in
                        Button(q.title) { load(q) }
                    }
                }.fixedSize().disabled(running != nil)
                Spacer()
                if running != nil {
                    ProgressView().controlSize(.small)
                    Button("取消等待") { running?.cancel() }
                }
            }
            if !status.isEmpty { Text(status).foregroundStyle(Palette.ink) }
            if !result.isEmpty {
                ScrollView {
                    Text(result).textSelection(.enabled).font(.system(.callout,design:.monospaced)).frame(maxWidth:.infinity,alignment:.leading)
                }.frame(height:220).padding(12).background(Palette.page,in:RoundedRectangle(cornerRadius:9))
            }
        }.card()
        .onChange(of:site) { _,_ in result = ""; status = "" }
        .onDisappear { running?.cancel() }
    }

    private func load(_ query: AiToEarn.Query, login: Bool = false) {
        guard running == nil else { return }
        result = ""
        status = login ? "请在浏览器完成授权，随后将核对站点并查询渠道。" : "查询中…"
        running = Task {
            defer { running = nil }
            do {
                if login { try await AiToEarn.authorize(site) }
                try Task.checkCancellation()
                result = try await AiToEarn.read(site,query)
                status = site.rawValue + " · " + query.title + " · " + Date().formatted(date:.omitted,time:.shortened)
            } catch {
                status = Task.isCancelled ? "已取消等待。" : "未能查询 " + site.rawValue + "。请检查联网、授权和 Codex 版本。 " + error.localizedDescription
            }
        }
    }
}

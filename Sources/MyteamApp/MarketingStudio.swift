import MyteamNavigation
import SwiftUI
import MyteamCore
import MyteamAccounts
import MyteamPublishing
import MyteamVideo
import AVFoundation

private extension StudioSession.Tab {
    var icon:String {
        switch self {
        case .edit: "wand.and.stars"
        case .library: "square.stack"
        case .channels: "calendar.badge.clock"
        case .send: "paperplane"
        case .data: "checklist"
        case .daily: "chart.bar"
        case .accounts: "person.crop.circle"
        }
    }
}

struct MarketingStudio: View {
    typealias Tab = StudioSession.Tab
    @State private var studio: StudioSession
    @State private var channelPane: ChannelDesk.Pane = .plans
    @State private var planEditor: ChannelPlan?
    @State private var planConfirmation: ChannelPlan?
    @State private var player: AVPlayer?
    @State private var confirm = false
    @State private var lead: ProjectsPanel.LeadForm?

    init(store: DemoStore, target: StudioTarget, start: Tab = .channels) {
        _studio = State(initialValue: StudioSession(store: store, target: target, start: start))
    }

    private func leavePage() {
        player?.pause()
        studio.leavePage()
    }

    private func preview(_ url: URL?) {
        player?.pause()
        player = url.map { AVPlayer(url: $0) }
    }

    private var showsAccounts: Bool {
        studio.store.activePage == .studio && !inDetail && (studio.tab == .accounts || studio.tab == .send)
    }

    private var footer: some View {
    HStack {
        if studio.busy { ProgressView().controlSize(.small) }
        Text(studio.status.isEmpty ? footnote : studio.status).font(.callout).foregroundStyle(Palette.fine).lineLimit(2).textSelection(.enabled)
        Spacer()
        if studio.tab == .edit {
            Button("保存") { _ = studio.saveIfNeeded() }.buttonStyle(SoftButton())
            if studio.video != nil { Button("去发布 →") { if studio.saveIfNeeded() { studio.tab = .send } }.buttonStyle(SoftButton(strong:true)) }
        }
        if studio.tab == .send {
            Button("确认分发 · \(studio.selection.chosen.count) 个平台") { if studio.saveIfNeeded() { confirm = true } }
                .buttonStyle(SoftButton(strong:true)).disabled(!studio.canDistribute || studio.selection.chosen.isEmpty || studio.video == nil || !studio.titled || studio.overseas.loading)
        }
    }.frame(minHeight:34)
    }

    var body: some View {
        followed
            .alert("确认对外发布《\(studio.draft.title)》？",isPresented:$confirm) {
                Button("取消",role:.cancel) {}
                Button("确认发布") { studio.send() }
            } message: {
                Text(confirmMessage)
            }
    }

    private var layout: some View {
        VStack(alignment:.leading,spacing:12) {
            header
            GeometryReader { area in
                let minWidth: CGFloat = studio.tab == .channels ? 454 : 620
                ScrollView(area.size.width < minWidth ? [.horizontal,.vertical] : .vertical) {
                    VStack(alignment:.leading,spacing:14) {
                        pageContent
                    }.frame(width:max(minWidth,area.size.width - 4),alignment:.leading).padding(2)
                }.id(studio.tab).id(inDetail)
            }
            Divider()
            footer
        }.font(.system(size:13)).foregroundStyle(Palette.ink)
            .disabled(studio.busy)
    }

    private var watched: some View {
        layout
            .onAppear { studio.reloadFilm(); preview(studio.video) }
            .onChange(of: studio.video) { _, url in preview(url) }
            .task(id: showsAccounts || studio.showAuth) {
                if showsAccounts || studio.showAuth { await studio.refreshAccountInventory() }
            }
            .task(id: showsAccounts) {
                guard showsAccounts, studio.store.usesLocalFile else { return }
                await studio.overseas.restore()
            }
    }

    private var followed: some View {
        watched
            .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in
                guard showsAccounts, studio.store.usesLocalFile, !studio.busy, !confirm else { return }
                Task { await studio.refreshAccountInventory() }
                guard studio.overseas.saved, !studio.overseas.loading, studio.overseas.choices.isEmpty else { return }
                Task { await studio.overseas.restore() }
            }
            .onChange(of:studio.overseas.current) { old, new in
                studio.selection.reconcile(old, new)
            }
            .onDisappear { leavePage() }
            .onChange(of:studio.store.activePage == .studio) { _, visible in
                if !visible { leavePage() }
            }
            .onChange(of:studio.tab) { previous, value in
                // Switching between these tabs must not cancel a pending restore.
                if showsAccounts, studio.store.usesLocalFile, previous == .send || previous == .accounts {
                    Task { await studio.overseas.restore() }
                }
                player?.pause()
                if value != .accounts { studio.key = "" }
            }
    }

    private var confirmMessage: String {
        let targets: [String] = studio.selected.map { platform in
            let destination: String = studio.destinations[platform] ?? ""
            return platform.title + " → " + destination
        }
        var lines: [String] = [studio.film?.name ?? ""]
        lines.append(contentsOf: targets)
        lines.append("按平台默认可见性发布，可能公开。海外素材经 Upload-Post 传输，可能消耗其额度。仅发布拥有权限的内容。")
        return lines.joined(separator: "\n")
    }

    private var inDetail: Bool {
        planEditor != nil || planConfirmation != nil || studio.showAuth || studio.registering || studio.dailyRecord != nil || studio.accountPage != nil || studio.editing != nil || lead != nil
    }

    @ViewBuilder private var pageContent: some View {
        if studio.showAuth {
            StudioAuthorizationPanel(studio: studio)
        } else if studio.registering {
            PublishedWork(day:studio.day,dismiss:{ studio.registering = false }) { title, receipt in
                try studio.register(title, receipt: receipt)
            }
        } else if let item = studio.dailyRecord {
            DailyEditor(record:item,day:studio.day,dismiss:{ studio.dailyRecord = nil }) { updated in try studio.saveDay(updated) }
        } else if let p = studio.accountPage {
            WebsiteAccount(outlet:p,dismiss:{ studio.accountPage = nil })
        } else if let record = studio.editing {
            ReachEditor(entry:record,dismiss:{ studio.editing = nil }) { item in try studio.commit(item) }
        } else if let form = lead {
            LeadEditor(store:studio.store,form:form,onClose:{ lead = nil })
        } else {
            switch studio.tab {
            case .edit: StudioVideoPanel(studio: studio, player: player)
            case .library: StudioAssetsPanel(studio: studio)
            case .channels: StudioChannelPanel(studio: studio, pane: $channelPane, edit: $planEditor, confirm: $planConfirmation)
            case .send: StudioDistributionPanel(studio: studio, channelPane: $channelPane)
            case .data: StudioMetricsPanel(studio: studio, lead: $lead)
            case .daily: StudioDailyPanel(studio: studio, lead: $lead)
            case .accounts: StudioAccountsPanel(studio: studio, showsAccounts: showsAccounts, channelPane: $channelPane)
            }
        }
    }

    private var footnote:String {
        switch studio.tab {
        case .edit: return studio.settings.cloud && studio.member != nil ? "只向市场 AI 发送创意和画面标签，原片留在本机。" : "本机分析画面，参考视频不会出现在成片里。"
        case .channels: return "平台草稿和交接不计入发布量。确认作品链接后再登记数据。"
        case .library: return "文件保存在本机。点「使用」可将已有素材加入当前创作。"
        case .send: return "确认前不会上传。已提交的平台不会重复发送。"
        case .accounts: return "网页登录用于手动发布，代发需另行授权。"
        case .daily: return "只填当天新增值。日报不重复计入作品累计数据或客户档案。"
        case .data: return "此处是作品累计数据。当天新增请到运营日报填写。"
        }
    }
    private var header: some View {
        VStack(spacing:12) {
            HStack(spacing:8) {
                if let member = studio.member { Portrait(role:member,edge:30).help(member.shortName) }
                Text("宣发中心").font(.headline).fixedSize()
                Picker("当前项目",selection:$studio.draft.project) {
                    Text("独立宣发").tag(UUID?.none)
                    ForEach(studio.store.projects) { Text($0.title).tag(Optional($0.id)) }
                }.labelsHidden().frame(maxWidth:150,alignment:.leading).disabled(studio.frozen)
                Spacer(minLength:0)
                Menu {
                    ForEach(studio.store.business.campaigns ?? []) { item in
                        Button(item.title + " · " + String(item.id.uuidString.prefix(5))) { studio.switchTo(item) }
                    }
                } label: { Label("历史作品",systemImage:"clock.arrow.circlepath") }
                    .menuStyle(.borderlessButton).fixedSize().disabled((studio.store.business.campaigns ?? []).isEmpty)
                Button { studio.switchTo(Campaign(project:studio.draft.project)) } label: {
                    Label("新建作品",systemImage:"plus")
                }.buttonStyle(SoftButton(strong:true))
            }
            ViewThatFits(in: .horizontal) {
                Picker("宣发模块",selection:Binding(get:{studio.tab},set:{ studio.select($0) })) {
                    ForEach(Tab.allCases,id:\.self) { page in Text(page.rawValue).tag(page) }
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Picker("宣发模块",selection:Binding(get:{studio.tab},set:{ studio.select($0) })) {
                    ForEach(Tab.allCases,id:\.self) { page in
                        Label(page.rawValue,systemImage:page.icon).tag(page)
                    }
                }
            }.frame(maxWidth:.infinity,alignment:.leading)
        }.disabled(inDetail)
    }
}

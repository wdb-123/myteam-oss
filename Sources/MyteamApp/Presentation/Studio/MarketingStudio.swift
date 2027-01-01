import MyteamNavigation
import SwiftUI
import MyteamCore
import MyteamStudio
import AVFoundation

private extension StudioSession.Tab {
    /// Name inside its area's small switch.
    var short: String {
        switch self {
        case .edit: "制作"
        case .library: "素材库"
        case .send: "发布"
        case .channels: "排期"
        case .data: "累计"
        case .daily: "今日"
        case .accounts: "账号"
        }
    }
}

struct MarketingStudio: View {
    typealias Tab = StudioSession.Tab
    @State private var studio: StudioSession
    @State private var accountPane: StudioAccountsPanel.Pane?
    @State private var planEditor: ChannelPlan?
    @State private var planConfirmation: ChannelPlan?
    @State private var player: AVPlayer?
    @State private var confirm = false
    @State private var lead: ProjectsPanel.LeadForm?
    /// Only for the lead editor, which belongs to the customers page.
    private let store: AppStore

    init(store: AppStore, target: StudioTarget, start: Tab = .channels) {
        self.store = store
        _studio = State(initialValue: StudioSession(host: store, target: target, start: start))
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
        studio.host.activePage == .studio && !inDetail && (studio.tab == .accounts || studio.tab == .send)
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
            StudioHeader(studio: studio, accountPane: $accountPane).disabled(inDetail)
            GeometryReader { area in
                let minWidth: CGFloat = studio.tab == .channels ? 454 : 620
                ScrollView(area.size.width < minWidth ? [.horizontal,.vertical] : .vertical) {
                    VStack(alignment:.leading,spacing:14) {
                        pageContent
                    }.frame(width:max(minWidth,area.size.width - 4),alignment:.leading).padding(2)
                }.id(studio.tab).id(inDetail)
            }
            Divider()
            StudioFooter(studio: studio, footnote: footnote, confirm: $confirm)
        }.scaledFont(.system(size:13)).foregroundStyle(Palette.ink)
            .disabled(studio.busy)
    }

    private var watched: some View {
        layout
            .onAppear { studio.reloadFilm(); preview(studio.video) }
            .onChange(of: studio.video) { _, url in preview(url) }
            .modifier(StudioAccountSync(studio: studio, visible: showsAccounts, confirming: confirm))
            .task(id: promoKey) { await studio.keepPromoFresh() }
    }

    private var followed: some View {
        watched
            .onDisappear { leavePage() }
            .onChange(of:studio.host.activePage == .studio) { _, visible in
                if !visible { leavePage() }
            }
            .onChange(of:studio.tab) { previous, value in
                // Switching between these tabs must not cancel a pending restore.
                if showsAccounts, studio.host.usesLocalFile, previous == .send || previous == .accounts {
                    Task { await studio.overseas.restore() }
                }
                player?.pause()
                if value != .accounts { studio.key = "" }
                if previous == .accounts { accountPane = nil }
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

    private var promoKey: String {
        // Do not read workspace roles here: a retained studio would re-render on every team change.
        // Folder changes are picked up by the one-minute rescan, or at once after 关联文件夹.
        (studio.draft.project?.uuidString ?? "") + "#" + String(studio.host.activePage == .studio)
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
            LeadEditor(store:store,form:form,onClose:{ lead = nil })
        } else {
            switch studio.tab {
            case .edit: StudioVideoPanel(studio: studio, player: player)
            case .library: StudioAssetsPanel(studio: studio)
            case .channels: StudioChannelPanel(studio: studio, edit: $planEditor, confirm: $planConfirmation)
            case .send: StudioDistributionPanel(studio: studio)
            case .data: StudioMetricsPanel(studio: studio, lead: $lead)
            case .daily: StudioDailyPanel(studio: studio, lead: $lead)
            case .accounts: StudioAccountsPanel(studio: studio, showsAccounts: showsAccounts, pane: $accountPane)
            }
        }
    }

    private var footnote:String {
        switch studio.tab {
        case .edit: return studio.settings.cloud && studio.member != nil ? "只向市场 AI 发送创意和画面标签，原片留在本机。" : "本机分析画面，参考视频不会出现在成片里。"
        case .channels: return "平台草稿和交接不计入发布量。确认作品链接后再登记数据。"
        case .library: return "项目宣传素材只引用原文件，用到剪辑时才复制进本机素材库。每分钟自动收录新文件。"
        case .send: return "确认前不会上传。已提交的平台不会重复发送。"
        case .accounts: return "网页登录用于手动发布，代发需另行授权。"
        case .daily: return "只填当天新增值。日报不重复计入作品累计数据或客户档案。"
        case .data: return "此处是作品累计数据。当天新增请到「今日」填写。"
        }
    }
}

/// Pages on the left; the work's project, history and 新建 on the right.
/// No ViewThatFits here: inside this row it cost ~100 ms per layout.
private struct StudioHeader: View {
    @Bindable var studio: StudioSession
    @Binding var accountPane: StudioAccountsPanel.Pane?

    private var projectName: String {
        studio.host.projects.first { $0.id == studio.draft.project }?.title ?? "未选项目"
    }

    var body: some View {
        HStack(spacing:10) {
            Picker("宣发模块",selection:Binding(get:{ studio.area },set:{ accountPane = nil; studio.select($0) })) {
                ForEach(StudioSession.Area.allCases,id:\.self) { area in Text(area.rawValue).tag(area) }
            }.pickerStyle(.segmented).labelsHidden().fixedSize()
            if studio.area.tabs.count > 1 {
                Picker("页面",selection:Binding(get:{ studio.tab },set:{ studio.select($0) })) {
                    ForEach(studio.area.tabs,id:\.self) { page in Text(page.short).tag(page) }
                }.pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
            }
            Spacer(minLength:8)
            projectMenu
            history
            Button { studio.switchTo(Campaign(project:studio.draft.project)) } label: {
                Label("新建",systemImage:"plus")
            }.buttonStyle(SoftButton(strong:true)).help("新建作品")
        }
    }

    private var projectMenu: some View {
        Menu {
            Picker("所属项目",selection:$studio.draft.project) {
                Text("不关联项目").tag(UUID?.none)
                ForEach(studio.host.projects) { Text($0.title).tag(Optional($0.id)) }
            }.pickerStyle(.inline)
        } label: { Label(projectName,systemImage:"folder") }
            .menuStyle(.borderlessButton).fixedSize().frame(maxWidth:160,alignment:.trailing)
            .disabled(studio.frozen).help("作品所属项目，决定扫描哪些宣传素材")
    }

    @ViewBuilder private var history: some View {
        let works = studio.host.business.campaigns ?? []
        if !works.isEmpty {
            Menu {
                ForEach(works) { item in
                    Button(item.title + " · " + String(item.id.uuidString.prefix(5))) { studio.switchTo(item) }
                }
            } label: { Image(systemName:"clock.arrow.circlepath") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("历史作品")
        }
    }
}

/// Status line and the one main action of the current page.
private struct StudioFooter: View {
    @Bindable var studio: StudioSession
    let footnote: String
    @Binding var confirm: Bool

    var body: some View {
        HStack {
            if studio.busy { ProgressView().controlSize(.small) }
            Text(studio.status.isEmpty ? footnote : studio.status).scaledFont(.callout).foregroundStyle(Palette.fine).lineLimit(2).textSelection(.enabled)
            Spacer()
            if studio.tab == .edit {
                if studio.dirty { Button("保存") { _ = studio.saveIfNeeded() }.buttonStyle(SoftButton()) }
                if studio.video != nil { Button("去发布 →") { if studio.saveIfNeeded() { studio.tab = .send } }.buttonStyle(SoftButton(strong:true)) }
            }
            if studio.tab == .send {
                Button("确认分发 · \(studio.selection.chosen.count) 个平台") { if studio.saveIfNeeded() { confirm = true } }
                    .buttonStyle(SoftButton(strong:true)).disabled(!studio.canDistribute || studio.selection.chosen.isEmpty || studio.video == nil || !studio.titled || studio.overseas.loading)
            }
        }.frame(minHeight:34)
    }
}

/// Keep platform accounts current while 发布 or 账号 is showing.
private struct StudioAccountSync: ViewModifier {
    let studio: StudioSession
    let visible: Bool
    let confirming: Bool

    func body(content: Content) -> some View {
        content
            .task(id: visible || studio.showAuth) {
                if visible || studio.showAuth { await studio.refreshAccountInventory() }
            }
            .task(id: visible) {
                guard visible, studio.host.usesLocalFile else { return }
                await studio.overseas.restore()
            }
            .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in
                guard visible, studio.host.usesLocalFile, !studio.busy, !confirming else { return }
                Task { await studio.refreshAccountInventory() }
                guard studio.overseas.saved, !studio.overseas.loading, studio.overseas.choices.isEmpty else { return }
                Task { await studio.overseas.restore() }
            }
            .onChange(of:studio.overseas.current) { old, new in
                studio.selection.reconcile(old, new)
            }
    }
}

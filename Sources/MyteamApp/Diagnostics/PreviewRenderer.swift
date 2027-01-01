import SwiftUI
import MyteamCore
import MyteamDesktop
import MyteamNavigation
import MyteamStudio

extension LaunchMyteam {
    private static func studioPage(_ mode: String) -> StudioSession.Tab {
        switch mode {
        case "--render-studio-send": .send
        case "--render-studio-daily": .daily
        case "--render-studio-accounts": .accounts
        case "--render-studio-library": .library
        case "--render-studio-data": .data
        default: .edit
        }
    }

    /// `/desktop` on a synthetic Linux card, full width, while it connects. No SSH or VNC connection.
    @MainActor private static func remoteDesktopFixture(_ store: AppStore) -> some View {
        var card = DesktopProfile()
        card.name = "4090 48G"
        card.host = "192.0.2.30"
        card.user = "gpu"
        card.os = .linux
        DesktopPanel.fixture = [card]
        RemoteDesktopMode.offline = true
        store.toggleRemoteDesktop("4090")
        return RemoteDesktopPage(store: store, mode: store.remoteDesktop!)
    }

    /// Render our own native window. ImageRenderer alone does not capture
    /// the AppKit-backed scroll areas, menu and text field.
    @MainActor static func renderDemo(to url: URL, mode: String, copy: (URL, Page)? = nil) {
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("Myteam-render-\(UUID())")
        defer { if mode == "--render-attachment" { try? FileManager.default.removeItem(at:temp) } }
        let store = mode == "--render-attachment" ? try! sentPhotoFixture(temp,direct:true).0 : AppStore(storage: copy?.0)
        store.classic = mode.hasPrefix("--render-classic") || ProcessInfo.processInfo.environment["MYTEAM_CLASSIC"] != nil
        let folded = ProcessInfo.processInfo.environment["MYTEAM_FOLDED"] ?? ""
        store.navigate(to: copy?.1 ?? ["--render-books":.books,"--render-customers":.customers,"--render-projects":.projects,"--render-project-run":.projects,"--render-project-new":.projects,"--render-classic-project":.projects,"--render-desktops":.desktops][mode] ?? .desk)
        if mode == "--render-desktops" { PageBenchmark.desktopFixture() }
        // MYTEAM_PAPER=3 opens the third paper of a copied library, as a click in the list would.
        if let wanted = ProcessInfo.processInfo.environment["MYTEAM_PAPER"],
           let paper = Int(wanted).flatMap({ store.papers.indices.contains($0) ? store.papers[$0] : nil }) ?? store.papers.first(where: { $0.title.contains(wanted) }) {
            store.requestedPaper = paper.id
        }
        // MYTEAM_CHAT_WITH=阿研 opens that member's chat in a copied team.
        if copy != nil, let name = ProcessInfo.processInfo.environment["MYTEAM_CHAT_WITH"],
           let role = store.active.first(where: { $0.title.contains(name) }) { store.openChat(role) }
        if copy != nil { store.status = [.codex:"已登录",.cursor:"已登录",.claude:"已登录"]; if store.infoTab == "devices" { store.snapshotDevices(temp) } }
        else if mode == "--render-demo" { store.snapshotExample() }
        else if mode == "--render-setup" {
            store.switchMode(true)
            try! store.saveSecretary("秘书-菊草叶", avatar: EmployeeAvatar.chikorita)
            var hr = EmployeeForm()
            hr.name = "HR-大黄"
            hr.job = "招聘"
            hr.unit = .hr
            hr.avatar = 1
            try! store.saveEmployee(hr)
            store.status = [.codex: "已登录", .cursor: "已登录", .claude: "已登录"]
        }
        else if mode == "--render-chat", ProcessInfo.processInfo.environment["MYTEAM_SECRETARY"] == "1" {
            store.snapshotDispatch()
            store.openChat(.secretary)
            let first = SecretaryTurn("下午有个数据公司的面试，我该重点了解什么？", model: store.secretaryModel)
            let next = SecretaryTurn("帮我记一下，北京时间下午一点到两点。再帮我准备两个问题。", model: store.secretaryModel)
            let sampleDay = Routine.day(Date())
            var reply = try! next.answering(#"""
            {"reply":"可以从这两个问题开始。\n\n1. 客户拿到数据后，通常用来做什么决策？\n2. 团队怎么验证数据的准确性和时效性？","appointment":{"title":"数据公司面试","kind":"会议","date":"\#(sampleDay)","start":"13:00","end":"14:00","timeZone":"Asia/Shanghai"}}
            """#)
            reply.activity = ["模拟数据 · 已收到回复"]
            try! store.updateBusiness {
                $0.secretaryTurns = [try first.answering("先弄清楚它的数据从哪里来、卖给谁，以及客户为什么愿意持续付费。"), reply]
            }
        }
        else if mode == "--render-chat", ProcessInfo.processInfo.environment["MYTEAM_DISPATCH"] == "1" { store.snapshotDispatch() }
        else if mode == "--render-agenda" { store.snapshotAgenda(history: ProcessInfo.processInfo.environment["MYTEAM_CHAT_HISTORY"] == "1")
            // MYTEAM_QUESTION=1 ends the chat with a question to answer in place.
            // MYTEAM_QUESTION=jump buries it under newer replies, then opens it from 待处理. "skip" also closes it once shown.
            if let question = ProcessInfo.processInfo.environment["MYTEAM_QUESTION"] {
                store.snapshotQuestion(buried: question != "1")
                if question != "1" { store.revealNotification(store.attentionEvents.first?.id) }
                if question == "skip" {
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(300))
                        store.workspace.openDecisions.forEach(store.dismiss)
                    }
                }
            }
        }
        else if mode.hasPrefix("--render-studio") {
            store.switchMode(true)
            var form = EmployeeForm()
            form.name = "市场总监"
            form.job = "市场推广与宣发"
            try! store.saveEmployee(form)
            var sample = Campaign()
            sample.title = "30 秒看懂自动对账"
            sample.caption = "从导入订单到发现差异，看看这三步。"
            sample.script = "00–03 秒   两张表，为什么总额对不上？\n03–10 秒   导入订单，框出两处差异。\n10–12 秒   预约试用。"
            if mode.hasSuffix("channels") {
                for (n,outlet) in Outlet.studioChannels.enumerated() {
                    var plan = ChannelPlan(outlet,campaign:sample)
                    plan.title = ["月末对账，试试这三个步骤","从订单导入到定位差异，一次对账实录","30 秒看懂自动对账"][n]
                    plan.route = [.web,.official,.cloud][n]
                    plan.planned = Calendar.current.date(byAdding:.hour,value:3+n*4,to:Date())
                    try! sample.putPlan(plan)
                }
            }
            try! store.updateBusiness { $0.put(sample) }
            store.openStudio()
        }
        else if mode == "--render-attachment" {
            store.filterGroup(ProcessInfo.processInfo.environment["MYTEAM_SECRETARY"] == "1" ? .secretary : store.active.first)
            if ProcessInfo.processInfo.environment["MYTEAM_DRAFT"] != nil,
               case .dispatch(let tasks) = store.workspace.events[1].kind, let ref = tasks.first?.attachments?.first {
                store.updateFiles([ref])
            }
        }
        else if ["--render-ops","--render-small","--render-reply","--render-memory","--render-setup","--render-status","--render-routine","--render-member","--render-chat","--render-books","--render-customers","--render-products","--render-supply","--render-voice","--render-skills","--render-projects","--render-project-run","--render-project-new","--render-decide","--render-classic","--render-classic-hire","--render-classic-project"].contains(mode) {
            store.snapshotOperations(summary: ProcessInfo.processInfo.environment["MYTEAM_DIAGRAM"] == "1" ? sampleDiagram : sampleReply)
            store.snapshotTodos()
            if mode == "--render-routine" || ProcessInfo.processInfo.environment["MYTEAM_ROUTINE"] != nil {
                store.snapshotRoutine()
            }
            if mode == "--render-small" { store.draft = "整理报价" }
            if mode == "--render-classic-hire" { store.snapshotHire() }
            if mode == "--render-project-new" { store.newProject = "给小电商团队找一个他们愿意付费解决的问题" }
            if ["--render-projects","--render-project-run","--render-decide","--render-classic-project"].contains(mode) { store.snapshotProject(running: mode == "--render-project-run") }
        }
        else {
            store.switchMode(true)
            for (i, title) in ["HR-大黄", "阿青","Max","小满","阿南","小路"].enumerated() {
                var form = EmployeeForm()
                form.name = title
                form.job = ["招聘与面试支持","数据巡检","训练指标复核","前端界面设计","发布说明","部署检查"][i]
                if mode == "--render-staff" && i == 0 { form.directory = "/Projects/HR" }
                if mode == "--render-form" && i == 0 {
                    form.name = "开发小林"
                    form.job = "项目开发、编译与测试"
                    form.directory = FileManager.default.currentDirectoryPath
                    form.access = .workspaceWrite
                    form.backups = [BackupEngine(engine:.claude,write:true),BackupEngine(engine:.cursor)]
                }
                form.avatar = [EmployeeAvatar.gengar, 3, 6, 9, 8, 1][i]
                form.cached = i > 3
                try! store.saveEmployee(form)
            }
            if mode == "--render-staff" {
                store.draft = "帮我看看当前市面上的机械设计岗位"
                guard case .ready(let tasks) = store.workspace.preview(store.draft),
                      tasks.first?.role.title == "HR-大黄" else { fatalError("Expected HR preview") }
            }
        }
        if ["--render-agenda","--render-small","--render-ops","--render-status","--render-routine","--render-member","--render-chat","--render-books","--render-customers","--render-products","--render-supply","--render-voice","--render-skills","--render-projects","--render-project-run","--render-project-new","--render-decide","--render-classic","--render-classic-hire","--render-classic-project"].contains(mode) {
            store.status = [.codex:"已登录",.cursor:"已登录",.claude:"未登录"]
            store.quota = try! CodexUsage.parse(Data(#"{"rateLimits":{"primary":{"usedPercent":15,"windowDurationMins":300},"secondary":{"usedPercent":45,"windowDurationMins":10080}}}"#.utf8))
        }
        if mode == "--render-status" {
            store.status[.claude] = "已登录"
            store.balances.preview()
        }
        if let draft = ProcessInfo.processInfo.environment["MYTEAM_DRAFT"] { store.draft = draft }
        if !store.live { store.chat.demoChatExpanded = !["chat", "both"].contains(folded) }
        // MYTEAM_WITHOUT=business,research-library renders a workbench without those plugins; MYTEAM_MARKET=1 opens the market.
        for id in (ProcessInfo.processInfo.environment["MYTEAM_WITHOUT"] ?? "").split(separator: ",") { store.uninstallPlugin(String(id)) }
        if ProcessInfo.processInfo.environment["MYTEAM_MARKET"] == "1" { store.showMarket() }
        // MYTEAM_PAGE=research opens that page first.
        if let name = ProcessInfo.processInfo.environment["MYTEAM_PAGE"],
           let page = store.plugins.flatMap(\.pages).first(where: { $0.id == name }) { page.open(store) }
        store.classicRails.leftCollapsed = ["left", "rails"].contains(folded)
        store.classicRails.rightCollapsed = ["right", "rails"].contains(folded)
        store.classicRails.focused = folded == "focus"
        if let board = ProcessInfo.processInfo.environment["MYTEAM_BOARD"] {
            if board == "result", let entry = store.workspace.reportEntries(in: store.business).first {
                store.openBoard(.run(entry.id))
            } else { store.openBoard() }
        }
        // MYTEAM_MEMBER=财务 shows that member's card from the copy.
        let wanted = ProcessInfo.processInfo.environment["MYTEAM_MEMBER"]
        let shown = wanted.flatMap { name in store.workspace.employees.first { $0.title.contains(name) } }
        let reportWidth = Int(ProcessInfo.processInfo.environment["MYTEAM_REPORT_WIDTH"] ?? "")
        let showDiagram = mode == "--render-reply" && ProcessInfo.processInfo.environment["MYTEAM_DIAGRAM"] == "1"
        // MYTEAM_REPLY_FILE renders any Markdown reply the way the chat shows it.
        let replyFile = mode == "--render-reply" ? ProcessInfo.processInfo.environment["MYTEAM_REPLY_FILE"]
            .flatMap { try? String(contentsOfFile: $0, encoding: .utf8) } : nil
        let size = switch mode {
        case "--render-secretary": NSSize(width:600,height:510)
        case "--render-form": NSSize(width:634,height:780)
        case "--render-studio-channels": NSSize(width:1440,height:880)
        case "--render-studio-small": NSSize(width:1050,height:690)
        case let value where value.hasPrefix("--render-studio"): NSSize(width:814,height:700)
        case "--render-small": NSSize(width:1050,height:690)
        case "--render-agenda" where ["rails", "focus"].contains(folded): NSSize(width:1800,height:1130)
        case "--render-reply" where reportWidth != nil: NSSize(width: CGFloat(min(1440,max(320,reportWidth ?? 900))),height:(reportWidth ?? 900) < 540 ? 1360 : 1810)
        case "--render-reply" where replyFile != nil:
            NSSize(width: CGFloat(min(1920, max(320, Int(ProcessInfo.processInfo.environment["MYTEAM_REPLY_WIDTH"] ?? "") ?? 760))),
                   height: CGFloat(min(4000, max(200, Int(ProcessInfo.processInfo.environment["MYTEAM_REPLY_HEIGHT"] ?? "") ?? 1600))))
        case "--render-reply" where showDiagram: NSSize(width:720,height:550)
        case "--render-reply": NSSize(width:560,height:560)
        case "--render-member": NSSize(width:580,height:700)
        case "--render-copy" where shown != nil: NSSize(width:580,height:760)
        case "--render-routine": NSSize(width:600,height:560)
        case "--render-status": NSSize(width:402,height:680)
        case "--render-setup": NSSize(width:580,height:432)
        case "--render-desktop-pair": NSSize(width:560,height:560)
        case "--render-memory": NSSize(width:800,height:480)
        case "--render-attachment": NSSize(width:1140,height:1040)
        case "--render-products","--render-supply","--render-voice": NSSize(width:1100,height:820)
        case "--render-skills": NSSize(width:720,height:820)
        default: NSSize(width:1440,height:900)
        }
        // MYTEAM_RENDER_WIDTH checks layouts at a chosen window width.
        let width = ProcessInfo.processInfo.environment["MYTEAM_RENDER_WIDTH"].flatMap(Double.init).map { CGFloat($0) }
        let bounds = NSRect(origin:.zero,size:NSSize(width: width ?? size.width, height: size.height))
        let content = switch mode {
        case "--render-secretary": AnyView(SecretaryEditor(store: store))
        case "--render-form": AnyView(EmployeeEditor(store: store, form:store.form(for:store.active[0])))
        case "--render-studio-official": AnyView(VStack(alignment:.leading,spacing:14) { WeChatAccountPanel(visible:true) }.padding(16).frame(maxHeight:.infinity,alignment:.top))
        case "--render-studio-channels", "--render-studio-small": AnyView(WorkbenchWindow(store:store))
        case let value where value.hasPrefix("--render-studio"):
            AnyView(MarketingStudio(store: store, target: StudioTarget(), start: studioPage(value)).padding(16))
        case "--render-reply" where reportWidth != nil:
            AnyView(ScrollView {
                ReportCanvas(replyFile ?? sampleReport, directory: FileManager.default.currentDirectoryPath, title: "内容表现周报").padding(16)
            }.foregroundStyle(Palette.ink))
        case "--render-reply" where replyFile != nil:
            AnyView(ChatReply(source: replyFile!, directory: ProcessInfo.processInfo.environment["MYTEAM_REPLY_FILE"].map { ($0 as NSString).deletingLastPathComponent }).padding(18).frame(maxHeight: .infinity, alignment: .top)
                .background(Palette.canvas).foregroundStyle(Palette.ink)
                .environment(\.paperActions, PaperActions(hasPDF: { $0.hasSuffix("1") }, download: { _ in })))
        case "--render-reply" where showDiagram: AnyView(MarkdownReply(sampleDiagram).padding(18).foregroundStyle(Palette.ink))
        case "--render-reply": AnyView(ChatReply(source: sampleReply, directory: nil).padding(18).foregroundStyle(Palette.ink))
        case "--render-member": AnyView(MemberCard(store:store,role:store.active[0]) {})
        case "--render-copy" where shown != nil: AnyView(MemberCard(store:store,role:shown!) {})
        case "--render-routine": AnyView(RoutineEditor(store:store,item:store.routines[0],fromChat:true))
        case "--render-status": AnyView(AIStatusPanel(store:store) {})
        case "--render-setup": AnyView(SetupPanel(store: store, completed:
            ProcessInfo.processInfo.environment["MYTEAM_SETUP_STAGE"] == "hr" ? "已共享 1 个项目，新增 4 条记忆。" : nil))
        case "--render-remote-desktop": AnyView(remoteDesktopFixture(store))
        case "--render-desktop-pair":
            // MYTEAM_PAIR_STEP=2 shows the password step for a filled-in card. No key is generated there.
            AnyView(DesktopPairingSheet(store: store, profile: {
                var card = DesktopProfile()
                if ProcessInfo.processInfo.environment["MYTEAM_PAIR_STEP"] == "2" {
                    card.name = "家里的电脑"; card.host = "192.0.2.24"; card.user = "alex"
                }
                return card
            }()) { _ in })
        case "--render-memory": AnyView(MemoryPanel(store:store).padding(16).background(Palette.canvas).foregroundStyle(Palette.ink))
        case "--render-products": AnyView(OperationsPanel(store:store,compose:{ _ in },section:.constant(.products)).padding(16).background(Palette.canvas).foregroundStyle(Palette.ink))
        case "--render-supply": AnyView(OperationsPanel(store:store,compose:{ _ in },section:.constant(.supply)).padding(16).background(Palette.canvas).foregroundStyle(Palette.ink))
        case "--render-voice": AnyView(OperationsPanel(store:store,compose:{ _ in },section:.constant(.voice)).padding(16).background(Palette.canvas).foregroundStyle(Palette.ink))
        case "--render-skills": AnyView(CapabilityPanel(store:store,compose:{ _ in }))
        default: AnyView(WorkbenchWindow(store:store))
        }
        let hostingView = NSHostingView(rootView: content.frame(width: bounds.width, height: bounds.height).background(Palette.paper).environment(\.colorScheme, .light).environment(\.scenePhase, .active))
        hostingView.frame = bounds
        let window = NSWindow(contentRect: bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = hostingView
        window.alphaValue = 0
        window.orderFrontRegardless()
        // MYTEAM_RENDER_HOLD=8 keeps the page up that many seconds first, to catch a layout that never settles.
        let hold = ProcessInfo.processInfo.environment["MYTEAM_RENDER_HOLD"].flatMap(Int.init).map { $0 * 1000 }
        // While held, scroll every scroll view to its middle once the page has loaded, as a reader would.
        // MYTEAM_SCROLL_AT=0.2 picks another point (0 is the top).
        let at = ProcessInfo.processInfo.environment["MYTEAM_SCROLL_AT"].flatMap(Double.init).map { CGFloat($0) } ?? 0.5
        if hold != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                func scrolls(_ view: NSView) -> [NSScrollView] { ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrolls) }
                for scroll in scrolls(hostingView) {
                    guard let document = scroll.documentView else { continue }
                    let room = document.frame.height - scroll.contentView.bounds.height
                    if room > 40 { document.scroll(NSPoint(x: 0, y: room * at)) }
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(hold ?? (reportWidth == nil ? 500 : 1500))) {
            hostingView.layoutSubtreeIfNeeded()
            hostingView.displayIfNeeded()
            guard let bitmap = hostingView.bitmapImageRepForCachingDisplay(in: bounds) else {
                fatalError("Unable to render Myteam preview")
            }
            hostingView.cacheDisplay(in: bounds, to: bitmap)
            guard let png = bitmap.representation(using: .png, properties: [:]) else {
                fatalError("Unable to encode Myteam preview")
            }
            do { try png.write(to: url, options: .atomic) }
            catch { fatalError("Unable to save Myteam preview: \(error)") }
            window.orderOut(nil)
            application.stop(nil)
            application.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0)!, atStart: false)
        }
        application.run()
    }
}

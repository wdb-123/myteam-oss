import SwiftUI
import UniformTypeIdentifiers
import MyteamCore

func projectDay(_ date: Date) -> String { date.formatted(Date.FormatStyle(locale: Locale(identifier: "zh_CN")).month().day()) }

/// From demand to customers. Steps run by themselves; the user decides whether to do it.
struct ProjectsPanel: View {
    let store: AppStore
    @State private var opened: Set<String> = []
    @State private var discovery = ProductDiscovery()
    @State private var inbox = false
    @State private var scanning = false
    @State private var refresh = 0
    @State private var removing = false
    @State private var showPosts = false
    @State private var platform = ""
    @State private var link = ""
    @State private var views = ""
    @State private var lead: LeadForm?

    struct LeadForm: Identifiable {
        let id = UUID()
        let project: UUID?
        let platform: String
        var origin: UUID?
        var day = Date()
    }

    var body: some View {
        let items = store.projects
        let files = store.live ? (store.business.projectFiles ?? []).filter { $0.initiative == nil } : []
        let file = files.first { $0.id == store.selectedProject } ?? (items.isEmpty ? files.first : nil)
        let current = file == nil ? items.first { $0.id == store.selectedProject } ?? items.first : nil
        GeometryReader { area in
            let compact = area.size.width < 780
            let layout = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                                 : AnyLayout(HStackLayout(alignment: .top, spacing: 16))
            layout {
                if !items.isEmpty || store.live {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            if compact {
                                Menu {
                                    ForEach(items) { item in
                                        Button(item.title) { store.showProject(item.id) }
                                    }
                                    if !files.isEmpty {
                                        Section("已收录 · 未派单") {
                                            ForEach(files) { record in
                                                Button(record.name) { store.showProject(record.id) }
                                            }
                                        }
                                    }
                                } label: {
                                    Label("切换项目", systemImage: "folder")
                                }.fixedSize().disabled(items.isEmpty && files.isEmpty)
                            } else {
                                Text("项目").scaledFont(.system(size: 18, weight: .bold))
                            }
                            Spacer()
                            if store.newProject == nil {
                                Button("＋ 新项目") { store.prepareProject("") }.buttonStyle(SoftButton())
                            }
                            if store.live {
                                let pending = discovery.pending(in: store.business).count
                                Menu {
                                    Button { store.projectSession.localRequest = LocalProjectRequest(member: store.workspace.secretary) } label: {
                                        Label("查找本地项目", systemImage: "folder.badge.magnifyingglass")
                                    }
                                    Button { inbox = true } label: {
                                        Label("从对话发现 · \(pending)", systemImage: "text.bubble")
                                    }
                                } label: {
                                    Text(pending == 0 ? "发现" : "发现 · \(pending)")
                                }.menuStyle(.borderlessButton).fixedSize().help("查找本地项目或从对话发现")
                            }
                        }
                        if !compact {
                            ScrollView {
                                LazyVStack(alignment: .leading, spacing: 2) {
                                    ForEach(items) { item in row(item, chosen: store.newProject == nil && item.id == current?.id) }
                                    if !files.isEmpty {
                                        Text("已收录 · 未派单").scaledFont(.caption).foregroundStyle(Palette.fine).padding(.top, 10)
                                        ForEach(files) { record in
                                            Button { store.showProject(record.id) } label: {
                                                Text(record.name).fontWeight(.medium).lineLimit(2)
                                                    .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                                                    .background(store.newProject == nil && file?.id == record.id ? Palette.paper : .clear, in: RoundedRectangle(cornerRadius: 8))
                                                    .contentShape(Rectangle())
                                            }.buttonStyle(.plain)
                                        }
                                    }
                                }.padding(1)
                            }
                        }
                    }.frame(width: compact ? nil : 240)
                    Divider()
                }
                if let file, store.newProject == nil {
                    ProductFileDetail(store: store, file: file, scan: discovery).id(file.id)
                } else if store.newProject != nil || current == nil { NewProject(store: store) { store.showProject($0) } }
                else if let current { detail(current, width: area.size.width - (compact ? 0 : 273)).id(current.id) }
            }
        }
        .task(id: "\(store.page == .projects)-\(store.live)-\(store.catalogBusy)-\(store.workspace.events.count)-\(refresh)") {
            guard store.live, store.page == .projects else { return }
            scanning = true
            defer { if !Task.isCancelled { scanning = false } }
            do {
                let result = try await store.discoverProducts()
                if !Task.isCancelled { discovery = result }
            } catch { if !Task.isCancelled { store.warning = error.localizedDescription } }
        }
        .sheet(isPresented: $inbox) {
            ProductInbox(store: store, scan: discovery, busy: scanning || store.catalogBusy) {
                Task { await store.keepConversations(); refresh += 1 }
            }
        }
        .onChange(of: current?.id) {
            showPosts = false
            (platform, link, views) = ("", "", "")
        }
        .sheet(item: $lead) { form in LeadEditor(store: store, form: form) }
    }

    private func row(_ item: Initiative, chosen: Bool) -> some View {
        Button { store.showProject(item.id) } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).fontWeight(.semibold).lineLimit(1)
                Text(summary(item)).foregroundStyle(item.stage == .deciding || item.awaitsCommitment || item.steps.contains { $0.status == .failed } ? alertOrange : Palette.fine).lineLimit(1)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(10).contentShape(Rectangle())
                .background(chosen ? Palette.paper : .clear, in: RoundedRectangle(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).stroke(chosen ? Palette.rule : .clear) }
        }.buttonStyle(.plain)
    }

    private func summary(_ item: Initiative) -> String {
        if item.needsCloseout || item.release != nil { return item.reviewStatus }
        guard [.preparing, .running].contains(item.stage) else { return item.stage.rawValue }
        if item.awaitsCommitment { return "等付费承诺" }
        if let step = item.steps.first(where: { $0.status == .failed }) { return "\(step.work.name)没有完成" }
        if let step = item.steps.first(where: { $0.status == .asking }) { return "\(step.work.name)：等你回答" }
        let busy = item.steps.filter { $0.status == .running }.map(\.work.name)
        return busy.isEmpty ? item.stage.rawValue : "正在" + busy.joined(separator: "、")
    }

    private func detail(_ item: Initiative, width: CGFloat) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text(item.title).scaledFont(.system(size: 18, weight: .bold)).lineLimit(1)
                    Text(item.needsCloseout ? "阶段收尾" : item.stage.rawValue).foregroundStyle(Palette.fine)
                    Spacer()
                    if !item.ready().isEmpty { Button("继续") { store.projectSession.decide(item.id) { _ in } }.buttonStyle(SoftButton(strong: true)).help("从上次停下的地方接着派出") }
                    if item.canComplete && item.trial == nil { Button("项目完成") { store.projectSession.decide(item.id) { $0.complete() } }.buttonStyle(SoftButton()) }
                    let canStop = [.preparing, .running].contains(item.stage) && !item.needsCloseout
                    if canStop || [.done, .dropped].contains(item.stage) {
                        Menu {
                            if canStop {
                                Button("停止项目") { store.projectSession.decide(item.id) { $0.drop() } }
                            } else {
                                Button("删除项目记录…", role: .destructive) { removing = true }
                            }
                        } label: {
                            Label("项目操作", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                            .help(canStop ? "停止后续派单，正在进行的步骤会做完" : "项目操作")
                            .confirmationDialog("删除这个项目的记录？此操作不能撤销。", isPresented: $removing) {
                                Button("删除", role: .destructive) { store.projectSession.removeProject(item.id) }
                            }
                    }
                }
                if store.live {
                    let file = store.business.projectFiles?.first { $0.initiative == item.id }
                    if let file { ProjectLocations(file: file); ProjectMaterials(store: store, file: file) }
                    let keys = file?.keys ?? [ProductFinding.key(item.title)]
                    let signals = discovery.evidence(for: keys)
                    if !signals.isEmpty {
                        DisclosureGroup("相关对话 · \(signals.count) 条请求") { ProductEvidence(signals: signals) }
                    }
                }
                if store.live { ProjectSkillsPanel(store: store, project: item) }
                if item.stage == .preparing, item.steps.contains(where: { $0.work == .research && $0.status == .failed }) {
                    ResearchSupplement(store: store, item: item).id(item.id)
                }
                if item.canComplete && item.reviewID != nil && item.remainingPhase == nil && item.ownerID != nil {
                    ProductApproval(store: store, item: item).id(item.reviewID)
                }
                if item.needsCloseout || item.stage == .parked || item.stage == .release || (item.stage == .done && item.trial != nil) {
                    StageReview(store: store, item: item).id(item.reviewID)
                } else if let phase = item.phase {
                    Text("本轮 \(phase.jobs.count) 项 · 统一验收人 \(phase.reviewerName)").scaledFont(.headline)
                }
                if item.goal != item.title { Text(item.goal).foregroundStyle(Palette.fine).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
                if store.live, [.preparing, .deciding, .running].contains(item.stage), item.step(.research).status == .done || item.commitments != nil {
                    CommitmentPanel(store: store, item: item).id(item.id)
                }
                if item.stage == .deciding { ProjectDecision(store: store, item: item, full: true) }
                if item.canRepeat || item.stage == .deciding || item.trial != nil {
                    TrialControls(store: store, item: item)
                }
                if item.steps.contains(where: { $0.work == .proposal && $0.status == .done }) {
                    DiscoveryLesson(store: store, item: item).id(item.step(.proposal).run)
                }
                if item.approved != nil { results(item, width: width) }
                if item.approved != nil { steps(item, "执行与验收", item.execution) }
                steps(item, "立项准备", item.steps.map(\.work).filter { !item.execution.contains($0) })
            }.padding(2)
        }.frame(maxWidth: .infinity)
    }


    // MARK: Steps

    private func steps(_ item: Initiative, _ title: String, _ works: [Initiative.Work]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).scaledFont(.system(size: 14, weight: .semibold))
            VStack(spacing: 0) {
                ForEach(Array(works.enumerated()), id: \.element) { i, work in
                    if i > 0 { Divider() }
                    step(item, item.step(work))
                }
            }.card()
        }
    }

    private func step(_ item: Initiative, _ step: Initiative.Step) -> some View {
        let key = item.id.uuidString + step.work.rawValue
        let open = opened.contains(key)
        let member = store.workspace.employees.first { $0.id == step.member }
            ?? (step.status == .waiting ? store.workspace.projectMember(for: step.work, in: item) : nil)
        let readable = step.status == .done
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Button { if readable { if open { opened.remove(key) } else { opened.insert(key) } } } label: {
                    HStack(spacing: 10) {
                        if let member { Portrait(role: member, edge: 24) } else { Image(systemName: "person.crop.circle.dashed").frame(width: 24).foregroundStyle(Palette.fine) }
                        if let job = item.job(step.work) {
                            Text(job.priority + " · " + job.task).fontWeight(.medium)
                        } else { Text(step.work.name).fontWeight(.medium) }
                        Text(member?.shortName ?? step.work.duty).foregroundStyle(Palette.fine)
                        Spacer()
                        if let verdict = step.estimate?.verdict { Text(verdict.rawValue).foregroundStyle(verdict == .support ? moneyGreen : alertOrange) }
                        Text(state(step)).foregroundStyle([.failed, .absent, .asking].contains(step.status) ? alertOrange : step.status == .running ? Palette.blue : Palette.fine)
                        if readable { Image(systemName: open ? "chevron.down" : "chevron.right").scaledFont(.system(size: 10)).foregroundStyle(Palette.fine) }
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                if step.status == .failed || step.status == .absent && item.stage != .preparing { fix(item, step) }
                if step.status == .asking { Button("去回答") { store.revealNotification(step.question.flatMap(store.questionTarget)) }.buttonStyle(SoftButton()) }
            }.frame(minHeight: 36)
            if step.status == .failed { Text(step.result).foregroundStyle(Palette.fine).padding(.leading, 34) }
            if open, readable { MarkdownReply(step.result, directory: nil).equatable().padding(.leading, 34).padding(.bottom, 10) }
        }
    }

    private func state(_ step: Initiative.Step) -> String {
        switch step.status {
        case .waiting: "未开始"
        case .running: "进行中"
        case .asking: "等你回答"
        case .done: "已回报"
        case .failed: "没有完成"
        case .absent: "缺\(step.work.duty)成员"
        }
    }

    @ViewBuilder private func fix(_ item: Initiative, _ step: Initiative.Step) -> some View {
        if [.done, .dropped, .parked, .release].contains(item.stage) || item.approved != nil && !item.execution.contains(step.work) { EmptyView() }
        else if store.workspace.projectMember(for: step.work, in: item) == nil { Button("新增\(step.work.duty)") { store.employees.editing = newMember(step.work.duty) }.buttonStyle(SoftButton()) }
        else {
            Button(step.status == .absent ? "补做" : "重试") { store.projectSession.decide(item.id) { $0.retry(step.work) } }.buttonStyle(SoftButton())
                .help(item.stage == .deciding ? "完成后会重新核算成本和写立项书" : "重新派出这一步")
        }
    }

    // MARK: After the decision

    private func results(_ item: Initiative, width: CGFloat) -> some View {
        let people = store.customers.filter { $0.project == item.id }
        let paid = people.filter(\.paid)
        let seen = item.posts.compactMap(\.views).reduce(0, +)
        return VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .topLeading), count: width < 680 ? 3 : 6), spacing: 12) {
                figure("计划完成", item.due().map(projectDay), late: item.stage == .running && (item.due().map { $0 < Date() } ?? false))
                figure("预算", item.cost.map { "¥\(number($0))" })
                figure("浏览", item.posts.contains { $0.views != nil } ? "\(seen)" : nil)
                figure("线索", "\(people.count)")
                figure("付费客户", "\(paid.count)")
                figure("已收款", "¥\(number(paid.compactMap(\.received).reduce(0, +)))")
            }.card(0.75)
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Button { showPosts.toggle() } label: {
                        Label("发布与线索 · \(item.posts.count) 条登记", systemImage: showPosts ? "chevron.down" : "chevron.right")
                            .scaledFont(.headline)
                    }.buttonStyle(.plain).help(showPosts ? "收起登记" : "查看或手工登记发布与线索")
                    Spacer()
                }
                if showPosts {
                    Text("发布回执和浏览量会自动同步，也可手工登记。").foregroundStyle(Palette.fine)
                    ForEach(item.posts) { post in
                        HStack(spacing: 10) {
                            if let url = URL(string: post.link), url.scheme == "https" {
                                Link(destination: url) { Label(post.platform, systemImage: "arrow.up.right.square") }
                            } else { Text(post.platform).fontWeight(.medium) }
                            Spacer()
                            Text(post.views.map { "浏览 \($0)" } ?? "浏览未填").foregroundStyle(Palette.fine)
                            Text("线索 \(people.filter { $0.source == post.platform }.count)").foregroundStyle(Palette.fine)
                            Button("记线索") { lead = LeadForm(project: item.id, platform: post.platform) }.buttonStyle(SoftButton())
                            Button { store.projectSession.decide(item.id) { $0.posts.removeAll { $0.id == post.id } } } label: { Image(systemName: "xmark") }
                                .buttonStyle(.plain).foregroundStyle(Palette.fine).help("删除这条登记，线索保留").accessibilityLabel("删除 \(post.platform) 的登记")
                        }
                    }
                    HStack {
                        TextField("平台", text: $platform).frame(width: 110)
                        TextField("链接（可选）", text: $link)
                        TextField("浏览量（可选）", text: $views).frame(width: 120)
                        Button("登记") { add(to: item) }.disabled(platform.trimmingCharacters(in: .whitespaces).isEmpty)
                    }.textFieldStyle(.roundedBorder)
                }
            }.card()
        }
    }

    private func add(to item: Initiative) {
        let name = platform.trimmingCharacters(in: .whitespaces), address = link.trimmingCharacters(in: .whitespaces)
        let count = views.trimmingCharacters(in: .whitespaces)
        guard count.isEmpty || (Int(count) ?? -1) >= 0 else { store.warning = "浏览量请填整数。"; return }
        guard address.isEmpty || URL(string: address)?.scheme == "https" else { store.warning = "链接请以 https:// 开头。"; return }
        // The same platform again updates its numbers.
        store.projectSession.decide(item.id) {
            if let i = $0.posts.firstIndex(where: { $0.platform == name && (address.isEmpty || $0.link == address) }) { $0.posts[i].views = Int(count) ?? $0.posts[i].views }
            else { $0.posts.append(.init(platform: name, link: address, views: Int(count))) }
        }
        (platform, link, views) = ("", "", "")
    }

    private func figure(_ label: String, _ value: String?, late: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).scaledFont(.system(size: 12)).foregroundStyle(Palette.fine)
            Text(value ?? "暂无").scaledFont(.system(size: value == nil ? 15 : 19, weight: .semibold)).monospacedDigit()
                .foregroundStyle(value == nil ? Palette.fine : late ? alertOrange : Palette.ink).lineLimit(1).minimumScaleFactor(0.6).frame(height: 26)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Shows who will take part before anything starts.
private struct NewProject: View {
    let store: AppStore
    let started: (UUID) -> Void
    @State private var publicResearch = false
    @State private var error: String?

    var body: some View {
        let goal = Binding(get: { store.newProject ?? "" }, set: { store.newProject = $0 })
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("新项目").scaledFont(.system(size: 18, weight: .bold))
                    Button("导入产品需求") {
                        let picker = NSOpenPanel()
                        picker.allowedContentTypes = [.plainText]
                        guard picker.runModal() == .OK, let url = picker.url else { return }
                        do {
                            let file = try FileHandle(forReadingFrom: url)
                            defer { try? file.close() }
                            let data = try file.read(upToCount: 32769) ?? Data()
                            goal.wrappedValue = try Initiative.importedGoal(data, existing: store.projects)
                            error = nil
                        } catch { self.error = error.localizedDescription }
                    }.disabled(!goal.wrappedValue.isEmpty)
                    .help("空白时可导入 UTF-8 txt，首行为项目名。核对全文后再启动，内容将分享给各评审岗位。")
                    Spacer()
                    if store.fromChat {
                        Button("返回聊天") { store.cancelProjectPreview() }.buttonStyle(.link)
                    } else if !store.projects.isEmpty || !(store.business.projectFiles ?? []).isEmpty { Button("取消") { store.newProject = nil }.buttonStyle(.link) }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("想做什么，给谁用？只有一个方向也可以").fontWeight(.semibold)
                    TextField("例如：给小电商团队找一个他们愿意付费解决的问题", text: goal, axis: .vertical)
                        .textFieldStyle(.roundedBorder).lineLimit(3...6)
                }
                VStack(alignment: .leading, spacing: 0) {
                    let missing = Self.seats.filter { work, duty, _ in
                        !work.required && store.member(for: work) == nil && !store.active.contains { $0.duty == duty }
                    }
                    HStack {
                        Text("项目成员").scaledFont(.headline)
                        Spacer()
                        if !missing.isEmpty {
                            Menu("补充成员（\(missing.count)）") {
                                ForEach(missing.map { $0.1 }, id: \.self) { duty in
                                    Button("新增\(duty)成员") { store.employees.editing = newMember(duty) }
                                }
                            }.fixedSize()
                        }
                    }.padding(.bottom, 6)
                    ForEach(Array(Self.seats.enumerated()), id: \.offset) { i, seat in
                        if i > 0 { Divider() }
                        line(seat.0, seat.1, seat.2)
                    }
                }.card()
                ResearchPermission(enabled: $publicResearch)
                Text("项目说明和各阶段成果会分享给参与成员。立项前约 8 个只读任务，使用各自的 AI 额度。批准后才开发，正式上线和对外发布需另行授权。")
                    .foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
                if let error { Text(error).foregroundStyle(.red) }
                Button("开始分工，让产品牵头") {
                    do { started(try store.projectSession.launch(goal.wrappedValue, publicResearch: publicResearch)); error = nil } catch { self.error = error.localizedDescription }
                }.buttonStyle(SoftButton(strong: true))
                    .disabled(goal.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).count < 4 || store.member(for: .research) == nil)
            }.frame(maxWidth: 620, alignment: .leading).padding(2).frame(maxWidth: .infinity)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private static let seats: [(Initiative.Work, String, String)] = [
        (.research, "产品", "拆分任务，写立项书，最后验收汇总"), (.tech, "研发", "评估工期，批准后编写代码和测试"),
        (.operations, "运维", "接收研发交付，验证部署、监控与回滚"), (.supply, "采购", "评估物料和交期"),
        (.market, "市场", "验证用户聚集地与获客路径"), (.sales, "销售", "对照报价和拒付理由，跟进线索"), (.cost, "财务", "核算单位贡献和回本条件")]

    private func line(_ work: Initiative.Work, _ duty: String, _ job: String) -> some View {
        let member = store.member(for: work)
        return HStack(spacing: 10) {
            if let member { Portrait(role: member, edge: 24) } else { Image(systemName: "person.crop.circle.dashed").frame(width: 24).foregroundStyle(Palette.fine) }
            Text(duty).fontWeight(.medium).frame(width: 34, alignment: .leading)
            Text(job).foregroundStyle(Palette.fine)
            Spacer()
            if let member {
                if (work == .tech || work == .operations), store.workspace.roles[member]?.access != .workspaceWrite {
                    Text("只读").scaledFont(.caption).foregroundStyle(alertOrange)
                        .help(work == .operations ? "只能检查部署方案和风险，不能改动环境。" : "只能评估方案，不能写代码。")
                }
                Text(member.shortName)
            }
            else if let unbound = store.active.first(where: { $0.duty == duty }) { Button("给\(unbound.shortName)选目录") { store.chooseDirectory(unbound) }.buttonStyle(.link) }
            else if work.required {
                Text("必需").foregroundStyle(alertOrange)
                Button("新增\(duty)成员") { store.employees.editing = newMember(duty) }.buttonStyle(SoftButton(strong: true))
            } else { Text("暂无负责人").foregroundStyle(Palette.fine) }
        }.frame(minHeight: 38)
    }
}

/// The one decision of a project, in the chat and on its own page.
struct ProjectDecision: View {
    let store: AppStore
    let item: Initiative
    let full: Bool
    @State private var change = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(full ? "要立项吗？" : "要立项吗？\(item.title)").scaledFont(.system(size: full ? 15 : 13, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 18) {
                fact("总成本", item.cost.map { "¥\(number($0))" })
                fact("工期", item.days.map { "\(number($0)) 天" })
            }
            let reviews = item.steps.filter { $0.status == .done && $0.estimate?.verdict != nil }
            ForEach(reviews) { step in
                HStack {
                    Text(step.work.duty)
                    Spacer()
                    Text(step.estimate!.verdict!.rawValue).foregroundStyle(step.estimate?.verdict == .support ? moneyGreen : alertOrange)
                }
            }
            if !item.absentDuties.isEmpty {
                Text("没有参加：\(item.absentDuties.joined(separator: "、"))，相关数字待核对。").foregroundStyle(alertOrange).fixedSize(horizontal: false, vertical: true)
            }
            let assessment = item.strategy
            Text("产品建议 · " + assessment.decision).scaledFont(.headline)
            if full {
                MarkdownReply(item.step(.proposal).result, directory: nil).equatable()
                Text("请打开原件核实用户身份、投入和现有方案的缺口。系统仅检查格式与重复来源。").foregroundStyle(Palette.fine)
                DisclosureGroup("核对来源、报价与渠道依据") {
                    ForEach(item.steps.filter { [.research,.market,.sales,.cost].contains($0.work) }) { step in
                        Text(step.work.name).fontWeight(.medium)
                        MarkdownReply(step.result, directory: nil).equatable()
                    }
                }
                if !assessment.allowsBuild {
                    Text("暂不开发。请核对原始记录，确认现成方案仍有缺口。").foregroundStyle(alertOrange)
                    ForEach(assessment.gaps, id: \.self) { Text($0).foregroundStyle(Palette.fine) }
                    ResearchSupplement(store: store, item: item).id(item.id)
                }
            }
            HStack(spacing: 8) {
                if full && assessment.allowsBuild { Button("核对通过，开始做") { store.projectSession.decide(item.id) { $0.approve() } }.buttonStyle(SoftButton(strong: true)).help("研发交付后先复测，再准备演示和销售跟进") }
                else if !full { Button("看立项书再决定") { store.showProject(item.id) }.buttonStyle(SoftButton(strong: true)) }
                Button("不做") { store.projectSession.decide(item.id) { $0.drop() } }.buttonStyle(SoftButton())
            }
            if full {
                HStack {
                    TextField("想改什么？例如：先只做网页版，预算控制在 5000 以内", text: $change).textFieldStyle(.roundedBorder)
                    Button("按这个重做计划") { store.projectSession.decide(item.id) { $0.revise(change) } }
                        .disabled(change.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).help("保留需求调研，重新写计划和评审")
                }
            }
        }.card(0.75)
    }

    private func fact(_ label: String, _ value: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).scaledFont(.system(size: 12)).foregroundStyle(Palette.fine)
            Text(value ?? "待核对").scaledFont(.system(size: 17, weight: .semibold)).foregroundStyle(value == nil ? alertOrange : Palette.ink)
        }
    }
}

struct LeadEditor: View {
    let store: AppStore
    let form: ProjectsPanel.LeadForm
    @State private var name = ""
    @State private var need = ""
    @State private var followUp = Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date()
    @State private var error: String?
    var onClose: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismissSheet
    private func dismiss() {
        if let onClose { onClose() } else { dismissSheet() }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("记一条来自\(form.platform)的线索").scaledFont(.title2.bold())
            Form {
                TextField("客户名称", text: $name)
                TextField("要解决的问题", text: $need, axis: .vertical).lineLimit(2...4)
                DatePicker("下次跟进", selection: $followUp, displayedComponents: .date)
            }
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    var item = Customer(created:form.day)
                    item.studioRelease = form.origin
                    (item.name, item.need, item.source, item.project, item.followUp, item.next) = (name, need, form.platform, form.project, followUp, "首次回复")
                    do { try store.saveCustomer(item); dismiss() } catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
            }
        }.textFieldStyle(.roundedBorder).padding(22).frame(width: onClose == nil ? 460 : nil).foregroundStyle(Palette.ink).background(Palette.paper)
    }
}

private struct TrialControls: View {
    let store: AppStore
    let item: Initiative
    @State private var editing = false
    @State private var directory = ""
    @State private var objective = ""
    @State private var problem = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let trial = item.trial {
                Text("离线协作 · " + trial.directory).textSelection(.enabled)
                if let correction = item.correction { Text(correction).foregroundStyle(alertOrange) }
                if let last = item.priorReviews?.last, item.evidence != nil {
                    DisclosureGroup("复验前的结论") { Text(last.result).textSelection(.enabled) }
                }
            }
            if (item.canRepeat && (item.trial == nil || item.canComplete) && store.projectSession.phasePlan(item) == nil) || (item.stage == .deciding && item.strategy.allowsBuild) {
                if editing {
                    TextField("研发工作区内的项目子目录（绝对路径）", text: $directory)
                    TextField("本轮要求（选填）", text: $objective, axis: .vertical).lineLimit(1...4)
                    Text("仅限本轮离线试点。授权同一工作区的 Codex 研发负责人、其下属及运维在所选目录读写，其他岗位只读。保留原员工设置，不对外发布。").foregroundStyle(Palette.fine)
                    if !problem.isEmpty { Text(problem).foregroundStyle(alertOrange) }
                    HStack {
                        Button("启动本轮协作") {
                            do {
                                try store.projectSession.startTrial(item.id, directory: directory, objective: objective)
                                editing = false
                            } catch { problem = error.localizedDescription }
                        }.buttonStyle(SoftButton(strong: true)).disabled(directory.isEmpty)
                        Button("取消") { editing = false }.buttonStyle(.link)
                    }
                } else {
                    Button(item.canRepeat ? "另开一轮协作…" : "授权目录并立项") {
                        directory = item.trial?.directory ?? ""
                        objective = ""
                        problem = ""
                        editing = true
                    }.buttonStyle(SoftButton())
                }
            }
            if let last = item.previousRounds?.last {
                DisclosureGroup("上一轮交付记录") {
                    ForEach(last, id: \.work) { step in
                        Text(step.archivedTitle ?? step.work.name).fontWeight(.semibold)
                        Text(step.result).textSelection(.enabled)
                    }
                }
            }
        }
    }
}

import SwiftUI
import MyteamCore

/// One page per pending event. The pager owns drafts so recycling a page
/// cannot copy an answer to a different employee or lose it on a swipe.
struct AttentionPanel: View {
    let store: AppStore
    let compose: (String) -> Void
    @State private var editingAccounts = false
    @State private var editingIssue: Issue?
    @State private var showingTip = false
    private var selection: String? {
        get { store.classicRails.notificationID }
        nonmutating set { store.classicRails.notificationID = newValue }
    }
    @State private var expanded: String?
    @State private var memory: ProjectMemory?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let items = store.railEvents
        let ids = items.map(\.id)
        let index = ids.firstIndex(of: selection ?? "") ?? 0
        VStack(alignment: .leading, spacing: 6) {
            if items.isEmpty {
                if let focus = store.focus {
                    ViewThatFits(in: .vertical) {
                        focusArea.fixedSize(horizontal: false, vertical: true).disabled(!store.onDesk)
                        preview([focus.project, focus.title].compactMap { $0 }.joined(separator: " · "), action: "查看建议") { showingTip = true }.disabled(!store.onDesk)
                    }
                } else {
                    Label("暂时没有等你决定的事", systemImage: "checkmark.circle")
                        .foregroundStyle(Palette.fine).padding(.vertical, 6)
                }
                Spacer(minLength: 0)
            } else {
                HStack(spacing: 4) {
                    Text("等你决定").scaledFont(.headline)
                    priority(items[index].priority)
                    Spacer(minLength: 0)
                    if store.focus != nil {
                        Button { showingTip = true } label: {
                            Image(systemName: "lightbulb").frame(width: 22, height: 24)
                        }.buttonStyle(.plain).help("查看今日建议").disabled(!store.onDesk).accessibilityLabel("今日建议")
                    }
                    if ids.count > 1 {
                        arrow(-1, index, ids)
                        Text("\(index + 1)/\(ids.count)").scaledFont(.caption.monospacedDigit()).foregroundStyle(Palette.fine)
                            .accessibilityLabel("第 \(index + 1) 件，共 \(ids.count) 件")
                        arrow(1, index, ids)
                    }
                }.lineLimit(1).frame(height: 24)
                GeometryReader { geo in
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 0) {
                            ForEach(items) { item in
                                page(item).disabled(!store.onDesk)
                                    .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                                    .clipped()
                                    .id(item.id)
                            }
                        }.scrollTargetLayout()
                    }
                    .scrollIndicators(.hidden)
                    .scrollTargetBehavior(.paging)
                    .scrollPosition(id: Binding(get: { selection }, set: { selection = $0 }), anchor: .leading)
                    .id(ids)
                    .accessibilityIdentifier("attention-pages")
                    .highPriorityGesture(DragGesture(minimumDistance: 20).onEnded { value in
                        let delta = value.translation
                        guard abs(delta.width) > max(32, abs(delta.height) * 1.5) else { return }
                        move(to: index + (delta.width < 0 ? 1 : -1), in: ids)
                    })
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: ids) { old, next in
            if let expanded, !next.contains(expanded) { self.expanded = nil }
            if let selection, !next.contains(selection) || (selection == old.first && store.classicRails.answers.isEmpty && expanded == nil) {
                self.selection = next.first
            }
        }
        .popover(isPresented: $showingTip) {
            focusArea.padding(14).frame(width: 380).background(Palette.paper)
        }
        .sheet(item: $editingIssue) { IssueEditor(store: store, item: $0) }
        .sheet(isPresented: $editingAccounts) { AccountsEditor(store: store, key: AppStore.period(), month: store.thisMonth) }
        .sheet(item: $memory) { MemoryEditor(store: store, memory: $0) }
    }

    private func arrow(_ direction: Int, _ index: Int, _ ids: [String]) -> some View {
        let label = direction < 0 ? "上一件" : "下一件"
        return Button { move(to: index + direction, in: ids) } label: {
            Image(systemName: direction < 0 ? "chevron.left" : "chevron.right")
                .scaledFont(.system(size: 11, weight: .semibold))
                .frame(width: 23, height: 23).background(Palette.tan, in: RoundedRectangle(cornerRadius: 6))
        }.buttonStyle(.plain).disabled(!ids.indices.contains(index + direction))
            .accessibilityLabel(label).help(label + "，也可以左右滑动")
    }

    private func move(to index: Int, in ids: [String]) {
        guard ids.indices.contains(index) else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { selection = ids[index] }
    }

    private func priority(_ value: AttentionEvent.Priority) -> some View {
        let (title, color): (String, Color) = switch value {
        case .urgent: ("紧急", .red)
        case .high: ("优先", alertOrange)
        case .normal: ("普通", Palette.blue)
        case .suggestion: ("建议", Palette.fine)
        }
        return Text(title).scaledFont(.caption.weight(.medium)).foregroundStyle(color)
            .padding(.horizontal, 6).padding(.vertical, 2).background(color.opacity(0.1), in: Capsule())
    }

    private func page(_ item: AttentionEvent) -> some View {
        ViewThatFits(in: .vertical) {
            card(item, full: false).fixedSize(horizontal: false, vertical: true)
            preview(summary(item), action: "查看并处理") { expanded = item.id }
        }.padding(1)
            .popover(isPresented: Binding(get: { expanded == item.id }, set: { if !$0 { expanded = nil } })) {
                ScrollView {
                    card(item, full: true).padding(12)
                }.frame(width: 420, height: 400).background(Palette.paper)
            }
    }

    private func preview(_ text: String, action: String, open: @escaping () -> Void) -> some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: text).fontWeight(.medium).lineLimit(4).multilineTextAlignment(.leading)
                Label(action, systemImage: "arrow.up.right.square").scaledFont(.callout).foregroundStyle(Palette.blue)
                    .layoutPriority(1)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
                .background(Palette.tan.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
        }.buttonStyle(.plain).help(text)
    }

    private func summary(_ item: AttentionEvent) -> String {
        item.summary
    }

    @ViewBuilder private func card(_ event: AttentionEvent, full: Bool) -> some View {
        switch event {
        case .question(let item, _):
            if let request = DeviceRequest(question: item.question) {
                DeviceApproval(store: store, decision: item, request: request)
            } else if let hire = HireRequest(question: item.question) {
                if full { HireCard(store: store, decision: item, hire: hire) }
                else { preview(summary(event), action: "查看员工档案") { expanded = event.id } }
            } else if let skill = CapabilityRequest(question: item.question) {
                if full { SkillCard(store: store, decision: item, skill: skill) }
                else { preview(summary(event), action: "查看工作方法") { expanded = event.id } }
            } else {
                DecisionCard(store: store, decision: item)
            }
        case .failure(let notice):
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Label("执行失败", systemImage: "exclamationmark.triangle.fill").foregroundStyle(alertOrange)
                    Spacer()
                    Menu {
                        Button("修改任务") { expanded = nil; store.editRoutine(notice) }
                        Button("忽略本次") { store.ignoreRoutineNotice(notice) }
                    } label: { Image(systemName: "ellipsis") }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        .help("失败任务操作").accessibilityLabel("失败任务操作")
                }
                Text(notice.title).fontWeight(.semibold)
                let cause = store.routines.first { $0.id == notice.routine }?.cause ?? StopCause.classify(notice.problem)
                Text("\(cause.what)。\(cause.advice)").fixedSize(horizontal: false, vertical: true)
                Text(notice.problem).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
                Text("\(notice.created.formatted()) · 已尝试 \(notice.tries) 次").scaledFont(.caption).foregroundStyle(Palette.fine)
                Button("立即重试") { store.retryRoutine(notice) }.buttonStyle(SoftButton(strong: true))
            }.card(0.75)
        case .project(let item):
            if item.needsCloseout {
                preview(item.title + " · " + item.reviewStatus, action: "查看阶段结论") {
                    expanded = nil
                    store.showProject(item.id)
                }
            } else if full { ProjectDecision(store: store, item: item, full: true) }
            else { preview(summary(event), action: "查看立项书") { expanded = event.id } }
        case .memory(let item):
            VStack(alignment: .leading, spacing: 8) {
                Text("\(item.employee) 建议写入全公司记忆").fontWeight(.semibold)
                Text(verbatim: item.text).fixedSize(horizontal: false, vertical: true)
                Text("批准后相关岗位可按需查阅，制度与红线随变化同步。").scaledFont(.caption).foregroundStyle(Palette.fine)
                HStack(spacing: 8) {
                    Button("批准") { store.curate { try $0.approve(item) } }.buttonStyle(SoftButton(strong: true))
                    Button("改后批准…") { expanded = nil; memory = item }.buttonStyle(SoftButton())
                    Button("不采用", role: .destructive) { store.curate { $0.forget(item) } }.buttonStyle(SoftButton())
                }
            }.card()
        case .lesson(let role, let item):
            VStack(alignment: .leading, spacing: 8) {
                Text("\(role.shortName) 想记住一条经验").fontWeight(.semibold)
                Text(verbatim: item.text).fixedSize(horizontal: false, vertical: true)
                Text(verbatim: "依据你说的：「\(item.quote)」").scaledFont(.callout).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
                Text(item.project == nil ? "确认后，\(role.shortName) 以后每次任务都照做，换 AI 工具也不会忘。可在员工资料里修改或删除。"
                     : "确认后，\(role.shortName) 在这个项目的任务里都照做。可在员工资料里修改或删除。")
                    .scaledFont(.caption).foregroundStyle(Palette.fine)
                HStack(spacing: 8) {
                    Button("记住") { store.curate { $0.confirm(item, of: role) } }.buttonStyle(SoftButton(strong: true))
                    Button("不采用", role: .destructive) { store.curate { $0.drop(item, of: role) } }.buttonStyle(SoftButton())
                }
            }.card()
        case .proposal(let ask): proposal(ask)
        }
    }
    // MARK: One thing to do

    @ViewBuilder private var focusArea: some View {
        VStack(alignment: .leading, spacing: 10) {
            let options = store.todaysOptions
            let advice = store.review(for: options)
            if let focus = advice?.chosen ?? options.first {
                HStack {
                    Text("今日建议").scaledFont(.headline)
                    Spacer()
                    if !store.planningOptions(options).isEmpty {
                        Button(store.planningBrief ? "秘书正在统筹…" : advice == nil ? "请秘书统筹" : "重新统筹") {
                            store.planToday()
                        }.buttonStyle(.plain).foregroundStyle(Palette.blue)
                            .disabled(store.planningBrief || !store.live || store.locked)
                            .help("将候选项目名称、摘要和可见的讨论主题交给秘书模型比较优先级，仅提供建议。")
                    }
                }
                VStack(alignment: .leading, spacing: 9) {
                    if let name = focus.project {
                        Text(name).scaledFont(.subheadline.weight(.semibold)).foregroundStyle(Palette.blue)
                    }
                    Text(focus.title).scaledFont(.system(size: 15, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                    Text(focus.why).fixedSize(horizontal: false, vertical: true)
                    if let advice {
                        Text("秘书建议 · \(advice.reason)\n\(advice.next)").fixedSize(horizontal: false, vertical: true)
                    }
                    Text(focus.how).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
                    VStack(alignment: .leading, spacing: 8) { actions(focus) }.padding(.top, 2)
                }.card(0.75)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("今天没有其他建议").scaledFont(.system(size: 15, weight: .semibold))
                    Text("项目、客户或账目有变化时会更新，也可以直接在群聊里派活。").foregroundStyle(Palette.fine)
                }.card()
            }
        }
    }

    @ViewBuilder private func actions(_ focus: DailyBrief.Focus) -> some View {
        switch focus.action {
        case .project(let id, let label):
            HStack {
                Button(label) { showingTip = false; store.showProject(id) }.buttonStyle(SoftButton(strong: true))
                Button("今天略过") { store.skip(focus) }.buttonStyle(SoftButton())
            }
        case .issue(let id):
            HStack {
                Button("核对反馈") {
                    showingTip = false
                    editingIssue = store.business.issues.first { $0.id == id && $0.closed == nil }
                }.buttonStyle(SoftButton(strong: true))
                Button("今天略过") { store.skip(focus) }.buttonStyle(SoftButton())
            }
        case .preview(let id):
            HStack {
                Button("预览分工") {
                    guard let file = store.business.projectFiles?.first(where: { $0.id == id && $0.initiative == nil }) else { return }
                    showingTip = false
                    var goal = [file.name, file.summary]
                    if let advice = store.review(for: store.todaysOptions), advice.chosen == focus {
                        goal.append("待确认的下一步：\(advice.next)")
                    }
                    store.prepareProject(goal.joined(separator: "\n"), fileID: id)
                }.buttonStyle(SoftButton(strong: true))
                Button("今天略过") { store.skip(focus) }.buttonStyle(SoftButton())
            }
        case .assign(let role, let task):
            HStack(spacing: 8) {
                Button("派给\(role.shortName)") { showingTip = false; store.accept(focus) }.buttonStyle(SoftButton(strong: true)).help(task)
                Menu {
                    Button("修改后再派发") { showingTip = false; compose("@\(role.title) \(task)") }
                    Button("今天略过") { store.skip(focus) }
                } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help("更多安排").accessibilityLabel("更多安排")
            }
        case .accounts:
            Button("填写账目") { showingTip = false; editingAccounts = true }.buttonStyle(SoftButton(strong: true))
            Button("今天略过") { store.skip(focus) }.buttonStyle(SoftButton())
        case .hire:
            Button("新增销售") {
                showingTip = false
                var form = EmployeeForm()
                form.name = "销售"
                form.job = "寻找潜在客户，了解需求，跟进报价，为成交和回款负责"
                store.employees.editing = form
            }.buttonStyle(SoftButton(strong: true))
            Button("今天略过") { store.skip(focus) }.buttonStyle(SoftButton())
        }
    }

    private func names(_ roles: [Role]) -> String {
        roles.count > 2 ? "\(roles.count) 位成员" : roles.map(\.shortName).joined(separator: "、")
    }

    @ViewBuilder private func proposal(_ ask: DailyBrief.Proposal) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            switch ask {
            case .setBackup(let roles):
                let idle = Engine.allCases.filter { engine in
                    store.status[engine] == "已登录" && store.members(preferring: engine).isEmpty && store.members(backedBy: engine).isEmpty
                }
                Text("给成员设置备用 AI 吗？").fontWeight(.semibold)
                Text("\(names(roles))没有备用 AI，额度用完就会停工。" + (idle.isEmpty ? "" : "\(idle.map(\.rawValue).joined(separator: " 和 ")) 已登录，目前没有成员在用。"))
                    .foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button("设置备用") { store.employees.editing = store.form(for: roles[0]) }.buttonStyle(SoftButton(strong: true))
                        .disabled(store.workspace.roles[roles[0]]?.current != nil).help("从\(roles[0].shortName)开始")
                    Button("先不用") { store.decline(ask) }.buttonStyle(SoftButton()).help("本月不再提醒")
                }
            }
        }.card()
    }
}

extension AttentionEvent {
    var summary: String {
        switch self {
        case .question(let decision, _): "\(decision.employee) · \(decision.notice)"
        case .failure(let notice): "执行失败 · \(notice.title)\n\(notice.problem)"
        case .project(let item): (item.stage == .deciding ? "等待立项 · " : "阶段收尾 · ") + item.title
        case .memory(let item): "共享记忆 · \(item.text)"
        case .lesson(let role, let item): "\(role.shortName) 的经验 · \(item.text)"
        case .proposal: "给成员设置备用 AI 吗？"
        }
    }
}

/// The approval or question a reply brought, right under it in the chat.
struct ChatDecision: View {
    let store: AppStore
    let decision: Decision
    /// The reply above is open in full, so its last line already shows the question.
    let asked: Bool

    var body: some View {
        if let request = DeviceRequest(question: decision.question) { DeviceApproval(store: store, decision: decision, request: request) }
        else if let hire = HireRequest(question: decision.question) { HireCard(store: store, decision: decision, hire: hire) }
        else if let skill = CapabilityRequest(question: decision.question) { SkillCard(store: store, decision: decision, skill: skill) }
        else { DecisionCard(store: store, decision: decision, asked: asked) }
    }
}

/// A question from a member, answered in place.
struct DecisionCard: View {
    let store: AppStore
    let decision: Decision
    var asked = false
    private var reply: String {
        get { store.classicRails.answers[decision.id] ?? "" }
        nonmutating set { store.classicRails.answers[decision.id] = newValue.isEmpty ? nil : newValue }
    }

    var body: some View {
        let busy = store.collecting.contains(decision.id)
        let goAhead = decision.asksGoAhead
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if let role = store.workspace.employees.first(where: { $0.id == decision.employeeID }) { Portrait(role: role, edge: 22) }
                Text(asked ? "等你决定" : "\(decision.employee) 问你").foregroundStyle(Palette.blue).fontWeight(.medium).lineLimit(1)
                Spacer()
                if !goAhead {
                    Button("跳过") { skip() }.buttonStyle(.link).disabled(store.locked || busy)
                        .help("关闭这条问题，不回答，也不让员工继续执行")
                }
            }
            if !asked {
                Text(verbatim: decision.question).fontWeight(.semibold).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            if goAhead {
                HStack(spacing: 8) {
                    Button(Decision.goAhead) { if store.answer(decision, with: Decision.goAhead) { reply = "" } }
                        .buttonStyle(SoftButton(strong: true)).help("回答并让成员继续")
                    Button("先不做") { skip() }.buttonStyle(SoftButton()).help("关闭这条问题，员工不会继续执行")
                }.disabled(store.locked || busy)
            }
            if busy {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("正在查公开资料…").foregroundStyle(Palette.fine) }
            } else { ForEach(decision.options, id: \.self) { option in
                Button { store.answer(decision, with: option) } label: { Text(verbatim: option)
                        .fontWeight(.medium).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Palette.tan, in: RoundedRectangle(cornerRadius: 6)) }
                    .buttonStyle(.plain).help("回答并让成员继续：\(option)")
            } }
            HStack(spacing: 6) {
                TextField(goAhead || !decision.options.isEmpty ? "或写下你的决定" : "写下你的决定", text: Binding(get: { reply }, set: { reply = $0 }))
                    .textFieldStyle(.roundedBorder).onSubmit(send)
                Button("回答", action: send).disabled(busy || reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.card(0.75).accessibilityIdentifier("decision-\(decision.id)")
    }

    private func send() { if store.answer(decision, with: reply) { reply = "" } }
    private func skip() { store.dismiss(decision); reply = "" }
}

/// What a method does, in full, before it is approved.
struct SkillText: View {
    let store: AppStore
    let skill: CapabilityRequest
    @State private var reading = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: skill.purpose).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            (Text("触发词：").bold() + Text(verbatim: skill.triggers.joined(separator: "、"))).fixedSize(horizontal: false, vertical: true)
            Text("只会\(skill.effects.map(\.label).joined(separator: "、"))，不会增加成员的权限。\(skill.needs.isEmpty ? "" : "你提供：\(skill.needs.joined(separator: "；"))")")
                .scaledFont(.caption).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
            ForEach(store.workspace.clashes(of: skill), id: \.self) { item in
                Text("\(item)，说到这个词时秘书可能要问你派给谁。").scaledFont(.caption).foregroundStyle(alertOrange).fixedSize(horizontal: false, vertical: true)
            }
            Button(reading ? "收起工作方法" : "查看工作方法") { reading.toggle() }.buttonStyle(.link)
            if reading { MarkdownReply(skill.guide).equatable().padding(10).background(Palette.rule.opacity(0.08), in: RoundedRectangle(cornerRadius: 8)) }
        }
    }
}

/// A new method for a job, written by a member. One click and the job can use it.
struct SkillCard: View {
    let store: AppStore
    let decision: Decision
    let skill: CapabilityRequest
    @State private var reply = ""

    private var writer: Role? { store.workspace.employees.first { $0.id == decision.employeeID } }
    private var revising: Bool { writer.flatMap { store.workspace.roles[$0] }.map { $0.current != nil || !$0.pending.isEmpty } ?? false }
    private var improves: Bool { store.workspace.capabilities.contains { $0.name == skill.name && $0.duty == skill.duty } }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(skill.name).scaledFont(.system(size: 15, weight: .semibold))
                    Text("\(improves ? "改进\(skill.duty)能力" : "\(skill.duty)新能力") · 等你同意").scaledFont(.caption).foregroundStyle(Palette.blue)
                }
                Spacer()
                Button("不要") { store.dismiss(decision) }.buttonStyle(.link)
            }
            if improves { Text("会替换现在的「\(skill.name)」，旧版本保留，可以随时换回。").foregroundStyle(alertOrange).fixedSize(horizontal: false, vertical: true) }
            SkillText(store: store, skill: skill)
            Button(improves ? "同意替换" : "同意，马上启用") { store.approveSkill(decision) }.buttonStyle(SoftButton(strong: true)).disabled(revising)
            if revising { Text("\(decision.employee)正在处理任务，完成后再确认。").scaledFont(.caption).foregroundStyle(Palette.fine) }
            else {
                HStack(spacing: 6) {
                    TextField("或告诉\(writer?.shortName ?? "TA")怎么改", text: $reply).textFieldStyle(.roundedBorder).onSubmit(send)
                    Button("让 TA 改", action: send).disabled(reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }.card(0.75)
    }

    private func send() { if store.answer(decision, with: reply) { reply = "" } }
}

/// A new member's profile from HR. One click and the member is there.
struct HireCard: View {
    let store: AppStore
    let decision: Decision
    let hire: HireRequest
    @State private var reply = ""
    @State private var reading = false

    private var taken: Bool { store.workspace.employees.contains { $0.title.lowercased() == hire.name.lowercased() } }
    private var writer: Role? { store.workspace.employees.first { $0.id == decision.employeeID } }
    private var revising: Bool { writer.flatMap { store.workspace.roles[$0] }.map { $0.current != nil || !$0.pending.isEmpty } ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 9) {
                Portrait(index: hire.avatar, edge: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(hire.name).scaledFont(.system(size: 15, weight: .semibold))
                    Text("新员工 · 等你确认上岗").scaledFont(.caption).foregroundStyle(Palette.blue)
                }
                Spacer()
                Button("不录用") { store.dismiss(decision) }.buttonStyle(.link)
            }
            (Text("岗位职责：").bold() + Text(verbatim: hire.job)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            Text("\(hire.engine.rawValue)\(hire.backup.map { "，备用 \($0.rawValue)（同样权限）" } ?? "") · \(hire.access.label) · \(URL(fileURLWithPath: decision.project).lastPathComponent)\(hire.lead.map { " · 上级 \($0)" } ?? "")")
                .scaledFont(.caption).foregroundStyle(hire.access == .workspaceWrite ? alertOrange : Palette.fine).fixedSize(horizontal: false, vertical: true)
            Button(reading ? "收起配置文件" : "查看配置文件") { reading.toggle() }.buttonStyle(.link)
            if reading { MarkdownReply(hire.handbook).equatable().padding(10).background(Palette.rule.opacity(0.08), in: RoundedRectangle(cornerRadius: 8)) }
            if taken { Text("已有同名员工，请先修改姓名。").foregroundStyle(alertOrange) }
            HStack(spacing: 8) {
                Button("确认上岗") { store.hire(hire.form(directory: decision.project), for: decision) }.buttonStyle(SoftButton(strong: true)).disabled(taken || revising)
                Button("自己改") { store.employees.hiring = decision
                    var form = hire.form(directory: decision.project)
                    form.lead = store.workspace.employees.first { $0.title == hire.lead }?.id
                    store.employees.editing = form
                }.buttonStyle(SoftButton()).disabled(revising).help("打开员工窗口，改好再保存")
            }
            if revising { Text("\(decision.employee)正在处理任务，完成后再确认。").scaledFont(.caption).foregroundStyle(Palette.fine) }
            else {
                HStack(spacing: 6) {
                    TextField("或告诉\(writer?.shortName ?? "HR")怎么改", text: $reply).textFieldStyle(.roundedBorder).onSubmit(send)
                    Button("让 TA 改", action: send).disabled(reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }.card(0.75)
    }

    private func send() { if store.answer(decision, with: reply) { reply = "" } }
}

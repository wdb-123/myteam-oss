import SwiftUI
import MyteamCore

// Rows in the conversation: secretary entries, events and member replies.
extension Workbench {
    @ViewBuilder func secretaryRow(_ entry: SecretaryEntry, height: CGFloat) -> some View {
        let role = store.workspace.secretary
        switch entry {
        case .appointment(let item):
            OutgoingMessage(text: item.text, sentAt: item.created, openPaper: store.openPaper(titled:))
            chatRow(role.title, role: role, privateReply: true, message: item.preparation?.result ?? "已记录 \(item.agendaLabel) · \(item.text)")
            Button(store.preparationStatus(item) + " · 查看日程") { store.openBoard(.preparation(item.id)) }
                .buttonStyle(.link).padding(.leading, 36)
        case .turn(let turn):
            OutgoingMessage(text: turn.message, sentAt: turn.created, attachments: sentFiles(turn.attachments ?? []), openPaper: store.openPaper(titled:))
            if let refs = turn.references {
                Text("引用 · " + refs.map(\.title).joined(separator: "、")).scaledFont(.caption).foregroundStyle(Palette.fine)
            }
            if store.secretaryQueue.contains(turn.id) {
                HStack {
                    Portrait(role: role, edge: 28)
                    ProgressView().controlSize(.small)
                    if store.secretaryQueue.first == turn.id {
                        Text("\(role.title)正在回复…")
                        Button("停止") { store.secretaryJob?.cancel() }.buttonStyle(.link)
                    } else { Text("排队中") }
                }.foregroundStyle(Palette.fine)
                if store.secretaryQueue.first == turn.id {
                    Scope { ProgressStream(steps: store.runCoordinator.secretarySteps) }.padding(.leading, 36)
                }
            } else if let response = turn.response.result {
                chatRow(role.title, role: role, privateReply: true, message: response)
                    .overlay { UnreadMarker(store: store, id: turn.id, height: height) }
                secretaryActivity(turn.activity)
                if let handoff = turn.handoff, let member = store.active.first(where: { $0.id == handoff.employeeID }) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: handoff.instruction).textSelection(.enabled)
                        Button("为\(member.title)起草消息") {
                            store.openChat(member)
                            store.draft = handoff.instruction
                            inputFocused = true
                        }
                        .buttonStyle(.link)
                        .disabled(!store.draft.isEmpty || !store.attachments.isEmpty || !store.draftReferences.isEmpty || store.plan != nil)
                    }.padding(.leading, 36)
                }
                if let day = turn.agendaDay {
                    let items = store.todos.filter { $0.done == nil && $0.isDue(on: day) }.sorted(by: Todo.earlier)
                    let lines = items.map { $0.timeLabel + "  " + $0.text }
                    Text(verbatim: Routine.day(day) + "\n" + (lines.isEmpty ? "没有安排" : lines.joined(separator: "\n")))
                        .textSelection(.enabled).padding(.leading, 36)
                }
                if let item = turn.proposal {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(item.agendaLabel + "（本机时间）", systemImage: "calendar").fontWeight(.semibold)
                        if let original = turn.sourceTime { Text(original).foregroundStyle(Palette.fine) }
                        Text(verbatim: item.text)
                        if store.hasConflict(item) { Text("这个时段已有安排").foregroundStyle(.orange) }
                        HStack {
                            Button("保存到日程") { store.resolveAppointment(turn, save: true) }.buttonStyle(SoftButton(strong: true))
                            Button("忽略") { store.resolveAppointment(turn, save: false) }.buttonStyle(.link)
                        }
                    }.padding(.leading, 36)
                } else if let id = turn.saved, let item = store.todos.first(where: { $0.id == id }) {
                    Button("已记录 · " + item.agendaLabel) { store.openBoard(.preparation(id)) }
                        .buttonStyle(.link).padding(.leading, 36)
                }
            } else {
                chatRow(role.title, role: role, privateReply: true, message: turn.response.failure ?? "上次回复中断了。")
                    .overlay { UnreadMarker(store: store, id: turn.id, height: height) }
                Button("重试") { store.retrySecretary(turn) }.buttonStyle(.link).padding(.leading, 36)
            }
        }
    }

    @ViewBuilder func secretaryActivity(_ activity: [String]?) -> some View {
        if let steps = activity, let first = steps.first {
            DisclosureGroup("执行过程 · " + first) {
                ForEach(Array(steps.enumerated()), id: \.offset) { _, step in
                    StepLabel(step: AgentStep(.say, step), lines: 3)
                }
            }.scaledFont(.callout).foregroundStyle(Palette.fine).padding(.leading, 36)
        }
    }

    @ViewBuilder func eventRow(_ row: ChatHistory.Row, latest: Bool, expandReply: Bool = true) -> some View {
        let event = row.event
        switch event.kind {
        case let .user(message):
            OutgoingMessage(text: message, sentAt: event.sentAt, attachments: sentFiles(row.files), openPaper: store.openPaper(titled:))
        case let .clarify(message) where event.hits != nil:
            chatRow("\(store.workspace.secretary.title) · 查找结果", role: store.workspace.secretary, message: message)
            VStack(alignment: .leading, spacing: 7) {
                FoundList(hits: event.hits ?? []) { store.quote($0); inputFocused = true }
                if let question = store.workspace.question(before: event) {
                    Button("这不是查找，改为派活") { store.reconsider(question); inputFocused = true }.buttonStyle(.link)
                }
            }.padding(.leading, 36)
        case let .clarify(message) where event.automatic == true:
            chatRow("\(store.workspace.secretary.title) · 定时任务", role: store.workspace.secretary, message: message)
            // A task that gave up after its automatic retry can be run again right under the note.
            if let notice = store.routineNotices.first(where: { !$0.handled && message.contains("「\($0.title)」") && !message.contains("分钟后自动重试") }) {
                HStack(spacing: 12) {
                    Button("重试") { store.retryRoutine(notice) }.buttonStyle(SoftButton(strong: true))
                    Button("修改任务") { store.editRoutine(notice) }.buttonStyle(.link)
                    Button("忽略") { store.ignoreRoutineNotice(notice) }.buttonStyle(.link)
                }.padding(.leading, 36)
            }
        case let .clarify(message):
            chatRow("\(store.workspace.secretary.title) · 待确认", role: store.workspace.secretary, message: message)
            if store.live, message.contains("请选一位"), event.id == store.workspace.events.last?.id, let question = store.workspace.question(before: event) {
                let likely = Array(store.active.filter { message.contains($0.title) }.prefix(2))
                let others = store.active.filter { !likely.contains($0) }
                HStack(spacing: 8) {
                    ForEach(likely) { role in
                        Button("派给\(role.shortName)") { store.choose(question, for: role) }.buttonStyle(SoftButton(strong: true)).lineLimit(1)
                    }
                    if !others.isEmpty {
                        Menu { ForEach(others) { role in Button(role.title) { store.choose(question, for: role) } } }
                            label: { Text(likely.isEmpty ? "派给…" : "其他人") }.menuStyle(.button).buttonStyle(SoftButton()).fixedSize()
                    }
                }.padding(.leading, 36)
            }
        case let .dispatch(assignments):
            if assignments.count == 1, let task = assignments.first, !row.files.isEmpty || task.references != nil {
                VStack(alignment: .trailing, spacing: 8) { sentAttachments(task, files: row.files) }
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            ForEach(Array(assignments.enumerated()), id: \.offset) { index, task in
                if AssignmentLine.shows(event, task: task,
                                        active: AssignmentLine.active(event, index: index, task: task, store: store),
                                        live: store.live) {
                    AssignmentLine(store: store, event: event, index: index, task: task,
                                   multiple: assignments.count > 1, latest: latest)
                        .padding(.leading, 36)
                }
                if assignments.count > 1 { sentAttachments(task, files: task.attachments ?? []) }
            }
        case let .report(role, message, _) where role == .secretary:
            chatRow(role.title, role: role, privateReply: true, message: message)
            secretaryActivity(event.secretaryActivity)
        case let .report(role, message, nil) where ChatHistory.isStatusOnly(message):
            Label("\(role.title) · \(message)", systemImage: "stop.circle")
                .scaledFont(.callout).foregroundStyle(Palette.fine).padding(.leading, 36)
        case let .report(role, message, file):
            let report = file?.fullReply(for: message) ?? message
            chatRow(role.title, role: role, message: report, file: file?.isLegacyRunReport == true ? nil : file, run: event.run, expanded: expandReply)
            if let run = event.run, store.live {
                if let item = store.projects.first(where: { $0.reviewID == run && $0.needsCloseout }) {
                    Button { store.showProject(item.id) } label: {
                        Label(item.reviewStatus + " · 查看阶段结论", systemImage: "flag")
                    }.buttonStyle(.link).padding(.leading, 36)
                } else if let item = store.projects.first(where: { $0.sourceRun == run || $0.phase?.source == run ||
                    $0.steps.contains { $0.run == run } || $0.priorReviews?.contains { $0.run == run } == true ||
                    (role.duty == "产品" && report.contains("优先级") && store.phasePlan($0)?.source == run) }) {
                    Button { store.showProject(item.id) } label: {
                        Label("查看项目分工 · " + item.stage.rawValue, systemImage: "person.3")
                    }.buttonStyle(.link).padding(.leading, 36)
                } else if let goal = store.projectBrief(for: run, role: role, reply: report) {
                    Button { store.prepareProject(goal, owner: role, source: run) } label: {
                        Label("转为团队项目", systemImage: "person.3")
                    }.buttonStyle(SoftButton()).padding(.leading, 36).help("先核对项目说明与参与成员，确认后再派单")
                }
            }
        }
    }

    @ViewBuilder func sentAttachments(_ assignment: Assignment, files: [ChatAttachment]) -> some View {
        ForEach(assignment.references ?? []) { reference in
            Button { _ = store.addReference(reference); inputFocused = true } label: {
                Label(reference.title, systemImage: "bubble.left.and.bubble.right").foregroundStyle(Palette.blue)
            }.buttonStyle(.link).help("重新引用此对话").disabled(store.draftReferences.contains(where: { $0.id == reference.id }))
        }
        sentFiles(files)
    }

    func sentFiles(_ files: [ChatAttachment]) -> OutgoingAttachments? {
        guard !files.isEmpty else { return nil }
        return OutgoingAttachments(files: files, store: store) { inputFocused = true }
    }

    func chatRow(_ sender: String, role: Role, privateReply: Bool = false, message: String, file: Artifact? = nil, run: UUID? = nil, expanded: Bool = true) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Portrait(role: role, edge: 28)
            VStack(alignment: .leading, spacing: 5) {
                Text(sender).fontWeight(.semibold)
                VStack(alignment: .leading, spacing: 5) {
                    replyContent(role: role, privateReply: privateReply, message: message, run: run, expanded: expanded)
                    if let file {
                        Button { store.show(file) } label: { Label(file.filename, systemImage: "doc") }
                            .buttonStyle(.link).tint(Palette.fine)
                    }
                }
                .frame(maxWidth: role == .secretary && !privateReply ? nil : .infinity, alignment: .leading)
                .padding(.vertical, 5)
            }
        }
    }

    @ViewBuilder func replyContent(role: Role, privateReply: Bool, message: String, run: UUID?, expanded: Bool = true) -> some View {
        if role == .secretary && !privateReply {
            Text(verbatim: message).textSelection(.enabled)
        } else {
            let reportRun = store.live && run != nil && store.reportEntries.contains(where: { $0.id == run && $0.isReport }) ? run : nil
            let retryID = run.flatMap { store.workspace.retryTask($0, for: role) == nil ? nil : $0 }
            ChatReply(source: message, directory: privateReply ? nil : store.workspace.roles[role]?.directory,
                      reportRun: reportRun, branchRun: store.live && !privateReply ? run : nil,
                      retryID: retryID, retry: retryID.map { id in { store.retryReply(id, role: role) } },
                      openReport: reportRun.map { id in { store.openBoard(.run(id)) } },
                      openBranch: run.map { id in {
                          store.branchRequest = BranchRequest(source: .report(id), title: role.title + " · " + String(message.prefix(40)), prefill: store.draft)
                      } }, startExpanded: expanded, meta: run.flatMap { store.replyMeta($0) }).equatable()
        }
    }
}

/// A public search can return dozens of findings; the chat shows the first few.
private struct FoundList: View {
    let hits: [SearchHit]
    let quote: (SearchHit) -> Void
    @State private var all = false
    var body: some View {
        ForEach(all ? hits : Array(hits.prefix(5))) { hit in FoundRow(hit: hit) { quote(hit) } }
        if hits.count > 5 { Button(all ? "收起" : "显示全部 \(hits.count) 条") { all.toggle() }.buttonStyle(.link) }
    }
}

/// One finding, opened in place so the user never has to leave the chat.
private struct FoundRow: View {
    let hit: SearchHit
    let quote: () -> Void
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(hit.source).fontWeight(.semibold)
                Text(hit.title).foregroundStyle(Palette.fine).lineLimit(1)
                Spacer()
                if let date = hit.date { Text(date.formatted(Date.FormatStyle(locale: Locale(identifier: "zh_CN")).year().month().day())).scaledFont(.caption).foregroundStyle(Palette.fine).fixedSize() }
            }
            Text(verbatim: hit.text).lineLimit(open ? nil : 3).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                if hit.text.count > 90 || hit.text.contains("\n") { Button(open ? "收起" : "展开") { open.toggle() }.buttonStyle(.link) }
                if let link = hit.link.flatMap(URL.init(string:)), link.scheme == "https" { Link("原文", destination: link).help(link.absoluteString) }
                Button("带进下一个任务") { quote() }.buttonStyle(.link).help("把这段内容引用到输入框，由你选择发给谁")
            }
        }.padding(10).frame(maxWidth: .infinity, alignment: .leading).background(Palette.page, in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).stroke(Palette.rule.opacity(0.35)).allowsHitTesting(false) }
    }
}


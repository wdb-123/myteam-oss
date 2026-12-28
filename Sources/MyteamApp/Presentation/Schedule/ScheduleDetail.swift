import MyteamNavigation
import SwiftUI
import Quartz
import MyteamCore

extension AppStore {
    func scheduleStatus(_ id: UUID, role: Role, record: RunRecord?) -> String {
        if let record { return record.outcome == .completed ? "已完成" : "已停止" }
        if stopping.contains(id) { return "正在停止" }
        switch workspace.progress(of: id, by: role) {
        case .queued: return "排队中"
        case .running: return waiting.contains(role) ? "排队中" : "运行中"
        case nil: return "已结束"
        }
    }
}

struct ScheduleDetailView: View {
    let store: AppStore
    let item: ScheduleDetail
    @State private var editing: Routine?
    @State private var selected: UUID?

    private var routine: Routine? {
        guard case .routine(let id, _) = item else { return nil }
        return store.routines.first { $0.id == id }
    }

    private var attempts: [DailyAgenda.Task] {
        if case .assigned(let task, _) = item { return [task] }
        guard let routine else { return [] }
        return store.workspace.routineTasks(routine, on: item.day, in: store.business)
    }

    var body: some View {
        let list = attempts
        let task = list.first { $0.id == selected } ?? list.first
        let today = Calendar.current.isDateInToday(item.day)
        let owner = task?.assignment.role ?? store.workspace.employees.first { $0.id == routine?.member }
        let record = task.flatMap { task in task.record ?? store.workspace.runs.last { $0.id == task.id } }
        let complete = record?.outcome == .completed || (task == nil && routine?.reportFile(on: item.day) != nil)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "doc.richtext").foregroundStyle(Palette.fine)
                Text(complete ? (today ? "今日结果" : "当日结果") : task == nil && routine?.problem == nil ? "执行安排" : "执行情况").font(.headline)
                Text(Routine.day(item.day)).foregroundStyle(Palette.fine)
                if complete, let owner {
                    Divider().frame(height: 14)
                    Text(owner.title).lineLimit(1)
                    if let record {
                        Text(record.finished.formatted(date: .omitted, time: .shortened)).foregroundStyle(Palette.fine)
                    }
                }
                Spacer()
                if list.count > 1, let task {
                    Picker("执行记录", selection: Binding(get: { selected ?? task.id }, set: { selected = $0 })) {
                        ForEach(Array(list.enumerated()), id: \.element.id) { index, entry in
                            Text("第 \(list.count - index) 次 · \(store.scheduleStatus(entry.id, role: entry.assignment.role, record: entry.record))")
                                .tag(entry.id)
                        }
                    }.labelsHidden().frame(width: 150)
                }
                if let routine {
                    Button("定时设置") { editing = routine }
                }
            }
            if !complete {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: routine?.title ?? task?.assignment.instruction ?? "任务已删除")
                        .font(.headline).lineLimit(2)
                    HStack {
                        Text(owner?.title ?? "未指定员工")
                        if let record {
                            Text(record.finished.formatted(date: .omitted, time: .shortened))
                            Text(record.outcome == .completed ? "已完成" : "未完成")
                        } else if let routine {
                            Text("计划 \(routine.time)")
                        }
                    }.foregroundStyle(Palette.fine)
                }
            }
            Divider()
            if let task, let owner {
                let latest = task.id == list.first?.id
                let problem = latest && routine?.day == Routine.day(item.day) ? routine?.problem : nil
                if let record, record.outcome == .completed, let reply = store.workspace.taskReply(for: task.id),
                   !reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ResultDiscussion(store: store, record: record, owner: owner, reply: reply, title: routine?.title ?? "任务结果",
                                     file: latest && problem == nil ? routine?.reportFile(on: item.day) : nil,
                                     filingProblem: problem)
                        .id(task.id)
                        .onAppear { selected = task.id }
                } else if store.workspace.progress(of: task.id, by: owner) != nil {
                    let state = store.scheduleStatus(task.id, role: owner, record: nil)
                    let step = store.workspace.roles[owner]?.current?.id == task.id ? store.steps[owner]?.last?.text : nil
                    placeholder(state, detail: step ?? "结果生成后会自动显示在这里。")
                } else {
                    let reason = problem ?? store.workspace.taskReply(for: task.id) ?? "本次执行没有返回正文。"
                    let cause = problem == nil ? record?.reason : routine?.cause ?? StopCause.classify(reason)
                    failure(cause, original: reason, retry: problem == nil ? nil : routine?.retry)
                }
            } else if let routine {
                if routine.day == Routine.day(item.day), let problem = routine.problem {
                    failure(routine.cause ?? StopCause.classify(problem), original: problem, retry: routine.retry)
                } else if let file = routine.reportFile(on: item.day) {
                    LegacyReport(store: store, path: file, folder: routine.folder).id(file)
                } else {
                    let scheduled = Calendar.current.date(bySettingHour: routine.at / 60, minute: routine.at % 60, second: 0, of: item.day)
                    let plan = "\(routine.rhythm) \(routine.time) · \(owner?.title ?? "未指定员工")"
                    let prefix = (scheduled ?? item.day) > Date() ? "" : "没有找到这一天的执行记录。\n\n"
                    placeholder(plan, detail: prefix + routine.task)
                }
            } else {
                placeholder("任务已删除", detail: "无法读取这项任务。")
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .foregroundStyle(Palette.ink).background(Palette.paper)
            .sheet(item: $editing) { RoutineEditor(store: store, item: $0) }
    }

    /// What happened and what to do first, the tool's own words below.
    private func failure(_ cause: StopCause?, original: String, retry: Date?) -> some View {
        guard let cause else { return placeholder("本次没有生成结果", detail: original, retry: retry) }
        let next = retry == nil ? cause.advice : "会自动重试一次。"
        return placeholder("本次没有生成结果：\(cause.what)", detail: next + "\n\n原文：" + original, retry: retry)
    }

    private func placeholder(_ title: String, detail: String, retry: Date? = nil) -> some View {
        ScrollView {
            VStack(spacing: 10) {
                Image(systemName: "clock").font(.title).foregroundStyle(Palette.fine)
                Text(title).font(.headline)
                Text(verbatim: detail).foregroundStyle(Palette.fine).textSelection(.enabled)
                if let retry { Text("下次重试 \(retry.formatted())") }
            }.padding(.top, 60).frame(maxWidth: .infinity)
        }
    }
}

private struct LegacyReport: View {
    let store: AppStore
    let path: String
    let folder: String
    @State private var report: (text: String, directory: String?)?

    var body: some View {
        ScrollView {
            if let report {
                ReportCanvas(report.text, directory: report.directory, title: URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent)
            } else { ProgressView() }
        }.task(id: folder) {
            report = nil
            let loaded = await Task.detached(priority: .utility) { [path, folder] () -> (String, String?) in
                let url = URL(fileURLWithPath: path)
                guard url.pathExtension == "md",
                      let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                      info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? 0) <= 2_000_000,
                      let text = try? String(contentsOf: url, encoding: .utf8) else { return ("无法预览这份历史报告。", nil) }
                // Older results have no run directory. Only trust files inside the configured report folder.
                let verified = ProjectLocalFile.resolve(url, in: folder)
                return (text, verified?.deletingLastPathComponent().path)
            }.value
            if !Task.isCancelled { report = loaded }
        }
        HStack {
            Button("打开原文件") { store.openReport(path) }
            Text("缺少原始执行记录，仅支持查看。").foregroundStyle(Palette.fine)
        }
    }
}

private struct ResultDiscussion: View {
    let store: AppStore
    let record: RunRecord
    let owner: Role
    let reply: String
    let title: String
    let file: String?
    let filingProblem: String?
    @State private var preview: URL?
    @State private var asking = false
    @State private var note = ""
    @State private var question = ""
    @State private var error: String?

    private var hint: String {
        guard asking else { return "保存在本机，不发给员工" }
        let limit = ResultFeedback.quoteLimit
        let quote = reply.prefix(limit).endIndex == reply.endIndex ? "本次结果" : "结果前 \(limit) 字"
        return "附上\(quote)发给\(owner.title)，问答同步到群聊"
    }

    var body: some View {
        let entries = store.business.feedback(for: record.id)
        let documents = Workspace.ReportEntry.documents(in: reply).filter { $0.scheme == nil || $0.isFileURL || $0.scheme == "sandbox" }
        ScrollViewReader { reader in
            // Reserve the footer’s full height before sizing the scrollable result.
            VStack(alignment: .leading, spacing: 10) {
                if !documents.isEmpty {
                    HStack {
                        if preview != nil {
                            Button { preview = nil } label: { Label("返回报告", systemImage: "chevron.left") }
                                .buttonStyle(.link)
                        }
                        Spacer(minLength: 0)
                        Menu {
                            ForEach(documents, id: \.self) { url in
                                Button { preview = url } label: { Label(url.lastPathComponent, systemImage: "doc") }
                                    .disabled(preview == url)
                            }
                        } label: {
                            Label("附件 \(documents.count)", systemImage: "paperclip")
                        }.menuStyle(.borderlessButton).fixedSize()
                    }
                }
                Group {
                    if let preview {
                        BoardDocument(url: preview, directory: record.directory).id(preview)
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 12) {
                                ReportCanvas(reply, directory: record.directory, title: title)
                                if let filingProblem { Text("报告未能存入文件夹 · \(filingProblem)").foregroundStyle(alertOrange) }
                                if let file { Button("打开原文件") { store.openReport(file) }.buttonStyle(.link) }
                                DisclosureGroup("查看原任务") {
                                    Text(verbatim: record.instruction).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                                }.foregroundStyle(Palette.fine)
                                ForEach(entries) { entry in
                                    feedback(entry).id(entry.id)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 8)
                        }
                        .onChange(of: entries.count) {
                            if let last = entries.last { reader.scrollTo(last.id, anchor: .bottom) }
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .clipped()

                VStack(alignment: .leading, spacing: 8) {
                    Divider()
                    HStack {
                        Picker("反馈方式", selection: $asking) {
                            Text("批注").tag(false)
                            Text("追问").tag(true)
                        }.labelsHidden().pickerStyle(.segmented).frame(width: 136)
                            .onChange(of: asking) { error = nil }
                        Text(hint)
                            .font(.caption).foregroundStyle(Palette.fine)
                        Spacer()
                        if let last = entries.last {
                            Button("讨论 \(entries.count)") { preview = nil; Task { @MainActor in reader.scrollTo(last.id, anchor: .top) } }.buttonStyle(.link)
                        }
                    }
                    HStack(alignment: .bottom) {
                        TextField(asking ? "想让负责人解释或补充什么？" : "写下对这份结果的批注…",
                                  text: asking ? $question : $note, axis: .vertical)
                            .lineLimit(1...4).textFieldStyle(.roundedBorder).controlSize(.large)
                        Button(asking ? "发送追问" : "保存批注") { submit() }
                            .buttonStyle(.borderedProminent)
                            .fixedSize()
                            .disabled((asking ? question : note).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    if let error { Text(error).foregroundStyle(alertOrange) }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func feedback(_ entry: ResultFeedback) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            HStack {
                Text(entry.questionRun == nil ? "我的批注" : "我的追问").fontWeight(.semibold)
                Text(entry.created.formatted()).font(.caption).foregroundStyle(Palette.fine)
            }
            Text(verbatim: entry.text).textSelection(.enabled)
            if let id = entry.questionRun {
                if let answer = store.workspace.taskReply(for: id) {
                    Text(owner.title).fontWeight(.semibold)
                    MarkdownReply(answer, directory: record.directory).equatable()
                } else if store.workspace.progress(of: id, by: owner) != nil {
                    Text("\(owner.title) · \(store.scheduleStatus(id, role: owner, record: nil))").foregroundStyle(Palette.blue)
                } else {
                    Text("追问已中断，未收到回复。").foregroundStyle(alertOrange)
                }
            }
        }
    }

    private func submit() {
        do {
            if asking {
                try store.askAboutResult(record.id, question: question)
                question = ""
            } else {
                try store.updateBusiness { try $0.annotate(record.id, text: note) }
                note = ""
            }
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}

/// Resolve local links only on demand and relative to the project that produced the reply.
private struct BoardDocument: View {
    let url: URL
    let directory: String
    enum Content { case markdown(String, URL), quickLook(URL), unavailable }
    @State private var content: Content?

    var body: some View {
        Group {
            switch content {
            case .markdown(let body, let file):
                ScrollView { ReportCanvas(body, directory: file.deletingLastPathComponent().path, title: file.deletingPathExtension().lastPathComponent) }
            case .quickLook(let file):
                DocumentPreview(file: file)
            case .unavailable:
                ContentUnavailableView("无法预览", systemImage: "doc.questionmark",
                    description: Text("文件可能已移动，或位于这次任务的项目目录之外。"))
            case nil: ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            content = await Task.detached(priority: .userInitiated) { [url, directory] () -> Content in
                guard let file = ProjectLocalFile.resolve(url, in: directory),
                      file.pathExtension.lowercased() == url.pathExtension.lowercased(),
                      let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                      info.isRegularFile == true else { return .unavailable }
                if ["md", "markdown"].contains(file.pathExtension.lowercased()),
                   let size = info.fileSize, size <= 2_000_000, let text = try? String(contentsOf: file, encoding: .utf8) {
                    return .markdown(text, file)
                }
                return .quickLook(file)
            }.value
        }
    }
}

private struct DocumentPreview: NSViewRepresentable {
    let file: URL
    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal)!
        view.previewItem = file as NSURL
        return view
    }
    func updateNSView(_ nsView: QLPreviewView, context: Context) {}
    static func dismantleNSView(_ nsView: QLPreviewView, coordinator: ()) { nsView.close() }
}

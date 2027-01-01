import SwiftUI
import MyteamCore

/// The request is already visible above a normal dispatch. Keep the original
/// assignment available without repeating it or drawing a second message card.
struct AssignmentLine: View {
    let store: AppStore
    let event: GroupEvent
    let index: Int
    let task: Assignment
    let multiple: Bool
    let latest: Bool
    @State private var expanded = false

    /// The user's own bubble already shows a direct or secretary dispatch. Its
    /// routing line, quote and controls matter only until the task finishes,
    /// fails or is stopped. Automatic and forwarded work has no bubble, so it keeps its line.
    static func shows(_ event: GroupEvent, task: Assignment, active: Bool, live: Bool) -> Bool {
        shows(automatic: event.automatic == true, forwarded: event.by != nil, branch: task.branch != nil, active: active, live: live)
    }

    static func shows(automatic: Bool, forwarded: Bool, branch: Bool, active: Bool, live: Bool) -> Bool {
        !live || active || automatic || forwarded || branch
    }

    static func active(_ event: GroupEvent, index: Int, task: Assignment, store: AppStore) -> Bool {
        guard let runs = event.runs, runs.indices.contains(index) else { return false }
        if store.workspace.delivered(event.id, to: task.role) { return true }
        // A 补充 bundle has one row, under the newest message in it.
        let state = store.workspace.roles[task.role]
        if let bundle = [state?.current].compactMap({ $0 }).first(where: { $0.id == runs[index] }) ?? store.workspace.bundle(of: task.role).flatMap({ $0.id == runs[index] ? $0 : nil }),
           let items = bundle.assignment.followups, let last = items.last, last.id != event.id {
            return false
        }
        return store.workspace.progress(of: runs[index], by: task.role) != nil || store.stopping.contains(runs[index])
    }

    private var route: String {
        let target = task.role.title
        if task.branch != nil { return "分支 · " + target }
        if let id = event.by, let lead = store.workspace.employees.first(where: { $0.id == id }) {
            return "\(lead.title) 转交给 \(target)"
        }
        // Project steps and scheduled runs both use automatic dispatch.
        if event.automatic == true { return "自动派给 \(target)" }
        if event.direct == true { return "直发给 \(target)" }
        return "\(store.workspace.secretary.title) 已分派给 \(target)"
    }

    var body: some View {
        let summary = multiple || event.automatic == true || event.by != nil
        let label = route + (task.modelChoice.map { " · " + $0.label } ?? "")
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Button { expanded.toggle() } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.turn.down.right")
                        Text(verbatim: label).lineLimit(1).truncationMode(.middle)
                        if summary && !expanded {
                            Text(verbatim: "· " + task.instruction.prefix(120)).lineLimit(1).layoutPriority(-1)
                        }
                        Image(systemName: expanded ? "chevron.up" : "chevron.down").scaledFont(.caption2)
                    }.frame(minHeight: 20).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(expanded ? "收起任务指令" : "查看任务指令")
                .accessibilityLabel(Text(label + (expanded ? "，收起任务指令" : "，查看任务指令")))
                TaskControls(store: store, event: event, index: index, task: task, latest: latest)
                    .layoutPriority(1)
            }
            if let ids = event.runs, ids.indices.contains(index),
               store.workspace.roles[task.role]?.current?.id == ids[index] {
                Scope { ProgressStream(steps: store.steps[task.role] ?? []) }
                    .id(ids[index]).padding(.leading, 18)
            }
            if expanded {
                Text(verbatim: task.instruction).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true).padding(.leading, 18)
            }
        }.scaledFont(.callout).foregroundStyle(Palette.fine)
    }
}

/// Stop, take back or hand over one task, right where it was assigned.
struct TaskControls: View {
    let store: AppStore
    let event: GroupEvent
    let index: Int
    let task: Assignment
    /// The newest assignment can still be handed over after it ended.
    let latest: Bool

    @State private var editing = false
    @State private var redirecting = false

    var body: some View {
        let run = event.runs.flatMap { $0.indices.contains(index) ? $0[index] : nil }
        let bundle = store.workspace.bundle(of: task.role).flatMap { $0.id == run ? $0 : nil }
        let delivered = store.workspace.delivered(event.id, to: task.role)
        let progress = delivered ? nil : run.flatMap { store.workspace.progress(of: $0, by: task.role) }
        let stopping = run.map(store.stopping.contains) ?? false
        let movable = store.live && event.automatic != true && task.branch == nil && bundle == nil && !delivered
        if delivered {
            Text("已送达，正在处理").foregroundStyle(Palette.blue).scaledFont(.callout).fixedSize()
                .help("\(task.role.title) 正在运行的任务已经读到这条补充")
        } else if let bundle, let run {
            let count = bundle.assignment.followups?.count ?? 0
            HStack(spacing: 8) {
                Text(bundle.assignment.redirected == nil ? "排队中 · 补充 \(count) 条" : "改方向 · 补充 \(count) 条").foregroundStyle(Palette.fine)
                    .help("\(task.role.title) 当前任务结束后，这些补充合成一条发出")
                Button { editing = true } label: { Label("编辑", systemImage: "pencil") }
                    .buttonStyle(.plain).controlSize(.small)
                    .popover(isPresented: $editing) { FollowupEditor(store: store, role: task.role, bundle: bundle) }
                Button { store.stop(run, by: task.role) } label: { Label("撤回", systemImage: "arrow.uturn.backward") }
                    .buttonStyle(.plain).controlSize(.small).help("还没发出，全部取消")
            }.scaledFont(.callout).fixedSize()
        } else if progress != nil || latest && movable {
            HStack(spacing: 8) {
                if stopping {
                    ProgressView().controlSize(.small)
                    Text("正在停止…").foregroundStyle(Palette.fine)
                } else {
                    if let progress, let run {
                        let held = progress == .queued || store.waiting.contains(task.role)
                        let listening = progress == .running && store.holding.contains(task.role)
                        Text(listening ? "等你说完" : held ? "排队中" : "运行中").foregroundStyle(held || listening ? Palette.fine : Palette.blue)
                            .help(listening ? "接着说的话会合成这一条任务，停下几秒后再派出" : "")
                        Button { store.stop(run, by: task.role) } label: {
                            Label(progress == .queued ? "撤回" : "停止", systemImage: progress == .queued ? "arrow.uturn.backward" : "stop.fill")
                        }.buttonStyle(.plain).controlSize(.small)
                            .help(progress == .queued ? "还没开始，直接取消" : "只停这一条，\(task.role.title) 排队中的其他任务照常继续")
                        if progress == .running, store.live, task.branch == nil {
                            Button { redirecting = true } label: { Label("插话并改方向", systemImage: "arrow.triangle.turn.up.right.circle") }
                                .buttonStyle(.plain).controlSize(.small)
                                .help("停下当前这轮，保留已改的文件和会话，带着最新的话马上重新开始")
                                .popover(isPresented: $redirecting) { RedirectEditor(store: store, role: task.role, run: run) }
                        }
                    }
                    if movable {
                        Menu {
                            ForEach(store.active.filter { $0 != task.role }) { role in
                                Button(role.title) { store.reassign(task, run: progress == nil ? nil : run, to: role) }
                            }
                        } label: { Label("换人", systemImage: "arrow.left.arrow.right") }
                            .menuStyle(.borderlessButton).controlSize(.small).fixedSize()
                            .disabled(store.plan != nil || store.active.count < 2)
                            .help("把原话和附件交给另一位" + (progress == .running ? "，先停下现在这位" : ""))
                    }
                }
            }.scaledFont(.callout).fixedSize()
        }
    }
}

/// Rewrite or remove the items of a waiting 补充 before it goes out.
struct FollowupEditor: View {
    let store: AppStore
    let role: Role
    let bundle: Run
    @Environment(\.dismiss) private var dismiss
    @State private var texts: [UUID: String] = [:]

    var body: some View {
        let items = bundle.assignment.followups ?? []
        VStack(alignment: .leading, spacing: 10) {
            Text("待发给 \(role.title) 的补充").scaledFont(.headline)
            Text("当前任务结束后合成一条发出，前后不一致时以后面的为准。清空一条即删除。").scaledFont(.caption).foregroundStyle(Palette.fine)
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                HStack(alignment: .top, spacing: 6) {
                    Text("\(index + 1).").foregroundStyle(Palette.fine)
                    TextField("补充内容", text: Binding(get: { texts[item.id] ?? item.text }, set: { texts[item.id] = $0 }), axis: .vertical)
                        .lineLimit(1...6).textFieldStyle(.roundedBorder)
                    Button { texts[item.id] = "" } label: { Image(systemName: "xmark.circle") }
                        .buttonStyle(.plain).help("删除这一条")
                }
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("保存") {
                    store.revise(bundle.id, of: role, texts: texts)
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(texts.isEmpty)
            }
        }.padding(14).frame(width: 380)
    }
}

/// 插话并改方向: optional new words; the waiting 补充 goes along.
struct RedirectEditor: View {
    let store: AppStore
    let role: Role
    let run: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    var body: some View {
        let waiting = store.workspace.bundle(of: role)?.assignment.followups?.count ?? 0
        VStack(alignment: .leading, spacing: 10) {
            Text("插话并改方向").scaledFont(.headline)
            Text("先停下 \(role.title) 现在这一轮，已改的文件和会话都保留，然后带着这些话马上重新开始。" + (waiting > 0 ? "已有 \(waiting) 条补充会一起带上。" : ""))
                .scaledFont(.caption).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
            TextField("要改成什么方向", text: $text, axis: .vertical).lineLimit(2...6).textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("叫停并改方向") {
                    store.redirect(run, by: role, text: text)
                    dismiss()
                }.keyboardShortcut(.defaultAction)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && waiting == 0)
            }
        }.padding(14).frame(width: 380)
    }
}

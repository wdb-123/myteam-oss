import SwiftUI
import MyteamCore

/// The request is already visible above a normal dispatch. Keep the original
/// assignment available without repeating it or drawing a second message card.
struct AssignmentLine: View {
    let store: DemoStore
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

    static func active(_ event: GroupEvent, index: Int, task: Assignment, store: DemoStore) -> Bool {
        guard let runs = event.runs, runs.indices.contains(index) else { return false }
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
                        Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption2)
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
        }.font(.callout).foregroundStyle(Palette.fine)
    }
}

/// Stop, take back or hand over one task, right where it was assigned.
struct TaskControls: View {
    let store: DemoStore
    let event: GroupEvent
    let index: Int
    let task: Assignment
    /// The newest assignment can still be handed over after it ended.
    let latest: Bool

    var body: some View {
        let run = event.runs.flatMap { $0.indices.contains(index) ? $0[index] : nil }
        let progress = run.flatMap { store.workspace.progress(of: $0, by: task.role) }
        let stopping = run.map(store.stopping.contains) ?? false
        let movable = store.live && event.automatic != true && task.branch == nil
        if progress != nil || latest && movable {
            HStack(spacing: 8) {
                if stopping {
                    ProgressView().controlSize(.small)
                    Text("正在停止…").foregroundStyle(Palette.fine)
                } else {
                    if let progress, let run {
                        let held = progress == .queued || store.waiting.contains(task.role)
                        Text(held ? "排队中" : "运行中").foregroundStyle(held ? Palette.fine : Palette.blue)
                        Button { store.stop(run, by: task.role) } label: {
                            Label(progress == .queued ? "撤回" : "停止", systemImage: progress == .queued ? "arrow.uturn.backward" : "stop.fill")
                        }.buttonStyle(.plain).controlSize(.small)
                            .help(progress == .queued ? "还没开始，直接取消" : "只停这一条，\(task.role.title) 排队中的其他任务照常继续")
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
            }.font(.callout).fixedSize()
        }
    }
}

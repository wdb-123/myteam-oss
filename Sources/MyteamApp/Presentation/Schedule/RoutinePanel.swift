import SwiftUI
import MyteamCore

/// What can be done to one scheduled task. Shared by the employee card and the editor.
struct RoutineActionsMenu: View {
    let store: AppStore
    let item: Routine
    @Binding var editing: Routine?
    @State private var removing = false

    var body: some View {
        Menu {
            Button("现在做一次") { store.perform(item) }.disabled(item.run != nil || item.paused)
            if item.run != nil { Button("停掉这一次") { store.controlRoutines([item.id], .stopOnce) } }
            if let day = item.savedDay { Button("打开最近的结果") { store.openBoard(.result(.routine(item.id, day))) } }
            if item.file != nil { Button("打开以前存的文件") { store.openReport(item.folder) } }
            Divider()
            Button("修改…") { editing = item }
            Button(item.paused ? "继续" : "暂停") { store.toggleRoutine(item.id) }
            Button("删除…", role: .destructive) { removing = true }
        } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("暂停、删除或停掉这一次").accessibilityLabel("定时任务操作：\(item.title)")
            .confirmationDialog("删除「\(item.title)」？以前的结果不受影响。", isPresented: $removing) {
                Button("删除", role: .destructive) { store.removeRoutine(item.id) }
            }
    }
}

struct RoutineSummary: View {
    let store: AppStore
    let role: Role
    @Binding var editing: Routine?

    private var items: [Routine] { store.routines.filter { $0.member == role.id } }

    var body: some View {
        if items.isEmpty {
            Label("没有定时任务", systemImage: "clock").scaledFont(.caption).foregroundStyle(Palette.fine)
        } else {
            let rows = VStack(alignment: .leading, spacing: 5) {
                ForEach(items) { item in
                    HStack(spacing: 6) {
                        Image(systemName: item.run != nil ? "play.circle" : item.paused ? "pause.circle" : item.problem != nil ? "exclamationmark.circle" : "clock")
                            .foregroundStyle(item.paused ? Palette.fine : item.problem != nil && item.run == nil ? alertOrange : Palette.blue)
                        Button { editing = item } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.title).lineLimit(1)
                                Text("\(item.rhythm) · \(item.timeLabel)" + (item.run != nil ? " · 正在做" : item.paused ? " · 已暂停" : "")).scaledFont(.caption).foregroundStyle(Palette.fine)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).help("修改「\(item.title)」")
                        Spacer()
                        RoutineActionsMenu(store: store, item: item, editing: $editing)
                    }
                }
            }
            if items.count > 3 {
                ScrollView { rows.padding(.trailing, 8) }.frame(height: 116)
            } else {
                rows
            }
        }
    }
}

struct RoutineEditor: View {
    let store: AppStore
    @State var item: Routine
    var fromChat = false
    @State private var error: String?
    @State private var removing = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let known = store.routines.contains { $0.id == item.id }
        let time = Binding(get: { Calendar.current.date(bySettingHour: item.at / 60, minute: item.at % 60, second: 0, of: Date()) ?? Date() },
                           set: { let part = Calendar.current.dateComponents([.hour, .minute], from: $0); item.at = (part.hour ?? 0) * 60 + (part.minute ?? 0) })
        let engine = store.active.first { $0.id == item.member }.flatMap { store.workspace.roles[$0]?.engine }
        VStack(alignment: .leading, spacing: 14) {
            Text(known ? "修改每日任务" : "新的每日任务").scaledFont(.title2.bold())
            TextField("名称，例如：行业财报简报", text: $item.title)
            HStack(spacing: 14) {
                Picker("谁来做", selection: $item.member) {
                    if item.member == nil { Text("请选择").tag(String?.none) }
                    ForEach(store.active) { Text($0.title).tag(Optional($0.id)) }
                }.fixedSize()
                DatePicker("时间", selection: time, displayedComponents: .hourAndMinute).environment(\.locale, Locale(identifier: "en_GB")).fixedSize()
                Picker("时区", selection: Binding(get: { item.zone ?? TimeZone.current.identifier }, set: { item.zone = $0 })) {
                    ForEach(zones, id: \.self) { Text(TimeZone(identifier: $0).map(Routine.zoneName) ?? $0).tag($0) }
                }.labelsHidden().fixedSize().help("按这个时区的日期和时间执行，Mac 切换时区也不变")
            }
            HStack(spacing: 6) {
                Text("哪几天").fontWeight(.semibold)
                Button("每天") { item.days = [] }.buttonStyle(SoftButton(strong: item.days.isEmpty))
                Button("工作日") { item.days = [2, 3, 4, 5, 6] }.buttonStyle(SoftButton(strong: item.days == [2, 3, 4, 5, 6]))
                ForEach([2, 3, 4, 5, 6, 7, 1], id: \.self) { day in
                    Button(["日", "一", "二", "三", "四", "五", "六"][day - 1]) {
                        let next = item.days.contains(day) ? item.days.filter { $0 != day } : (item.days + [day]).sorted()
                        item.days = next.count == 7 ? [] : next
                    }.buttonStyle(SoftButton(strong: item.days.contains(day))).accessibilityLabel("星期\(["日", "一", "二", "三", "四", "五", "六"][day - 1])")
                }
            }
            VStack(alignment: .leading, spacing: 5) {
                Text("每次要做什么").fontWeight(.semibold)
                TextEditor(text: $item.task).scaledFont(.system(size: 13)).frame(height: 190).padding(5)
                    .background(Palette.page, in: RoundedRectangle(cornerRadius: 7)).overlay { RoundedRectangle(cornerRadius: 7).stroke(Palette.rule.opacity(0.5)) }
            }
            Toggle("允许联网查公开资料，保存后每次自动执行，不再逐次问我", isOn: $item.web)
            if item.web, engine == .cursor {
                Text("这位成员用 Cursor，只读时不能联网，所以这个任务改由 Codex 或 Claude Code 执行，用它们的额度。").foregroundStyle(alertOrange).fixedSize(horizontal: false, vertical: true)
            }
            Text("成员执行时只能读，不能改项目文件。结果直接发在对话里，不存文件；没有新内容时只发一行。每次执行会用成员的 AI 额度。到点时要开着 Myteam；当天晚些打开会补做一次。工具失败时自动换其他已登录的工具；仍没做成时，5 分钟后自动再试一次。")
                .foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                if fromChat { Button("不定时，只做这一次") { store.routineAsTask(); dismiss() }.buttonStyle(.link) }
                if known, let saved = store.routines.first(where: { $0.id == item.id }) {
                    if saved.run != nil { Button("停掉这一次") { store.controlRoutines([item.id], .stopOnce) } }
                    Button(saved.paused ? "继续" : "暂停") { store.toggleRoutine(item.id); dismiss() }
                    Button("删除…", role: .destructive) { removing = true }
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") { do { try store.saveRoutine(item); dismiss() } catch { self.error = error.localizedDescription } }.keyboardShortcut(.defaultAction)
            }
        }.textFieldStyle(.roundedBorder).padding(22).frame(width: 640)
            .confirmationDialog("删除「\(item.title)」？以前的结果不受影响。", isPresented: $removing) {
                Button("删除", role: .destructive) { store.removeRoutine(item.id); dismiss() }
            }.foregroundStyle(Palette.ink).background(Palette.paper)
    }

    private var zones: [String] {
        var list = ["Asia/Shanghai", "America/New_York"]
        for id in [TimeZone.current.identifier, item.zone].compactMap({ $0 }) where !list.contains(id) { list.append(id) }
        return list
    }
}

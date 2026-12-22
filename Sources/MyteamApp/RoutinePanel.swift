import SwiftUI
import MyteamCore

/// Daily tasks attached to an employee, shown from the employee card.
struct RoutineList: View {
    let store: DemoStore
    @Binding var editing: Routine?
    @State private var removing: Routine?

    var body: some View {
        ForEach(store.routines) { row($0) }
            .confirmationDialog("删除这个每日任务？已经存好的文件不受影响。", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { item in
                Button("删除", role: .destructive) { store.removeRoutine(item.id) }
            }
    }

    private func row(_ item: Routine) -> some View {
        let who = store.workspace.employees.first { $0.id == item.member }
        let today = item.day == Routine.day(Date())
        let state = item.run != nil ? "正在做" : item.problem.map { problem in "没有做成：\(problem)" + (item.retry.map { " \($0.formatted(date: .omitted, time: .shortened)) 自动再试。" } ?? "") } ?? (item.paused ? "已暂停" : today && item.file != nil ? "今天已完成" : "")
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "clock.arrow.circlepath").font(.system(size: 13)).foregroundStyle(item.paused ? Palette.fine : Palette.blue).frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: item.title).fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
                Text("\(item.rhythm) \(item.time) · \(who?.shortName ?? "没有负责人")").font(.caption).foregroundStyle(Palette.fine)
                if !state.isEmpty {
                    Text(state).font(.caption).foregroundStyle(item.run == nil && item.problem != nil ? alertOrange : Palette.fine).lineLimit(2).help(state)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            Menu {
                Button("现在做一次") { store.perform(item) }.disabled(item.run != nil)
                if let day = item.savedDay { Button("打开最近的结果") { store.openBoard(.result(.routine(item.id, day))) } }
                Button("打开文件夹") { store.openReport(item.folder) }
                Divider()
                Button("修改") { editing = item }
                Button(item.paused ? "继续" : "暂停") { store.toggleRoutine(item.id) }
                Button("删除", role: .destructive) { removing = item }
            } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("每日任务操作：\(item.title)")
        }.padding(.vertical, 4)
    }
}

struct RoutineSummary: View {
    let store: DemoStore
    let role: Role
    @Binding var editing: Routine?

    private var items: [Routine] { store.routines.filter { $0.member == role.id } }

    var body: some View {
        if items.isEmpty {
            Label("没有定时任务", systemImage: "clock").font(.caption).foregroundStyle(Palette.fine)
        } else {
            let rows = VStack(alignment: .leading, spacing: 5) {
                ForEach(items) { item in
                    HStack(spacing: 6) {
                        Image(systemName: item.paused ? "pause.circle" : item.problem != nil ? "exclamationmark.circle" : "clock")
                            .foregroundStyle(item.paused ? Palette.fine : item.problem != nil ? alertOrange : Palette.blue)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.title).lineLimit(1).help(item.title)
                            Text("\(item.rhythm) · \(item.time)").font(.caption).foregroundStyle(Palette.fine)
                        }
                        Spacer()
                        if let day = item.savedDay {
                            Button("查看结果") { store.openBoard(.result(.routine(item.id, day))) }.buttonStyle(.link)
                        }
                        Button { editing = item } label: {
                            Label("管理定时任务", systemImage: "pencil").labelStyle(.iconOnly)
                        }.buttonStyle(.borderless).help("管理定时任务")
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
    let store: DemoStore
    @State var item: Routine
    var fromChat = false
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let known = store.routines.contains { $0.id == item.id }
        let time = Binding(get: { Calendar.current.date(bySettingHour: item.at / 60, minute: item.at % 60, second: 0, of: Date()) ?? Date() },
                           set: { let part = Calendar.current.dateComponents([.hour, .minute], from: $0); item.at = (part.hour ?? 0) * 60 + (part.minute ?? 0) })
        let engine = store.active.first { $0.id == item.member }.flatMap { store.workspace.roles[$0]?.engine }
        VStack(alignment: .leading, spacing: 14) {
            Text(known ? "修改每日任务" : "新的每日任务").font(.title2.bold())
            TextField("名称，例如：行业财报简报", text: Binding(get: { item.title }, set: { if item.folder.isEmpty || item.folder == Routine.shelf(item.title) { item.folder = $0.isEmpty ? "" : Routine.shelf($0) }; item.title = $0 }))
            HStack(spacing: 14) {
                Picker("谁来做", selection: $item.member) {
                    if item.member == nil { Text("请选择").tag(String?.none) }
                    ForEach(store.active) { Text($0.title).tag(Optional($0.id)) }
                }.fixedSize()
                DatePicker("时间", selection: time, displayedComponents: .hourAndMinute).environment(\.locale, Locale(identifier: "en_GB")).fixedSize()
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
                TextEditor(text: $item.task).font(.system(size: 13)).frame(height: 190).padding(5)
                    .background(Palette.page, in: RoundedRectangle(cornerRadius: 7)).overlay { RoundedRectangle(cornerRadius: 7).stroke(Palette.rule.opacity(0.5)) }
            }
            HStack(spacing: 8) {
                Text("结果存到").fontWeight(.semibold)
                Text(item.folder.isEmpty ? "还没有选择" : (item.folder as NSString).abbreviatingWithTildeInPath)
                    .foregroundStyle(item.folder.isEmpty ? Palette.fine : Palette.ink).lineLimit(1).truncationMode(.middle).help(item.folder)
                Spacer()
                Button("选择文件夹…", action: choose)
            }
            Toggle("允许联网查公开资料，保存后每次自动执行，不再逐次问我", isOn: $item.web)
            if item.web, engine == .cursor {
                Text("这位成员用 Cursor，只读时不能联网，所以这个任务改由 Codex 或 Claude Code 执行，用它们的额度。").foregroundStyle(alertOrange).fixedSize(horizontal: false, vertical: true)
            }
            Text("成员执行时只能读，不能改项目文件，结果由 Myteam 存成文件。每次执行会用成员的 AI 额度。到点时要开着 Myteam；当天晚些打开会补做一次。没做成时隔 10 分钟、30 分钟各自动再试一次。")
                .foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                if fromChat { Button("不定时，只做这一次") { store.routineAsTask(); dismiss() }.buttonStyle(.link) }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") { do { try store.saveRoutine(item); dismiss() } catch { self.error = error.localizedDescription } }.keyboardShortcut(.defaultAction)
            }
        }.textFieldStyle(.roundedBorder).padding(22).frame(width: 600).foregroundStyle(Palette.ink).background(Palette.paper)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.message = "选择存放结果的文件夹，也可以新建一个。"
        panel.directoryURL = item.folder.isEmpty ? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first : URL(fileURLWithPath: item.folder)
        if panel.runModal() == .OK, let url = panel.url { item.folder = url.path }
    }
}

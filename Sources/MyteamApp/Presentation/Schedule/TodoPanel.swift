import SwiftUI
import MyteamCore

/// The user's own list. Nothing here starts work until the user sends it to the chat.
struct TodoPanel: View {
    let store: AppStore
    var scheduleDate: Date? = nil
    var draft: Binding<String>? = nil
    let compose: (String) -> Void
    @State private var localDraft = ""
    private var entry: Binding<String> { draft ?? $localDraft }
    @State private var editing: UUID?
    @State private var wording = ""
    @State private var showingDone = false
    @State private var showAll = false
    @FocusState private var rewording: Bool

    private var calendar: Calendar { Calendar.current }
    private var day: Date { scheduleDate ?? calendar.startOfDay(for: Date()) }
    private var selectedOpen: [Todo] { store.todos.filter { $0.done == nil && $0.isDue(on: day, calendar: calendar) }.sorted(by: Todo.earlier) }
    private var selectedDone: [Todo] { store.todos.filter { $0.done != nil && $0.isDue(on: day, calendar: calendar) }.sorted { $0.done! > $1.done! } }
    private var unscheduled: [Todo] { store.todos.filter { $0.due == nil && $0.done == nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                TextField(scheduleDate == nil ? "记一件要做的事，回车添加" : "添加到 \(day.formatted(.dateTime.month(.defaultDigits).day()))", text: entry)
                    .textFieldStyle(.roundedBorder).onSubmit(add)
                Button(action: add) { Image(systemName: "plus") }.accessibilityLabel("添加待办")
                    .disabled(entry.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if scheduleDate != nil {
                    Button(showAll ? "当天" : "全部 \(store.todos.count { $0.done == nil })") { showAll.toggle() }
                        .buttonStyle(.link).fixedSize()
                }
            }
            if scheduleDate != nil, !showAll { dayList } else { listView }
        }
        .onChange(of: scheduleDate) { showAll = false }
    }

    private var dayList: some View { rows(open: selectedOpen, done: selectedDone, all: false) }

    private var listView: some View {
        let open = store.todos.filter { $0.done == nil && $0.due != nil }.sorted(by: Todo.earlier)
        let done = store.todos.filter { $0.done != nil }.sorted { $0.done! > $1.done! }
        return rows(open: open, done: done, all: true)
    }

    private func rows(open: [Todo], done: [Todo], all: Bool) -> some View {
        let undated = all ? unscheduled : []
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                if open.isEmpty && undated.isEmpty && done.isEmpty {
                    Text(all ? "还没有待办" : "这天还没有待办").foregroundStyle(Palette.fine).padding(.vertical, 6)
                }
                ForEach(open) { row($0, showDate: all) }
                if !undated.isEmpty {
                    Text("未安排日期").scaledFont(.caption.weight(.semibold)).foregroundStyle(Palette.fine).padding(.top, 3)
                    ForEach(undated) { row($0) }
                }
                if !done.isEmpty {
                    HStack {
                        Button { showingDone.toggle() } label: {
                            Label("已完成 \(done.count)", systemImage: showingDone ? "chevron.down" : "chevron.right").contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        Spacer()
                        if all && showingDone { Button("清空已完成") { change { $0.removeAll { $0.done != nil } } }.buttonStyle(.link) }
                    }.foregroundStyle(Palette.fine).padding(.top, 8)
                    if showingDone { ForEach(done) { row($0, showDate: all) } }
                }
            }
        }
    }

    private func row(_ item: Todo, showDate: Bool = false) -> some View {
        let finished = item.done != nil
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Button { update(item) { $0.done = finished ? nil : Date() } } label: {
                Image(systemName: finished ? "checkmark.circle.fill" : "circle").scaledFont(.system(size: 15))
                    .foregroundStyle(finished ? moneyGreen : Palette.fine).contentShape(Rectangle())
            }.buttonStyle(.plain).help(finished ? "改回未完成" : "标为完成").accessibilityLabel("\(finished ? "改回未完成" : "标为完成")：\(item.text)")
            if editing == item.id {
                TextField("待办内容", text: $wording).textFieldStyle(.roundedBorder).focused($rewording)
                    .onSubmit { reword(item) }.onExitCommand { editing = nil }
            } else {
                Text(verbatim: (item.minute == nil ? "" : item.timeLabel + "  ") + item.text).strikethrough(finished).foregroundStyle(finished ? Palette.fine : Palette.ink)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                if showDate, let due = item.due { Text(due.formatted(.dateTime.month().day())).scaledFont(.caption).foregroundStyle(Palette.blue) }
                Menu {
                    if let file = item.file { Button("打开关联文件") { store.openReport(file) } }
                    if item.personalKind != nil {
                        Button("查看日程和准备材料") { store.openBoard(.preparation(item.id)) }
                    }
                    if !finished {
                        Button("放进群聊派活") { compose(item.text) }
                        Button("修改") { wording = item.text; editing = item.id; rewording = true }
                    }
                    if let scheduleDate, !calendar.isDateInToday(scheduleDate), !item.isDue(on: scheduleDate) {
                        Button("安排到所选日期") { update(item) { $0.due = scheduleDate } }
                    }
                    Button("安排到今天") { update(item) { $0.due = calendar.startOfDay(for: Date()) } }
                    Button("安排到明天") { update(item) { $0.due = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: Date())) } }
                    if item.due != nil { Button("取消日期") { update(item) { $0.due = nil } } }
                    Divider()
                    Button("删除", role: .destructive) { change { $0.removeAll { $0.id == item.id } } }
                } label: { Image(systemName: item.file == nil ? "ellipsis" : "paperclip") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("待办操作：\(item.text)")
            }
        }.padding(.vertical, 4)
    }

    private func add() {
        let text = entry.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty, change({ $0.append(Todo(text, due: day)) }) { entry.wrappedValue = "" }
    }

    private func reword(_ item: Todo) {
        let text = wording.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty || update(item, { $0.text = text }) { editing = nil }
    }

    @discardableResult private func update(_ item: Todo, _ edit: (inout Todo) -> Void) -> Bool {
        change { list in
            guard let i = list.firstIndex(where: { $0.id == item.id }) else { return }
            edit(&list[i])
            if list[i].text != item.text || list[i].due != item.due {
                list[i].preparation?.failure = "日程已调整，请重新准备。"
            }
        }
    }

    @discardableResult private func change(_ edit: (inout [Todo]) -> Void) -> Bool {
        do {
            try store.updateBusiness { var list = $0.todos ?? []; edit(&list); $0.todos = list }
            return true
        } catch {
            store.warning = error.localizedDescription
            return false
        }
    }
}

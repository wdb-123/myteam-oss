import MyteamNavigation
import SwiftUI
import MyteamCore

struct ScheduleCenter: View {
    let store: AppStore
    let compose: (String) -> Void

    private enum Tab { case agenda, personal }
    @State private var tab = Tab.agenda
    @State private var selectedDay: Date?
    @State private var today = Calendar.current.startOfDay(for: Date())
    @State private var calendarOpen = false
    @State private var calendarMonth = Date()
    @State private var showHistory = false
    private var notificationsOpen: Bool {
        get { store.classicRails.notificationsOpen }
        nonmutating set { store.classicRails.notificationsOpen = newValue }
    }
    @State private var todoDraft = ""

    private var calendar: Calendar { Calendar.current }
    private var day: Date { selectedDay ?? today }

    var body: some View {
        let agenda = DailyAgenda(day: day, business: store.business, workspace: store.workspace, now: today)
        let list = store.scheduleRows(agenda, day: day)
        let personal = agenda.todos.filter { $0.personalKind != nil }
        let brief = selectedDay == nil ? agenda.brief(day: day, workspace: store.workspace) : []
        let notices = store.railEvents.count
        let hasPanel = notices > 0 || store.focus != nil
        VStack(spacing: 8) {
            VStack(spacing: 0) {
                HStack(spacing: 5) {
                    Button {
                        calendarMonth = day
                        calendarOpen = true
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "calendar")
                            Text(day.formatted(.dateTime.locale(Locale(identifier: "zh_CN")).month().day().weekday()))
                                .fontWeight(.semibold).lineLimit(1)
                            Image(systemName: "chevron.down").scaledFont(.caption2)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).help("打开月历").accessibilityIdentifier("schedule-period")
                        .popover(isPresented: $calendarOpen) { calendarGrid.padding(12).frame(width: 282).background(Palette.page) }
                    Spacer(minLength: 0)
                    if selectedDay != nil {
                        Button("今天") { select(today) }.buttonStyle(.plain).scaledFont(.caption).help("回到今天")
                    }
                    arrow(-1, month: false)
                    arrow(1, month: false)
                }
                .padding(.leading, 24)
                .padding(.horizontal, 10).frame(height: 38).background(Palette.tan.opacity(0.55))
                Divider()
                VStack(spacing: 8) {
                    HStack(spacing: 16) {
                        sectionTab(.agenda, selectedDay == nil ? "今日安排" : "当日安排", list.active.count + personal.count)
                        sectionTab(.personal, "个人待办", agenda.todos.count)
                        Spacer(minLength: 0)
                    }.accessibilityIdentifier("schedule-tabs")
                    if tab == .agenda {
                        agendaList(list, personal: personal, brief: brief)
                            .frame(height: min(list.height(expanded: showHistory, personal: personal.count) + TodayBrief.height(brief),
                                               notificationsOpen && hasPanel ? 206 : 320))
                    } else {
                        TodoPanel(store: store, scheduleDate: day, draft: $todoDraft, compose: compose)
                            .disabled(!store.onDesk)
                            .frame(minHeight: 100, maxHeight: notificationsOpen && hasPanel ? 225 : .infinity)
                    }
                }.padding(10)
            }.clipShape(CutFrame()).RPGFrame()
            notifications(count: notices, hasPanel: hasPanel)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .accessibilityIdentifier("schedule-center")
        .onChange(of: store.agendaTarget, initial: true) { _, target in
            guard let target else { return }
            select(target)
            tab = .agenda
            store.agendaTarget = nil
        }
        .onChange(of: day) { showHistory = false }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            today = calendar.startOfDay(for: Date())
            if let selectedDay, calendar.isDateInToday(selectedDay) { self.selectedDay = nil }
        }
    }

    private func sectionTab(_ value: Tab, _ title: String, _ count: Int) -> some View {
        Button { tab = value } label: {
            HStack(spacing: 4) {
                Text(title).fontWeight(tab == value ? .semibold : .regular)
                if count > 0 { Text("\(count)").scaledFont(.caption.monospacedDigit()) }
            }.foregroundStyle(tab == value ? Palette.ink : Palette.fine)
                .padding(.vertical, 5).contentShape(Rectangle())
                .overlay(alignment: .bottom) {
                    if tab == value { Capsule().fill(Palette.ink).frame(height: 2) }
                }
        }.buttonStyle(.plain).accessibilityAddTraits(tab == value ? .isSelected : [])
    }

    private func arrow(_ delta: Int, month: Bool) -> some View {
        Button {
            if month {
                if let date = calendar.date(byAdding: .month, value: delta, to: calendarMonth) { calendarMonth = date }
            } else if let date = calendar.date(byAdding: .day, value: delta, to: day) { select(date) }
        } label: {
            Image(systemName: delta < 0 ? "chevron.left" : "chevron.right")
                .scaledFont(.caption).frame(width: 22, height: 24).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(month ? (delta < 0 ? "上个月" : "下个月") : (delta < 0 ? "前一天" : "后一天"))
    }

    private var calendarGrid: some View {
        let period = SchedulePeriod(day: calendarMonth, month: true, calendar: calendar)
        let first = period.first
        let leading = period.leading
        let count = period.count
        let weekdays = ["日", "一", "二", "三", "四", "五", "六"]
        let dueDays = Set(store.todos.compactMap { todo -> Date? in
            guard todo.done == nil, let due = todo.due else { return nil }
            return calendar.startOfDay(for: due)
        })
        return VStack(spacing: 6) {
            HStack {
                arrow(-1, month: true)
                Spacer()
                Text(verbatim: "\(calendar.component(.year, from: calendarMonth)) 年 \(calendar.component(.month, from: calendarMonth)) 月")
                    .fontWeight(.semibold)
                Spacer()
                Button("今天") { select(today) }.buttonStyle(.plain).scaledFont(.caption)
                arrow(1, month: true)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 3) {
                ForEach(0..<7, id: \.self) { index in
                    Text(weekdays[(index + calendar.firstWeekday - 1) % 7]).scaledFont(.caption).foregroundStyle(Palette.fine)
                }
                ForEach(0..<(leading + count), id: \.self) { index in
                    if index < leading {
                        Color.clear.frame(height: 27)
                    } else if let date = calendar.date(byAdding: .day, value: index - leading, to: first) {
                        dayButton(date, hasTodo: dueDays.contains(date))
                    }
                }
            }
        }
    }

    private func dayButton(_ date: Date, hasTodo: Bool) -> some View {
        let selected = calendar.isDate(date, inSameDayAs: day)
        return Button { select(date) } label: {
            VStack(spacing: 1) {
                Text(String(calendar.component(.day, from: date))).scaledFont(.caption)
                Circle().fill(selected ? Color.white : Palette.blue).frame(width: 4, height: 4).opacity(hasTodo ? 1 : 0)
            }.frame(maxWidth: .infinity).frame(height: 27)
                .background(selected ? Palette.blue : .clear, in: RoundedRectangle(cornerRadius: 5))
                .foregroundStyle(selected ? .white : Palette.ink)
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityLabel(date.formatted(date: .abbreviated, time: .omitted) + (hasTodo ? "，有待办" : ""))
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func select(_ date: Date) {
        calendarOpen = false
        selectedDay = calendar.isDate(date, inSameDayAs: today) ? nil : calendar.startOfDay(for: date)
    }

    private func agendaList(_ list: ScheduleRows, personal: [Todo], brief: [BriefLine]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if !brief.isEmpty { TodayBrief(lines: brief) { store.openBoard(.result(.routine($0.id, day))) } }
                if list.active.isEmpty && list.history.isEmpty && personal.isEmpty {
                    Text("暂无安排")
                        .foregroundStyle(Palette.fine).scaledFont(.callout).frame(height: 30)
                }
                ForEach(personal) { item in
                    Button { store.openBoard(.preparation(item.id)) } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "lock").foregroundStyle(Palette.fine).frame(width: 15)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: item.text).lineLimit(1)
                                Text("\(item.timeLabel) · \(item.personalKind?.rawValue ?? "待办") · \(store.preparationStatus(item))")
                                    .scaledFont(.caption).foregroundStyle(Palette.fine).lineLimit(1)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "chevron.right").scaledFont(.caption2).foregroundStyle(Palette.fine)
                        }.frame(height: 46).contentShape(Rectangle())
                    }.buttonStyle(.plain).help(item.text + " · 查看日程与准备材料")
                }
                ForEach(list.active) { taskRow($0) }
                if !list.history.isEmpty {
                    Button { showHistory.toggle() } label: {
                        HStack(spacing: 6) {
                            Image(systemName: showHistory ? "chevron.down" : "chevron.right").scaledFont(.caption2)
                            Text("已结束 · \(list.history.count)")
                            Spacer()
                            if !showHistory { Text("查看记录").scaledFont(.caption) }
                        }.frame(height: 30).contentShape(Rectangle())
                    }.buttonStyle(.plain).scaledFont(.callout).foregroundStyle(Palette.fine)
                        .accessibilityIdentifier("schedule-history")
                    if showHistory { ForEach(list.history) { taskRow($0) } }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.scrollBounceBehavior(.basedOnSize).id(day)
    }

    private func taskRow(_ row: ScheduleRows.Row) -> some View {
        Button { store.openBoard(.result(row.item)) } label: {
            HStack(spacing: 8) {
                Image(systemName: row.icon).foregroundStyle(Palette.fine).frame(width: 15)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: row.title).lineLimit(1)
                    Text("\(row.subtitle) · \(row.action.status)").scaledFont(.caption).foregroundStyle(Palette.fine).lineLimit(1)
                }.frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").scaledFont(.caption2).foregroundStyle(Palette.fine)
            }.frame(height: 46).contentShape(Rectangle())
        }.buttonStyle(.plain).help(row.title + " · " + row.action.label)
            .accessibilityHint(row.action.label).accessibilityIdentifier("schedule-task-\(row.item.id)")
    }

    private func notifications(count: Int, hasPanel: Bool) -> some View {
        VStack(spacing: 0) {
            Button { notificationsOpen.toggle() } label: {
                HStack(spacing: 6) {
                    Label(count == 0 && hasPanel ? "今日建议" : "待处理", systemImage: count == 0 && hasPanel ? "lightbulb" : "bell").fontWeight(.semibold)
                    if count > 0 { Text("\(count)").foregroundStyle(Palette.fine) }
                    else if !hasPanel { Text("没有其他待处理的事").foregroundStyle(Palette.fine).scaledFont(.caption) }
                    Spacer()
                    if hasPanel { Image(systemName: notificationsOpen ? "chevron.up" : "chevron.down") }
                }.padding(.horizontal, 12).frame(height: 38).background(Palette.tan.opacity(0.55)).contentShape(Rectangle())
            }.buttonStyle(.plain)
                .disabled(!hasPanel)
                .accessibilityLabel(!hasPanel ? "没有其他待处理的事" : notificationsOpen ? "收起待处理" : "展开待处理")
                .accessibilityIdentifier("toggle-notifications")
            if notificationsOpen && hasPanel {
                Divider()
                Scope { AttentionPanel(store: store, compose: compose) }.padding(10).frame(minHeight: 105, maxHeight: 324, alignment: .top)
            }
        }.clipShape(CutFrame()).RPGFrame()
    }
}

struct SchedulePeriod {
    let first: Date
    let leading: Int
    let count: Int

    init(day: Date, month: Bool, calendar: Calendar) {
        first = calendar.dateInterval(of: month ? .month : .weekOfYear, for: day)?.start ?? day
        leading = month ? (calendar.component(.weekday, from: first) - calendar.firstWeekday + 7) % 7 : 0
        count = month ? calendar.range(of: .day, in: .month, for: day)?.count ?? 0 : 7
    }
}

struct ScheduleRows {
    struct Row: Identifiable {
        let title: String
        let subtitle: String
        let icon: String
        let item: ScheduleDetail
        let action: AgendaAction
        var id: UUID { item.id }
    }
    private(set) var active: [Row] = []
    private(set) var history: [Row] = []

    mutating func add(_ row: Row) {
        switch row.action.section {
        case .active: active.append(row)
        case .history: history.append(row)
        case .notifications: break // Already actionable in the notification pager.
        }
    }

    func height(expanded: Bool, personal: Int = 0) -> CGFloat {
        let visible = active.count + personal + (expanded ? history.count : 0)
        return max(30, CGFloat(visible) * 46 + (history.isEmpty ? 0 : 30))
    }
}

struct AgendaAction {
    enum Section { case active, history, notifications }
    let section: Section
    let status: String
    let label: String
    var notification: String?
}

extension AppStore {
    /// What the chat cannot show: failures, projects, memories, and questions whose reply is gone.
    var railEvents: [AttentionEvent] {
        attentionEvents.filter { if case .question(let item, _) = $0 { workspace.asking(item) == nil } else { true } }
    }

    /// A question opens under the reply that asked it. Everything else opens in the right rail.
    func revealNotification(_ target: String?) {
        if case .question(let item, _)? = attentionEvents.first(where: { $0.id == target }), let event = workspace.asking(item) {
            if groupFilter != nil || activeBranch != nil || !onDesk {
                openChat(workspace.employees.first { $0.id == item.employeeID })
            }
            unreadTarget = event.id
            classicRails.askTarget = item.id
            return
        }
        returnToChat()
        classicRails.focused = false
        classicRails.rightCollapsed = false
        classicRails.notificationsOpen = true
        classicRails.notificationID = target
    }

    func questionTarget(_ id: UUID) -> String? {
        attentionEvents.first { if case .question(let item, _) = $0 { item.id == id } else { false } }?.id
    }

    func scheduleRows(_ agenda: DailyAgenda, day: Date) -> ScheduleRows {
        var rows = ScheduleRows()
        for routine in agenda.routines {
            let owner = workspace.employees.first { $0.id == routine.member }
            let action = agendaAction(for: agenda.latestAttempts[routine.id], routine: routine, day: day, agenda: agenda)
            rows.add(.init(title: routine.title, subtitle: "\(routine.timeLabel) · \(owner?.title ?? "未指定员工")",
                           icon: "clock", item: .routine(routine.id, day), action: action))
        }
        for task in agenda.tasks {
            let action = agendaAction(for: task, routine: nil, day: day, agenda: agenda)
            rows.add(.init(title: task.assignment.instruction, subtitle: task.assignment.role.title,
                           icon: "person.crop.circle", item: .assigned(task, day), action: action))
        }
        return rows
    }

    func agendaAction(for task: DailyAgenda.Task?, routine: Routine?, day: Date, agenda: DailyAgenda) -> AgendaAction {
        if let task, let id = agenda.pendingDecisions[task.id],
           let target = questionTarget(id) {
            return AgendaAction(section: .notifications, status: "待决定", label: "去决定", notification: target)
        }
        if let task, task.record == nil, workspace.progress(of: task.id, by: task.assignment.role) != nil {
            return AgendaAction(section: .active, status: scheduleStatus(task.id, role: task.assignment.role, record: nil), label: "看进度")
        }
        if let routine, routine.day == Routine.day(day), let problem = routine.problem {
            if routine.retry != nil { return AgendaAction(section: .active, status: "等待自动重试", label: "看原因") }
            let status = "未完成：" + (routine.cause ?? StopCause.classify(problem)).what
            if let notice = routineNotices.first(where: { $0.routine == routine.id && $0.problem == problem }) {
                return AgendaAction(section: .notifications, status: status, label: "去处理", notification: AttentionEvent.failure(notice).id)
            }
            return AgendaAction(section: .history, status: status, label: "看原因")
        }
        if let task {
            return task.record?.outcome == .completed ? AgendaAction(section: .history, status: "已完成", label: "看结果")
                : AgendaAction(section: .history, status: task.record?.reason.map { "未完成：\($0.what)" } ?? "已停止", label: "看原因")
        }
        if routine?.reportFile(on: day) != nil { return AgendaAction(section: .history, status: "已完成", label: "看结果") }
        let past = Calendar.current.compare(day, to: Date(), toGranularity: .day) == .orderedAscending
        return AgendaAction(section: past ? .history : .active, status: past ? "无记录" : "已安排", label: "看安排")
    }
}

/// 今日简报: every daily task of today on one line each, with its state. A line opens the result.
struct TodayBrief: View {
    let lines: [BriefLine]
    let open: (BriefLine) -> Void
    static let row: CGFloat = 24
    static func height(_ lines: [BriefLine]) -> CGFloat { lines.isEmpty ? 0 : CGFloat(lines.count) * row + 34 }

    var body: some View {
        let done = lines.filter { $0.state == .done }.count
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("今日简报").fontWeight(.semibold)
                Text("\(done)/\(lines.count) 完成").scaledFont(.caption.monospacedDigit()).foregroundStyle(Palette.fine)
                Spacer(minLength: 0)
            }.frame(height: 26)
            ForEach(lines) { line in
                Button { open(line) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: Self.icon(line.state)).foregroundStyle(Self.tint(line.state)).frame(width: 15)
                        Text(verbatim: line.routine.title).lineLimit(1)
                        Spacer(minLength: 6)
                        Text(verbatim: line.label).scaledFont(.caption).foregroundStyle(Self.tint(line.state)).lineLimit(1)
                    }.frame(height: Self.row).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .help(line.routine.title + " · " + line.label + (line.state == .done ? " · 查看结果" : " · 查看详情"))
                    .accessibilityIdentifier("today-brief-\(line.id)")
            }
            Divider().padding(.top, 7)
        }.accessibilityElement(children: .contain).accessibilityIdentifier("today-brief")
    }

    static func icon(_ state: BriefLine.State) -> String {
        switch state {
        case .done: "checkmark.circle.fill"
        case .running: "play.circle"
        case .queued, .starting: "hourglass"
        case .retrying: "arrow.clockwise.circle"
        case .failed: "exclamationmark.triangle.fill"
        case .upcoming: "circle"
        }
    }

    static func tint(_ state: BriefLine.State) -> Color {
        switch state {
        case .done: Palette.fine
        case .running, .queued, .starting, .retrying: Palette.blue
        case .failed: alertOrange
        case .upcoming: Palette.fine
        }
    }
}

import SwiftUI
import MyteamCore

extension LaunchMyteam {
    @MainActor static func verifyRoutine(_ dir: URL) async {
        let home = dir.appendingPathComponent("routine").resolvingSymlinksInPath()
        try! FileManager.default.createDirectory(at: home.appendingPathComponent(".git"), withIntermediateDirectories: true)
        let tool = dir.appendingPathComponent("routine-claude"), log = dir.appendingPathComponent("routine-log")
        let body = #"""
        #!/bin/sh
        P=$(cat); ARGS="$*"; ID=$(uuidgen | tr A-Z a-z)
        while [ $# -gt 0 ]; do [ "$1" = --resume ] && ID=$2; shift; done
        case "$ARGS" in *acceptEdits*|*Edit,Write*) W=write;; *) W=read;; esac
        case "$ARGS" in *WebSearch*) N=web;; *) N=offline;; esac
        case "$P" in *第一份结果*) B=again;; *) B=first;; esac
        echo "$W $N $B" >> "LOG"
        [ -f "HOME/broken" ] && exit 1
        printf '{"type":"result","subtype":"success","is_error":false,"session_id":"%s","result":"第一份结果\\n\\n```myteam-memory\\n进度：已查\\n```"}\n' "$ID"
        """#.replacingOccurrences(of: "LOG", with: log.path).replacingOccurrences(of: "HOME", with: home.path)
        try! body.write(to: tool, atomically: true, encoding: .utf8)
        try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        func seen() -> [String] { ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
        let file = dir.appendingPathComponent("routine.sqlite3"), folder = home.appendingPathComponent("存放/财报")
        let store = DemoStore(storage: file)
        store.locate = { $0 == .claude ? tool : nil }
        store.signedIn = { _ in true }
        store.status = [.claude: "已登录"]
        func settle() async { for _ in 0..<600 where store.running { try? await Task.sleep(for: .milliseconds(50)) } }
        var form = newMember("财务")
        (form.engine, form.directory) = (.claude, home.path)
        form.access = .workspaceWrite
        let role = try! store.saveEmployee(form)
        var item = Routine()
        (item.title, item.task, item.member, item.web, item.at) = ("财报简报", "检查有没有新财报", role.id, true, 0)
        precondition((try? store.saveRoutine(item)) == nil && store.routines.isEmpty, "a folder is required")
        item.folder = folder.path
        try! store.saveRoutine(item)
        store.tick()
        precondition(!store.running && seen().isEmpty, "saving after the hour waits for the next day")
        precondition(store.reportEntries.isEmpty, "empty report index before first run")
        // Retries use the real clock and can cross midnight. Keep the successful
        // occurrence distinct from both today and tomorrow, even on a late-night run.
        let calendar = Calendar.current, next = calendar.date(byAdding: .day, value: 2, to: Date())!
        store.tick(next)
        store.tick(next)
        await settle()
        precondition(seen() == ["read web first"] && store.routines[0].run == nil && store.routines[0].problem == nil, "\(seen()) \(store.routines)")
        let saved = store.routines[0].file!
        precondition(saved.hasPrefix(folder.path) && (try! String(contentsOfFile: saved, encoding: .utf8)) == "第一份结果", "the file holds the answer without the notes")
        precondition(store.todos.isEmpty && store.routineNotices.isEmpty, "successful routine does not create a todo or notice")
        precondition(store.workspace.roles[role]?.thread == nil, "the member's own conversation is untouched")
        store.draft = "保留群聊草稿"
        var monday = Calendar(identifier: .gregorian)
        monday.firstWeekday = 2
        let newYear = monday.date(from: DateComponents(year: 2027, month: 1, day: 1))!
        let week = SchedulePeriod(day: newYear, month: false, calendar: monday)
        let month = SchedulePeriod(day: newYear, month: true, calendar: monday)
        precondition(week.count == 7 && Routine.day(week.first, calendar: monday) == "2026-12-28" &&
                     month.leading == 4 && month.count == 31 && Routine.day(month.first, calendar: monday) == "2027-01-01")
        let rails = store.classicRails
        rails.rightCollapsed = true
        precondition(OutgoingColumn.limit(920) == 660 && OutgoingColumn.limit(600) == 450)
        precondition(OutgoingColumn.limit(320) > 260 && OutgoingColumn.limit(320) < 300)
        let original = rails.centerWidth(1200)
        rails.focused = true
        precondition(rails.centerWidth(1200) == 920 && rails.centerWidth(2400) == 920 && rails.notificationsOpen)
        precondition(rails.centerWidth(800) == 768)
        let widths: [CGFloat] = [1030, 1420, 1780, 2400]
        let focusColumns = widths.map { rails.columns($0) }
        rails.focused = false
        precondition(rails.centerWidth(1200) == original && !rails.leftCollapsed && rails.rightCollapsed)
        rails.toggle(left: true)
        precondition(!rails.focused)
        for (width, focus) in zip(widths, focusColumns) {
            let folded = rails.columns(width)
            precondition(folded.left == ClassicRailState.foldedWidth && folded.right == folded.left)
            precondition(folded.middle == focus.middle && folded.left + folded.gap == focus.left + focus.gap)
            precondition(2 * (folded.left + folded.gap) + folded.middle == width)
        }
        precondition(rails.centerWidth(800) == 724 && rails.columns(800).gap == 10)
        rails.toggle(left: false)
        precondition(rails.centerWidth(1200) == 870 && rails.columns(1200).gap == 10)
        rails.toggle(left: false)
        rails.toggle(left: true)
        precondition(rails.centerWidth(1200) == original && rails.columns(1780).gap == 10)
        store.navigate(to: .projects)
        precondition(!store.onDesk)
        let agenda = DailyAgenda(day: next, business: store.business, workspace: store.workspace)
        let result = store.agendaAction(for: agenda.latestAttempts[item.id], routine: store.routines[0], day: next, agenda: agenda)
        precondition(result.status == "已完成" && result.notification == nil)
        var withPersonal = store.business
        withPersonal.todos = [Todo("只在个人待办中显示", due: next)]
        let combined = DailyAgenda(day: next, business: withPersonal, workspace: store.workspace)
        let rows = store.scheduleRows(combined, day: next)
        precondition(combined.todos.count == 1 && rows.active.isEmpty && rows.history.map(\.id) == [item.id])
        precondition(rows.height(expanded: false) == 30 && rows.height(expanded: true) > 30)
        let upcoming = calendar.date(byAdding: .day, value: 1, to: next)!
        let future = DailyAgenda(day: upcoming, business: withPersonal, workspace: store.workspace)
        precondition(store.scheduleRows(future, day: upcoming).active.map(\.id) == [item.id])
        let quiet = DemoStore()
        quiet.snapshotAgenda()
        let now = Date()
        let done = DailyAgenda(day: now, business: quiet.business, workspace: quiet.workspace)
        let pastRows = quiet.scheduleRows(done, day: now)
        precondition(pastRows.active.isEmpty && pastRows.history.count == 3 && pastRows.height(expanded: false) == 30)
        let reportText = quiet.workspace.taskReply(for: pastRows.history[0].id)!
        precondition(Workspace.ReportEntry.structured(reportText) && reportText.contains("单件合计"))
        quiet.openBoard(.result(pastRows.history[0].item))
        guard case .result(.assigned(let latest, _))? = quiet.fileBoard,
              quiet.workspace.taskReply(for: latest.id)?.contains("单件合计") == true else { fatalError("full report from history") }
        store.openBoard(.result(.routine(item.id, next)))
        guard case .result(.routine(item.id, next))? = store.fileBoard else { fatalError("schedule result navigation") }
        let entry = store.reportEntries.first!
        precondition(store.reportEntries.first?.id == entry.id && !entry.isReport)
        store.openBoard(.run(entry.id))
        guard case .result(.assigned(let task, _))? = store.fileBoard, task.id == entry.id else { fatalError("chat result navigation") }
        store.returnToChat()
        precondition(store.onDesk && store.fileBoard == nil && store.draft == "保留群聊草稿" && store.classicRails.rightCollapsed)
        store.tick(next)
        precondition(!store.running, "once a day")
        FileManager.default.createFile(atPath: home.appendingPathComponent("broken").path, contents: nil)
        store.tick(calendar.date(byAdding: .day, value: 1, to: next)!)
        await settle()
        for n in 1...2 {
            let item = store.routines[0]
            precondition(item.problem != nil && item.tries == n && item.retry != nil && store.todos.isEmpty && store.routineNotices.count == 0, "failure \(n) waits for another try: \(item)")
            store.tick(item.retry!.addingTimeInterval(-1))
            precondition(!store.running, "not before its time")
            store.tick(item.retry!)
            precondition(store.running, "tries again by itself")
            await settle()
        }
        precondition(store.routines[0].retry == nil && store.routines[0].problem != nil && store.todos.isEmpty && store.routineNotices.count == 1 && seen().last == "read web again", "\(seen()) \(store.routineNotices)")
        // The fixture advances tick() into the future. Retry deadlines use the real completion clock.
        precondition(store.reportEntries.map(\.id) == [entry.id], "failed retries must not replace a completed report")
        let failureDay = store.routines[0].began!
        precondition(store.routines[0].day == Routine.day(failureDay))
        let failureAgenda = DailyAgenda(day: failureDay, business: store.business, workspace: store.workspace)
        let failure = store.agendaAction(for: failureAgenda.latestAttempts[item.id], routine: store.routines[0], day: failureDay, agenda: failureAgenda)
        precondition(failure.notification == AttentionEvent.failure(store.routineNotices[0]).id, "wrong failure target: \(failure) on \(failureDay)")
        let afterFailure = store.scheduleRows(failureAgenda, day: failureDay)
        precondition(!(afterFailure.active + afterFailure.history).contains { $0.id == item.id })
        print("PASS: compact agenda separates personal todos, active work, history and notifications")
        rails.focused = true
        rails.notificationsOpen = false
        store.revealNotification(failure.notification)
        precondition(!rails.focused && !rails.rightCollapsed && rails.notificationsOpen && rails.notificationID == failure.notification)
        precondition(store.agendaAction(for: agenda.latestAttempts[item.id], routine: store.routines[0], day: next, agenda: agenda).status == "已完成")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        try! FileManager.default.removeItem(at: home.appendingPathComponent("broken"))
        form = newMember("市场")
        (form.engine, form.directory) = (.cursor, home.path)
        let market = try! store.saveEmployee(form)
        store.draft = "每周一早上9点让市场整理行业新闻，存到 \(folder.path)"
        let before = store.workspace.events.count
        store.send()
        precondition(!store.running && store.routineForm?.member == market.id && store.routineForm?.days == [2] && store.routineForm?.at == 540 && store.routines.count == 1, "a sentence only opens the form")
        var asked = store.routineForm!
        asked.folder = folder.path
        try! store.saveRoutine(asked)
        store.routineForm = nil
        precondition(store.routines.count == 2 && store.draft.isEmpty && store.workspace.events.count == before + 2, "the chat records it")
        store.perform(store.routines[1])
        await settle()
        precondition(store.routines[1].problem == nil && seen().count == 1 && seen()[0].hasPrefix("read web"), "a Cursor member still gets web work done: \(store.routines[1]) \(seen())")
        store.draft = "每天9点让市场整理行业新闻"
        store.send()
        store.routineAsTask()
        precondition(store.routineForm == nil && store.routines.count == 2 && (store.running || store.plan != nil), "it can stay a single task")
        store.plan = nil
        await settle()
        await store.waitForSaves()
        let again = DemoStore(storage: file)
        precondition(again.routines == store.routines && again.todos == store.todos && again.routineNotices == store.routineNotices, "daily task lost on restart")
        print("PASS: daily task on time, once a day, read-only with web, filed, reminder, failure shown, restart")
    }
}

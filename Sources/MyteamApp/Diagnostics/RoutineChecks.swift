import SwiftUI
import PDFKit
import MyteamCore
import MyteamResearch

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
        let store = AppStore(storage: file)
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
        precondition(store.routines[0].file == nil && !FileManager.default.fileExists(atPath: folder.path), "the result stays in the chat")
        precondition(store.workspace.events.contains { if case .report(_, let text, _) = $0.kind { text == "第一份结果" } else { false } }, "without the notes")
        // A file saved by an older version still opens, on the Mac and on a phone.
        let saved = folder.appendingPathComponent("旧报告.md").path
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try! Data("第一份结果".utf8).write(to: URL(fileURLWithPath: saved))
        try! store.commit { archive in
            archive.business?.routines?[0].file = saved
            archive.business?.routines?[0].folder = folder.path
        }
        let catalog = try! store.remoteCatalog(query: "财报", after: nil)
        let archived = catalog.items!.first { $0.id.hasPrefix("saved-") }!
        let loadedReport = try! await store.remoteDocument(archived.id, attachment: nil)
        precondition(loadedReport.data == Data("第一份结果".utf8) && archived.avatar == role.index)
        let sample = home.appendingPathComponent("PaperSample.pdf")
        let sampleData = NSView(frame: NSRect(x: 0, y: 0, width: 160, height: 100)).dataWithPDF(inside: NSRect(x: 0, y: 0, width: 160, height: 100))
        try! sampleData.write(to: sample)
        _ = try! store.addPaperFiles([sample.path])
        let library = try! store.remoteCatalog(query: "PaperSample", after: nil, literature: true)
        guard let paperEntry = library.items?.first, paperEntry.id.hasPrefix("paper-") else { fatalError("missing mobile PDF") }
        let downloaded = try! await store.remoteDocument(paperEntry.id, attachment: nil)
        precondition(downloaded.data == sampleData && downloaded.filename == sample.lastPathComponent)
        let one = try! await store.remoteDocument(paperEntry.id, attachment: nil, page: 0)
        precondition(one.paperPages == 1 && PDFDocument(data: one.data)?.pageCount == 1)
        let missingPage = try? await store.remoteDocument(paperEntry.id, attachment: nil, page: 1)
        precondition(missingPage == nil && paperEntry.paperTopic != nil && paperEntry.paperReading == nil)
        let noReading = try? await store.remoteDocument("paper-reading-" + paperEntry.id.dropFirst(6), attachment: nil)
        precondition(noReading == nil, "a paper without 解读 has no reading document")
        try! store.commit { archive in
            if let i = archive.papers?.firstIndex(where: { "paper-" + $0.id.uuidString == paperEntry.id }) { archive.papers?[i].reading = "## 解读\n\n| 方法 | 成功率 |\n|---|---:|\n| A | 31% |" }
        }
        let withReading = try! store.remoteCatalog(query: "PaperSample", after: nil, literature: true).items!.first { $0.id == paperEntry.id }!
        precondition(withReading.paperReading == 42, "catalog marks the 解读 length: \(String(describing: withReading.paperReading))")
        let reading = try! await store.remoteDocument("paper-reading-" + paperEntry.id.dropFirst(6), attachment: nil)
        precondition(String(decoding: reading.data, as: UTF8.self).hasPrefix("## 解读") && reading.filename == nil)
        // A phone's AI 解读 replaces the reading only with a real write-up, and names who wrote it.
        let paperID = UUID(uuidString: String(paperEntry.id.dropFirst(6)))!
        let writer = Role.secretary
        precondition(!store.savePaperReading(paperID, text: "我需要先确认是哪一篇。", by: writer), "a short reply is not a 解读")
        precondition(!store.savePaperReading(UUID(), text: String(repeating: "解", count: 400), by: writer), "an unknown paper is not written")
        let written = "# 解读\n\n## 结论\n" + String(repeating: "方法有效。", count: 80)
        precondition(store.savePaperReading(paperID, text: "  " + written + "\n", by: writer))
        let rewritten = store.papers.first { $0.id == paperID }!
        precondition(rewritten.reading == written && rewritten.employee == writer.title && rewritten.employeeID == writer.id)
        precondition(PaperStudy.reader == [.triage, .guide, .reproduce] && PaperStudy(rawValue: "reading") == .reading)
        // Tap-to-translate on the phone falls back to system translation: empty or overlong text never reaches it.
        let blankParagraph = try? await SystemTranslation.chinese("  \n")
        let longParagraph = try? await SystemTranslation.chinese(String(repeating: "a", count: SystemTranslation.limit + 1))
        precondition(blankParagraph == nil && longParagraph == nil, "system translation refuses empty and overlong paragraphs")
        let testNotes = home.appendingPathComponent("paper-notes.json")
        let reader = PaperSession(), pdfView = PDFView()
        pdfView.document = PDFDocument(url:sample)
        reader.connect(pdfView, notes:testNotes)
        var mark = reader.capture()
        mark.text = "测试批注"
        precondition(reader.save(mark))
        let restored = PaperSession()
        restored.connect(pdfView, notes:testNotes)
        precondition(restored.marks.first?.text == mark.text && restored.save(mark, remove:true) && restored.marks.isEmpty)
        precondition((try? Data(contentsOf:sample)) == sampleData)
        let invalid = try? await store.remoteDocument("paper-" + sample.path, attachment: nil)
        precondition(invalid == nil)
        store.removePaper(store.papers.first { $0.pdf == sample.path }!.id)
        let removed = try? await store.remoteDocument(paperEntry.id, attachment: nil)
        precondition(removed == nil)
        // Whole papers for paper-v3 phones may exceed the 16 MB document limit; everything else may not.
        let big = home.appendingPathComponent("big.pdf")
        precondition(FileManager.default.createFile(atPath: big.path, contents: Data("%PDF-".utf8) + Data(count: RemotePacket.documentLimit)))
        precondition((try? RemoteDocument.read(big, root: home.path)) == nil)
        precondition((try? RemoteDocument.read(big, root: home.path, largePaper: true))?.count == RemotePacket.documentLimit + 5)
        try? FileManager.default.removeItem(at: big)
        let linked = "[原件](\(URL(fileURLWithPath: saved).absoluteString))"
        let originalDocument = try! RemoteDocument.render(linked, root: home.path, attachment: 0)
        precondition(originalDocument.data == loadedReport.data && originalDocument.filename != nil)
        precondition((try? RemoteDocument.render(linked, root: dir.appendingPathComponent("elsewhere").path, attachment: 0)) == nil)
        precondition((try? RemoteDocument.render(linked, root: home.path, attachment: -1)) == nil)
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
        precondition(OutgoingColumn.limit(920) == 552 && OutgoingColumn.limit(600) == 360)
        // A line of only paper links becomes buttons; prose that mentions a link stays text.
        func md(_ s: String) -> AttributedString { try! AttributedString(markdown: s) }
        precondition(PaperLinkLine.code(md("[摘要页](https://arxiv.org/abs/2612.40741) · [PDF](https://arxiv.org/pdf/2612.40741)")) == "2612.40741")
        precondition(PaperLinkLine.code(md("详见 [PDF](https://arxiv.org/pdf/2612.40741)")) == nil)
        precondition(PaperLinkLine.code(md("[A](https://arxiv.org/abs/2612.40741) · [B](https://arxiv.org/abs/2612.40742)")) == nil)
        precondition(PaperLinkLine.code(md("[主页](https://example.com)")) == nil)
        // Phone and reader paper requests fold into a card; ordinary messages with 《》 stay bubbles.
        let phone = PaperRequest.parse("【逆向复现】《R3M-WAM: Memory》\n只出计划，禁止执行。")
        precondition(phone == PaperRequest(kind: "逆向复现", title: "R3M-WAM: Memory", page: nil, question: "只出计划，禁止执行。"))
        precondition(PaperRequest.parse("《A》【速读】这篇值得读吗？")?.question == "这篇值得读吗？")
        precondition(PaperRequest.parse("带读论文《B》第 3 页。\n讲清公式")?.page == 3)
        precondition(PaperRequest.parse("重新解读论文《C》：通读原文，写成中文解读。")?.kind == "重新解读")
        precondition(PaperRequest.parse("帮我看看《三体》这本书") == nil)
        let days = ChatHistory.dayDividers([nil, Date(timeIntervalSince1970: 0), Date(timeIntervalSince1970: 60), Date()])
        precondition(days[0] == nil && days[1] != nil && days[2] == nil && days[3] == "今天")
        precondition(OutgoingColumn.limit(320) > 260 && OutgoingColumn.limit(320) < 300)
        let original = rails.centerWidth(1200)
        rails.focused = true
        precondition(rails.centerWidth(1200) == 920 && rails.centerWidth(2400) == 920 && rails.notificationsOpen)
        precondition(rails.centerWidth(800) == 692)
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
        precondition(rails.centerWidth(800) == 692 && rails.columns(800).gap == 10)
        rails.toggle(left: false)
        precondition(rails.centerWidth(1200) == 854 && rails.columns(1200).gap == 10)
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
        let quiet = AppStore()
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
        // One automatic retry for a transient failure, then a notice.
        for n in 1...Routine.pauses.count {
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
        let asked = store.routineForm!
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
        try! store.commit { archive in
            let pending = archive.projects.submit("测试待决定", to:role)[0]
            archive.projects.finish(pending, summary:"草稿\n```myteam-ask\n问题：需要发出吗？\n选项：是\n选项：否\n```")
        }
        let skip = store.remoteAsks().last!
        let previous = store.workspace.events.count
        try! await store.remoteDismiss(skip.id)
        precondition(store.workspace.events.count == previous && !store.running)
        let again = AppStore(storage: file)
        precondition(!again.remoteAsks().contains { $0.id == skip.id })
        print("PASS: persisted PDF notes, source unchanged, phone dismissal silent across reopen")
        precondition(again.routines == store.routines && again.todos == store.todos && again.routineNotices == store.routineNotices, "daily task lost on restart")
        print("PASS: daily task on time, once a day, read-only with web, chat only, reminder, failure shown, restart")
    }
}

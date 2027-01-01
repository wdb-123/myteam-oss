import SwiftUI
import MyteamCore
import MyteamNavigation
import MyteamDesktop

extension LaunchMyteam {
    @MainActor static func verifyPaste(_ reopened: AppStore) async {
        _ = NSApplication.shared
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let bitmap = NSBitmapImageRep(data:Portrait.pokemonImages[EmployeeAvatar.chikorita]!.tiffRepresentation!)!
        let sample = bitmap.representation(using:.png,properties:[:])!
        precondition(board.setData(sample, forType:.png), "private pasteboard unavailable")
        let editor = MessageView(frame:NSRect(x:0,y:0,width:300,height:52))
        editor.isRichText = false
        editor.importsGraphics = false
        editor.store = reopened
        editor.string = reopened.draft
        editor.pasteboardProvider = { board }
        let window = NSWindow(contentRect:editor.frame, styleMask:.titled, backing:.buffered, defer:false)
        window.contentView = editor
        precondition(window.makeFirstResponder(editor))
        let shortcut = NSEvent.keyEvent(with:.keyDown, location:.zero, modifierFlags:.command,
            timestamp:0, windowNumber:window.windowNumber, context:nil, characters:"v",
            charactersIgnoringModifiers:"v", isARepeat:false, keyCode:9)!
        precondition(window.firstResponder === editor && editor.isEditable && reopened.live, "inactive editor")
        precondition(editor.performKeyEquivalent(with:shortcut), "shortcut not handled")
        precondition(reopened.attachments.count == 1, "missing PNG")
        board.clearContents()
        board.setData(Portrait.pokemonImages[EmployeeAvatar.gengar]!.tiffRepresentation!, forType:.tiff)
        let paste = NSMenuItem(title:"Paste", action:#selector(NSText.paste(_:)), keyEquivalent:"v")
        precondition(editor.validateMenuItem(paste))
        editor.paste(nil)
        precondition(reopened.attachments.count == 2 && editor.string == "@小林 查看项目入口")
        precondition(reopened.draft == editor.string && reopened.plan == nil)
        await reopened.waitForSaves()
        precondition((try? reopened.attachedFile(reopened.attachments[0]))?.imageData == sample)
        board.clearContents()
        board.setString("normal text", forType:.string)
        precondition(!reopened.receive(board))
        reopened.updateFiles([])
    }

    // Use real persisted group events, without launching an employee or touching the live team.
    @MainActor static func sentPhotoFixture(_ dir: URL, direct: Bool) throws -> (AppStore, ChatFile) {
        let url = dir.appendingPathComponent(direct ? "direct.sqlite3" : "routed.sqlite3")
        let db = try TeamDatabase(url:url)
        var archive = try db.load()
        var form = EmployeeForm()
        form.name = "小林"
        form.job = "设计"
        form.directory = dir.path
        let employee = try archive.projects.upsert(form)
        let bitmap = NSBitmapImageRep(data:Portrait.pokemonImages[EmployeeAvatar.chikorita]!.tiffRepresentation!)!
        let bytes = bitmap.representation(using:direct ? .jpeg : .png,properties:[:])!
        let file = try ChatFile(name:direct ? "参考图.jpg" : "参考图.png",data:bytes)
        archive.projectAttachments = [file.ref]
        try db.save(archive,adding:[file])
        let run = archive.projects.submit(direct ? "参考这个" : "@小林 参考这个", attachments:[file.ref],to:direct ? employee : nil)[0]
        // Old messages without a send time must still decode without inventing a date.
        let raw = try JSONEncoder().encode(archive.projects.events[0])
        var legacy = try JSONSerialization.jsonObject(with: raw) as! [String: Any]
        precondition(legacy.removeValue(forKey: "sentAt") != nil)
        let old = try JSONDecoder().decode(GroupEvent.self, from: JSONSerialization.data(withJSONObject: legacy))
        precondition(old.sentAt == nil && old.id == archive.projects.events[0].id)
        archive.projectAttachments = nil
        archive.projects.finish(run,summary:"收到参考图。",thread:UUID())
        try db.save(archive)
        return (AppStore(storage:url), file)
    }

    @MainActor static func verifyCodexQuota(_ store: AppStore) async {
        let balances = store.balances
        balances.preview()
        let cage = balances.reports[.claude]!
        let cursor = balances.reports[.cursor]!
        await balances.load(.cursor, force: false) { cursor }
        precondition(!balances.needsLoad(.cursor, force: false))
        precondition(balances.needsLoad(.cursor, force: false, now: Date().addingTimeInterval(301)))
        balances.recordLogin("已登录", engine: .cursor)
        balances.recordLogin("检测超时", engine: .cursor)
        precondition(balances.reports[.cursor]?.cached == true && balances.confirmed[.cursor] != nil)
        balances.invalidate(.cursor)
        balances.recordLogin("已登录", engine: .claude)
        await balances.load(.claude, force: false) { cage }
        await balances.load(.claude, force: false) { fatalError("reopening must not poll Cage") }
        await balances.load(.claude, force: true) { throw ClientError("offline") }
        precondition(!balances.needsLoad(.claude, force: false))
        precondition(balances.needsLoad(.claude, force: false, now: Date().addingTimeInterval(61)))
        precondition(balances.reports[.claude]?.cached == true && balances.errors[.claude] != nil)
        store.status[.claude] = "未确认"
        balances.recordLogin("未确认", engine: .claude)
        precondition(store.health(.claude) == .previous && !store.health(.claude).usable)
        precondition(balances.reports[.claude]?.observed == cage.observed)
        store.status[.claude] = CageRuntime.State.offlineLabel
        balances.recordLogin(CageRuntime.State.offlineLabel, engine: .claude)
        precondition(store.health(.claude) == .blocked("网络未就绪") && !store.health(.claude).usable)
        await balances.load(.claude, force: false) {
            var local = cage
            local.cached = true
            return local
        }
        precondition(!balances.needsLoad(.claude, force: false) && balances.confirmed[.claude] == nil)
        balances.recordLogin("已登录", engine: .claude)
        precondition(balances.needsLoad(.claude, force: false))
        balances.recordLogin("未登录", engine: .claude)
        precondition(balances.reports[.claude] == nil && balances.confirmed[.claude] == nil)
        store.status[.claude] = nil
        balances.invalidate(.cursor)
        let reading = try! CodexUsage.parse(Data(#"{"rateLimits":{"primary":{"usedPercent":95,"windowDurationMins":10080}}}"#.utf8))
        store.status[.codex] = "已登录"
        await store.refreshCodexQuota { reading }
        precondition(store.health(.codex) == .low("额度只剩 5%"))
        await store.refreshCodexQuota {
            precondition(store.quota != nil)
            throw CodexUsage.ReadFailure.timeout
        }
        precondition(store.quota?.checked == reading.checked && store.codexQuotaError != nil && store.health(.codex) == .ready)
        var attempts = 0
        await store.refreshCodexQuota {
            try await CodexUsage.retryTransient {
                attempts += 1
                if attempts == 1 { throw CodexUsage.ReadFailure.disconnected }
                return reading
            }
        }
        precondition(attempts == 2 && store.codexQuotaError == nil)
        await store.refreshCodexQuota {
            try await CodexUsage.retryTransient {
                attempts += 1
                throw CodexUsage.ReadFailure.server("401 Unauthorized")
            }
        }
        precondition(attempts == 3 && store.quota == nil)
        store.status[.codex] = "未登录"
        await store.refreshCodexQuota { fatalError("signed out") }
        precondition(store.codexQuotaError == nil)
        store.status[.codex] = nil
    }

    @MainActor static func verifyWorkbench() async {
        verifyCage()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Myteam-check-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        await verifyResponsiveRestore()
        await verifyPersistence(in: dir)
        await verifyStudioSession(in: dir)
        await PluginPackageChecks.verify(in: dir)
        await verifySecretary(in: dir)
        let fixture = AppStore(storage: dir.appendingPathComponent("device-fixture.sqlite3"))
        await verifyCodexQuota(fixture)
        let folder = dir.appendingPathComponent("fixture")
        fixture.snapshotDevices(folder)
        let devices = fixture.devices
        let ids = devices.cards.map(\.id)
        let deviceDB = try! TeamDatabase(url: dir.appendingPathComponent("device-fixture.sqlite3"))
        await devices.refreshPreview(deviceDB, project: folder.path)
        precondition(!ids.isEmpty && ids == devices.cards.map(\.id) && !devices.loading)
        precondition(devices.items.contains { devices.shared($0) == 2 })
        print("PASS: device card background load and shared credential counts on sample data")
        for classic in [true, false] {
            fixture.classic = classic
            fixture.draft = "未发送的草稿"
            fixture.classicRails.leftCollapsed = true
            let width = fixture.classicRails.centerWidth(1410)
            for page in [Page.projects, .research, .customers, .books, .studio, .memory, .desktops] {
                fixture.navigate(to: page)
                precondition(!fixture.onDesk && fixture.fileBoard == nil && fixture.classicRails.centerWidth(1410) == width)
                fixture.openBoard()
                precondition(fixture.fileBoard != nil && fixture.classicRails.leftCollapsed && fixture.draft == "未发送的草稿")
                fixture.returnToChat()
                precondition(fixture.onDesk && fixture.classicRails.centerWidth(1410) == width)
            }
            // Every optional page belongs to one plugin. Uninstalling leaves the records and every entry leads to the market.
            let (people, papers) = (fixture.customers, fixture.papers)
            for plugin in PluginCatalog.all {
                let id = plugin.manifest.id
                // Opening the library starts filing papers; a busy plugin refuses to go.
                for _ in 0..<200 where plugin.busy(fixture) != nil { try? await Task.sleep(for: .milliseconds(20)) }
                fixture.navigate(to: plugin.pages[0].page)
                precondition(fixture.uninstallPlugin(id) && !fixture.has(id) && fixture.onDesk, "uninstall \(id)")
                for item in plugin.pages {
                    fixture.returnToChat()
                    item.open(fixture)
                    precondition(fixture.activePage == .plugins && fixture.settings.marketFocus == id, "missing \(item.title)")
                }
                precondition(!fixture.plugins.contains { $0.manifest.id == id } && !fixture.uninstallPlugin(id))
                fixture.installPlugin(id)
                plugin.pages[0].open(fixture)
                precondition(fixture.has(id) && fixture.activePage == plugin.pages[0].page, "reinstall \(id)")
                fixture.returnToChat()
            }
            precondition(fixture.customers == people && fixture.papers == papers, "uninstall keeps records")
            precondition(Set(PluginCatalog.all.flatMap(\.pages).map(\.page)).count == PluginCatalog.all.flatMap(\.pages).count)
            fixture.studioBusy = true
            precondition(!fixture.uninstallPlugin(BusinessPlugin.id) && fixture.has(BusinessPlugin.id) && fixture.warning != nil, "busy plugin stays")
            (fixture.studioBusy, fixture.warning) = (false, nil)
            let project = UUID()
            fixture.openStudio(project: project)
            let studioID = fixture.studio.id
            fixture.openBoard()
            fixture.openStudio()
            precondition(fixture.page == .studio && fixture.fileBoard == nil && fixture.studio.id == studioID)
            fixture.studioBusy = true
            fixture.openStudio(project: UUID())
            precondition(fixture.studio.project == project && fixture.draft == "未发送的草稿")
            fixture.studioBusy = false
            fixture.warning = nil
            fixture.returnToChat()
            precondition(fixture.showingChat && fixture.classic == classic && fixture.draft == "未发送的草稿")
        }
        print("PASS: navigation in both styles preserves draft and returns to chat")
        let file = dir.appendingPathComponent("test.sqlite3")
        let store = AppStore(storage: file)
        precondition(store.live)
        precondition(store.active.isEmpty && store.cached.isEmpty)
        var form = EmployeeForm()
        form.name = "小林"
        form.avatar = EmployeeAvatar.gengar
        precondition(EmployeeAvatar.pokemon.allSatisfy { Portrait.pokemonImages[$0.id]?.isValid == true })
        form.job = "测试工程师"
        form.directory = dir.path
        form.engine = .cursor
        let employee = try! store.saveEmployee(form)
        store.openChat(employee)
        store.draft = "保留对话"
        store.openDesktop(for: employee)
        precondition(store.page == .desktops && store.desktopMember == employee && !store.onDesk)
        store.returnToChat()
        precondition(store.groupFilter == employee && store.draft == "保留对话" && !store.running)
        store.filterGroup(nil)
        print("PASS: desktop navigation preserves the selected employee and draft")
        // `/desktop` opens and closes the remote viewer without touching any real computer.
        let savedFixture = DesktopPanel.fixture
        var linux = DesktopProfile()
        linux.name = "4090 测试"
        linux.host = "192.0.2.9"
        linux.user = "gpu"
        linux.os = .linux
        DesktopPanel.fixture = [linux]
        RemoteDesktopMode.offline = true
        store.draft = "/desktop 4090"
        store.send()
        precondition(store.remoteDesktop?.profile?.id == linux.id && store.draft.isEmpty)
        store.draft = "/desktop"
        store.send()
        precondition(store.remoteDesktop == nil && store.draft.isEmpty)
        RemoteDesktopMode.offline = false
        DesktopPanel.fixture = savedFixture
        print("PASS: /desktop opens a saved computer in the viewer and closes again")
        await verifyDesktopPresentation()
        store.toggleCache(employee)
        precondition(store.active.isEmpty && store.cached == [employee])
        store.toggleCache(employee)
        store.draft = "查看项目入口"
        store.direct(to: employee)
        precondition(store.draft == "@小林 查看项目入口")
        store.direct(to: nil)
        precondition(store.draft == "查看项目入口")
        store.draft = "@小"
        store.direct(to: employee)
        precondition(store.draft == "@小林 ")
        store.draft += "查看项目入口"
        store.status = [.cursor: "未登录"]
        store.send()
        guard let plan = store.plan else { fatalError("no dispatch preview") }
        store.confirm(plan)
        precondition(!store.running && store.workspace.events.isEmpty && store.plan != nil)
        store.plan = nil
        store.switchMode(false)
        store.draft = store.example
        store.send()
        precondition(store.running)
        store.cancel(.xdec)
        try? await Task.sleep(for: .milliseconds(2400))
        precondition(!store.running && store.workspace.roles[.xdec]?.retry != nil)
        precondition(store.workspace.artifacts == Artifact.examples)
        await store.shutdown()
        let restored = AppStore(storage: file)
        precondition(!restored.live && restored.workspace.events.count == 4)
        restored.switchMode(true)
        precondition(restored.active.first?.index == EmployeeAvatar.gengar)
        precondition(restored.draft == "@小林 查看项目入口" && restored.workspace.roles[employee]?.engine == .cursor)
        restored.configure(employee, .codex)
        await restored.waitForSaves()
        let origin = UUID()
        let history = HistoryThread(record: ["id":origin.uuidString, "source":"cli", "cwd":"/sample/other"])!
        let db = try! TeamDatabase(url: file)
        var archive = try! db.load()
        archive.selectedHistory = origin
        try! db.save(archive)
        let linked = AppStore(storage: file)
        linked.threads = [history]
        linked.link(history, to: employee, directoryChoice: .keepProject)
        await linked.waitForSaves()
        precondition(linked.historyDirectory == history.directory && linked.workspace.roles[employee]?.directory == dir.path)
        let reopened = AppStore(storage: file)
        precondition(reopened.workspace.roles[employee]?.linkedSource == origin && reopened.workspace.roles[employee]?.needsFork == true)
        precondition(reopened.draft == "@小林 查看项目入口" && !reopened.running)
        let state = reopened.workspace.roles[employee]!
        precondition((try? reopened.context(for: state)) == nil)
        reopened.threads = [history]
        let handoff = try! reopened.context(for: state)
        precondition(handoff.source?.id == origin && handoff.directory == dir.path && handoff.thread == nil)
        await verifyPaste(reopened)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let bitmap = NSBitmapImageRep(data:Portrait.pokemonImages[EmployeeAvatar.chikorita]!.tiffRepresentation!)!
        let sample = bitmap.representation(using:.png,properties:[:])!
        board.setData(sample, forType:.png)
        precondition(reopened.receive(board) && reopened.attachments.count == 1)
        let note = dir.appendingPathComponent("独立草稿.txt")
        try! "第一行\n第二行".write(to:note,atomically:true,encoding:.utf8)
        board.clearContents()
        board.writeObjects([note as NSURL])
        precondition(reopened.receive(board) && reopened.attachments.count == 2)
        board.clearContents()
        board.setString("normal text", forType:.string)
        precondition(!reopened.receive(board))
        await reopened.waitForSaves()
        let restoredChat = AppStore(storage:file)
        precondition(restoredChat.attachments == reopened.attachments && restoredChat.draft == reopened.draft)
        let screen = restoredChat.attachments[0]
        precondition((try? restoredChat.attachedFile(screen))?.imageData == sample)
        restoredChat.send()
        precondition(restoredChat.plan?.assignments.first?.attachments == reopened.attachments)
        restoredChat.plan = nil
        restoredChat.updateFiles([])
        await restoredChat.waitForSaves()
        precondition((try? restoredChat.attachedFile(screen)) == nil)
        print("PASS: private clipboard Cmd-V PNG, menu TIFF, file URL, text fallback, draft reopen, routing and discard")
        verifyMarkdown()
        await verifyChatMedia(in: dir)
        let photo = dir.appendingPathComponent("示例 图.png")
        try! sample.write(to:photo)
        for path in ["<示例 图.png>", "<\(photo.path)>", photo.absoluteString] {
            let blocks = ReplyDocument.parse("前![图片](\(path))后").blocks
            guard blocks.count == 3, case let .media(url, alt) = blocks[1].content,
                  alt == "图片", ReplyPicture.load(url,directory:dir.path) != nil
            else { fatalError("missing inline picture: \(path)") }
        }
        precondition(ReplyPicture.load(photo,directory:dir.appendingPathComponent("nested").path) == nil)
        precondition(ReplyPicture.load(URL(string:"https://example.com/image.png")!,directory:dir.path) == nil)
        let root = FileManager.default.currentDirectoryPath
        let icon = URL(fileURLWithPath:root).appendingPathComponent("dist/Puppy.iconset/icon_256x256.png")
        if FileManager.default.fileExists(atPath:icon.path) {
            let doc = ReplyDocument.parse("![Myteam 卡通图标](\(icon.path))")
            guard case .media(let url, _) = doc.blocks.first?.content,
                  ReplyPicture.load(url,directory:root)?.preview.width == 256 else { fatalError("icon preview") }
            print("PASS: Myteam icon preview")
        }
        print("PASS: inline images, relative and absolute paths, file URL, restricted roots")
        for direct in [true,false] {
            let (store, original) = try! sentPhotoFixture(dir,direct:direct)
            for filter in [nil,store.active.first] {
                let events = store.workspace.groupEvents(for:filter)
                guard case .user = events[0].kind, events[0].sentAt != nil, events[1].sentAt == nil,
                      case .dispatch(let tasks) = events[1].kind, let ref = tasks.first?.attachments?.first,
                      ref == original.ref else { fatalError("missing historical attachment") }
                let pair = ChatHistory.rows(Array(ChatHistory.page(events, limit: 2)))
                precondition(pair.count == 3 && pair.map(\.id) == events.map(\.id))
                precondition(pair[0].files == [ref] && pair[1].files.isEmpty && pair[2].files.isEmpty)
                precondition(ChatHistory.rows([events[1]]).first?.files == [ref])
                let source = ReplyPicture.Source.attachment(ref,store)
                precondition(ReplyPicture(attachment: ref, store: store, reuse: {}).alt == "图片")
                let small = await source.load(maxPixels:120)
                let large = await source.load(maxPixels:4096)
                precondition(small?.preview.width == 120 && large?.preview.width == 475)
                precondition(store.attachments.isEmpty && (try? source.originalData()) == original.imageData)
                store.updateFiles([ref])
                store.updateFiles([])
                precondition((try? source.originalData()) == original.imageData)
            }
        }
        let narrow = OutgoingPhotoGrid.frames(count: 5, width: 208)
        precondition(narrow.count == 5 && narrow[0].minX == 0 && narrow[1].maxX == narrow[4].maxX)
        precondition(narrow[4].minY == 208 && narrow[0].width == 96)
        precondition(OutgoingPhotoGrid.frames(count: 6, width: 660).allSatisfy { $0.minY == 0 && $0.maxX <= 660 })
        precondition(OutgoingPhotoGrid.frames(count: 1, width: 74).first?.width == 74)
        print("PASS: sent photos grouped with user text once across page boundaries, trailing grid wraps")
        print("PASS: reopened direct JPEG and routed PNG, filtered and all members, thumbnail, zoom, exact original and draft reuse")
        precondition((try? readNumber("123.45")) == Decimal(12345)/100)
        precondition((try? readNumber("12x")) == nil && !restoredChat.showHistory)
        let auto = AppStore(storage:dir.appendingPathComponent("auto.sqlite3"))
        var staff = EmployeeForm()
        staff.name = "小林"
        staff.job = "技术研发"
        staff.directory = dir.path
        let owner = try! auto.saveEmployee(staff)
        var recruiter = EmployeeForm()
        recruiter.name = "小红"
        recruiter.job = "招聘"
        recruiter.directory = dir.path
        let hr = try! auto.saveEmployee(recruiter)
        auto.status = [.codex:"已登录"]
        auto.mention(hr)
        auto.openChat(owner)
        precondition(auto.groupFilter == owner && auto.draft.isEmpty)
        auto.draft = "＠小红 每天早上 8 点整理招聘日报"
        auto.send()
        precondition(auto.conflictingMention == hr.title && auto.warning != nil && auto.routineForm == nil)
        precondition(auto.workspace.events.isEmpty && auto.draft == "＠小红 每天早上 8 点整理招聘日报")
        auto.warning = nil
        auto.filterGroup(nil)
        precondition(auto.conflictingMention == nil && auto.draft == "＠小红 每天早上 8 点整理招聘日报")
        let chatSample = AppStore()
        let dispatchSample = AppStore()
        dispatchSample.snapshotDispatch()
        let sampleEvents = dispatchSample.workspace.events
        precondition(sampleEvents.contains { if case .dispatch(let tasks) = $0.kind { tasks.count == 2 } else { false } })
        precondition(sampleEvents.contains { if case .report(_, let text, nil) = $0.kind { ChatHistory.isStatusOnly(text) } else { false } })
        precondition(!ChatHistory.isStatusOnly("已停止。停止前有 2 个文件变动。") && !ChatHistory.isStatusOnly("失败：请检查登录。"))
        print("PASS: routing, content cards and stop notices with details")
        chatSample.snapshotAgenda(history: true)
        let events = chatSample.workspace.groupEvents(for: chatSample.groupFilter)
        let firstPage = ChatHistory.page(events, limit: 6)
        precondition(events.count == 50 && firstPage.count == 7 && firstPage.first?.id == events[43].id)
        precondition(ChatHistory.nextLimit(shown: 7, total: 50, height: 530, viewport: 926) == 13)
        precondition(ChatHistory.nextLimit(shown: 13, total: 50, height: 960, viewport: 926) == nil)
        precondition(ChatHistory.nextLimit(shown: 48, total: 50, height: 400, viewport: 926) == 50)
        precondition(ChatHistory.nextLimit(shown: 50, total: 50, height: 400, viewport: 926) == nil)
        print("PASS: filtered chat fills available height, keeps paired requests and guards conflicting drafts")
        auto.draft = "修复输入框"
        auto.openBoard()
        auto.openChat(owner)
        precondition(auto.showingChat && auto.groupFilter == owner && auto.employees.expandedRole == nil && auto.onDesk)
        auto.openChat(hr)
        precondition(auto.groupFilter == hr && auto.draft == "修复输入框" && auto.workspace.runs.isEmpty)
        print("PASS: opening employee conversations preserves drafts and starts no tasks")
        auto.filterGroup(.secretary)
        precondition(auto.draft == "修复输入框" && auto.prepareAgenda && !auto.running)
        auto.prepareAgenda = false
        auto.send()
        precondition(auto.draft == "修复输入框" && !auto.running && auto.workspace.events.isEmpty && auto.secretaryHint != nil)
        auto.prepareAgenda = true
        auto.filterGroup(nil)
        auto.send()
        // A read-only member asked to fix something: one prompt before the start, then it runs.
        if let pending = auto.plan, !auto.preflightPrompts(pending).isEmpty { auto.allowAndStart(pending) }
        precondition(auto.groupFilter == nil)
        precondition(auto.plan == nil && auto.workspace.roles[owner]?.current != nil && auto.draft.isEmpty)
        auto.filterGroup(owner)
        auto.draft = "招聘；帮我找一个 skill"
        auto.send()
        precondition(auto.groupFilter == owner && auto.workspace.groupEvents(for:owner).count == 4)
        precondition(auto.workspace.roles[owner]?.pending.count == 1)
        precondition(auto.workspace.roles[hr]?.current == nil && auto.workspace.events.last?.direct == true)
        // Cancel before yielding the main actor: never launch a real CLI from the verifier.
        auto.cancel(owner)
        await auto.shutdown()
        precondition(!auto.running && auto.workspace.artifacts.isEmpty)
        auto.draft = "招聘"
        precondition(auto.save())
        await auto.waitForSaves()
        let reopenedAuto = AppStore(storage:dir.appendingPathComponent("auto.sqlite3"))
        precondition(reopenedAuto.groupFilter == owner && reopenedAuto.draft == "招聘")
        auto.filterGroup(nil)
        auto.draft = "调试输入框；修复输入框"
        auto.send()
        precondition(auto.plan?.assignments.count == 2 && !auto.running)
        auto.plan = nil
        auto.switchMode(false)
        precondition(auto.groupFilter == nil)
        print("PASS: selected member owns draft and queue, only all-members routes")
        print("PASS: direct dispatch, FIFO queue, multi-task review")
        await ModelSwitchChecks.run(dir)
        try! await BranchChecks.run(dir)
        await verifyRelay(dir)
        await verifyStops(dir)
        await verifyFollowups(dir)
        await verifyTeam(dir)
        await verifyTeamSwitch(dir)
        await verifyProject(dir)
        #if DEBUG
        await verifyTrial(dir)
        #endif
        await verifyRoutine(dir)
        print("PASS: workbench confirmation, login guard, cancellation, persistence, draft isolation")
    }
}

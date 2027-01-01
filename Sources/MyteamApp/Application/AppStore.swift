import MyteamConversations
import MyteamMigration
import MyteamSkills
import MyteamDevices
import MyteamSettings
import MyteamOperations
import MyteamProjects
import MyteamRoutines
import MyteamChat
import MyteamExecution
import MyteamEmployees
import MyteamNavigation
import Foundation
import Observation
import MyteamCore

/// Deprecated name from the demo days. Kept only so uncommitted work that
/// still says `DemoStore` (AccountPanel, MyteamApp, Workbench) compiles.
/// New code uses `AppStore`.
typealias DemoStore = AppStore

/// The app's root store: owns the archive, persistence and commit path, and
/// composes the feature sub-stores (chat, employees, projects, routines...).
@MainActor @Observable
final class AppStore {
    let paperTranslations = PaperTranslations()
    let balances = PlanBalances()
    var codexQuotaError: String?
    let chat = ChatSession()
    let inbox: MessageInbox
    let employees = EmployeeDirectory()
    let history = EmployeeHistory()
    let runCoordinator: RunCoordinator
    var operationsSection = OperationsPanel.Section.overview
    var planningBrief = false
    var briefReview: (day: String, options: [DailyBrief.Focus], advice: DailyBrief.Advice)?

    let projectSession = ProjectSession()
    let routineSession = RoutineSession()
    var records: OperatingRecords { OperatingRecords(archive) }
    var projectCatalog: ProjectCatalog { ProjectCatalog(database: canEditTeam ? database : nil) }
    var devicePreview: DevicePreview? {
        guard !usesLocalFile, !locked, let database else { return nil }
        return DevicePreview(database: database)
    }

    var database: TeamDatabase? { persistence?.database }
    /// Where the vault's passwords and keys belong. Metadata only, never a sealed value.
    var vaultEntries: [Credential] { usesLocalFile && live ? ((try? database?.credentials()) ?? []) : [] }
    private let persistence: StorePersistence?
    let settings: AppSettings
    let conversations: ConversationCatalog
    let devices: DeviceStore
    let transfer: TeamTransfer
    let skills: SkillLibrary
    let sources: SkillSources
    let pluginHost: PluginHost
    private var archive = Archive()
    private(set) var locked = false
    var canEditTeam: Bool { live && !locked }
    var warning: String?
    let navigation = WorkspaceRouter()
    /// `/desktop`: a saved computer's live screen, driven by the owner over VNC or the paired stream. Window-wide while open.
    var remoteDesktop: RemoteDesktopMode?
    @ObservationIgnored let classicRails = ClassicRailState()
    @ObservationIgnored var searchHome = FileManager.default.homeDirectoryForCurrentUser

    var customers: [Customer] { archive.customers ?? [] }
    var papers: [Paper] { archive.papers ?? [] }
    /// The chat was read for papers once already.
    var researchFilled: Bool { archive.papers != nil }
    var researchFilling = false
    var requestedPaper: UUID?
    var paperCatalogBusy = false
    @ObservationIgnored var catalogTried = Set<String>()
    @ObservationIgnored var lastCatalogRequest: Date?
    var business: Business { archive.business ?? Business() }
    var todos: [Todo] { archive.business?.userTodos ?? [] }
    var savingError: String?
    var live: Bool { archive.live }
    var running: Bool { routingJob != nil || !secretaryQueue.isEmpty || workspace.roles.values.contains { $0.current != nil } }
    var active: [Role] { workspace.active }
    func animating(_ role: Role) -> Bool {
        guard let state = workspace.roles[role] else { return false }
        return !state.isCached && state.current != nil && !waiting.contains(role)
    }
    var cached: [Role] { workspace.cached }
    var currentFileRole: Role? { workspace.employees.first(where: { $0 == fileRole }) ?? active.first ?? cached.first }
    private(set) var workspace: Workspace {
        get { live ? archive.projects : archive.demo }
        set { if live { archive.projects = newValue } else { archive.demo = newValue } }
    }
    var fileRole = Role.xdec
    var fileID: String? = "regression"
    let models = ModelDirectory()

    private func snapshot() -> Archive {
        var state = archive
        chat.write(to: &state)
        state.selectedHistory = history.selectedHistory
        return state
    }

    private func restore(_ state: Archive) {
        routineSession.invalidateReports()
        archive = state
        chat.restore(state)
        inbox.restore(from: state)
        history.selectedHistory = state.selectedHistory
    }

    /// Stage the whole change before publishing it. Validation errors leave
    /// the current draft and archive intact. Disk failures use save's rollback.
    func commit<T>(adding files: [ChatFile] = [], _ change: (inout Archive) throws -> T) throws -> T {
        guard !locked else { throw ClientError(savingError ?? "当前无法保存。") }
        var candidate = snapshot()
        let result = try change(&candidate)
        publish(candidate, adding: files)
        return result
    }

    /// nil means idle. An empty list can still carry a queued run or a
    /// recorded failure. Publish those changes before starting further work.
    func commitRuns(_ change: (inout Archive) throws -> [Run]?) {
        guard canEditTeam else { return }
        do { try dispatchRuns(change) }
        catch { warning = error.localizedDescription }
    }

    @discardableResult
    func dispatchRuns(_ change: (inout Archive) throws -> [Run]?) throws -> Bool {
        guard canEditTeam else { throw ClientError("当前无法派发，请稍后再试。") }
        var candidate = snapshot()
        guard let runs = try change(&candidate) else { return false }
        publish(candidate)
        start(runs)
        return true
    }

    private func publish(_ candidate: Archive, adding files: [ChatFile] = []) {
        chat.apply(candidate)
        archive = candidate
        history.selectedHistory = candidate.selectedHistory
        save(adding: files)
    }

    var hasStorage: Bool { database != nil }

    let example = "查一下昨晚训练有没有掉点，再跑一遍回归测试。"

    init(runner: any RoleRunner = SimulatedRunner(), storage: URL? = nil) {
        runCoordinator = RunCoordinator(runner: runner)
        let opened = Result { try storage.map { try StorePersistence(storage: $0) } }
        let session = try? opened.get()
        let local = storage == Self.localFile && session != nil
        persistence = session
        inbox = MessageInbox(defaults: local ? .standard : nil)
        settings = AppSettings(defaults: local ? .standard : nil)
        conversations = ConversationCatalog(database: session?.database, includeLocalHistory: local)
        devices = DeviceStore(database: local ? session?.database : nil)
        transfer = TeamTransfer(database: session?.database, includeLocalHistory: local)
        skills = SkillLibrary(folder: Self.capabilityFolder)
        sources = SkillSources(useKeychain: local)
        pluginHost = PluginHost(root: session == nil ? nil : storage?.deletingLastPathComponent().appendingPathComponent("Plugins", isDirectory: true), useKeychain: local)

        if let session {
            var loaded = session.durable
            loaded.business?.migrateRoutineTodos()
            restore(loaded)
            if loaded.business != session.durable.business { _ = save() }
            if local {
                if let choice = settings.secretaryModel { chat.setSecretaryDefault(choice, selectInChat: false) }
            }
            if let id = settings.linkedThread {
                history.selectedHistory = id
                archive.live = true
            }
            showHistory = archive.live && settings.requestsHistory
        } else if case .failure(let error) = opened {
            locked = true
            savingError = "读取失败，已禁止写入：\(error.localizedDescription)"
        }
        employees.host = self
        projectSession.host = self
        skills.install(in: &archive)
        fileRole = currentFileRole ?? .xdec
        fileID = files.first?.id
        // Steps cut off by the last exit wait for the user. Nothing is sent again on launch.
        archive.refreshInitiatives()
        receiveNotes()
        if usesLocalFile {
            // The session index is already in Myteam's SQLite database. Load
            // that cheap directory synchronously so `/find` can render at once;
            // the slower transcript refresh belongs to the store, not a window.
            loadCatalog()
            if MemoryInterface.install(from: Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/\(MemoryInterface.program)")) {
                StandaloneCage.shared.start()
            }
            showSetup = live && !locked && !setupConfirmed
            // Keep indexing even when the last window closes. Never run for
            // previews, temporary workspaces, or stand-alone helper processes.
            Task { @MainActor [weak self] in
                while self != nil && !Task.isCancelled {
                    await self?.keepConversations(atMostEvery: 30)
                    do { try await Task.sleep(for: .seconds(60)) } catch { return }
                }
            }
        }
    }

    var shelf: CapabilityShelf { archive.shelf ?? CapabilityShelf() }
    var studioBusy = false

    var attachments: [ChatAttachment] { live ? archive.projectAttachments ?? [] : [] }
    var draftReferences: [ConversationReference] { live ? archive.projectReferences ?? [] : [] }

    func previewFile(_ item: ChatAttachment) async throws -> ChatFile {
        await waitForSaves()
        guard let database else { throw ClientError("未打开附件库。") }
        return try await Task.detached(priority: .userInitiated) { try database.file(item) }.value
    }

    func attachedFile(_ item: ChatAttachment) throws -> ChatFile {
        guard let database else { throw ClientError("未打开附件库。") }
        return try database.file(item)
    }

    /// Wait before another reader opens the database in the offline checks.
    func waitForSaves() async { await persistence?.flush() }

    @discardableResult func save(adding files: [ChatFile] = []) -> Bool {
        guard !locked else { return false }
        guard let persistence else { return true }
        let state = snapshot()
        persistence.enqueue(state, adding: files) { [weak self] error, durable in
            guard let self else { return }
            self.restore(durable)
            self.savingError = "无法保存会话：\(error.localizedDescription)"
            self.warning = self.savingError
            self.locked = true
        }
        return true
    }

    func switchMode(_ value: Bool) {
        guard !running, plan == nil else { return }
        navigation.dismissBoard()
        leaveBranch()
        archive.live = value
        if value && usesLocalFile { Task { await keepConversations() } }
        chat.resetDemoRecipient()
        chat.demoChatExpanded = true
        selectFiles(active.first ?? cached.first ?? .xdec)
        save()
    }

    var files: [Artifact] { workspace.artifacts.filter { $0.role == fileRole }.reversed() }
    var selectedFile: Artifact? { files.first { $0.id == fileID } ?? files.first }

    /// Takes in what directly opened tools left behind. Nothing is lost if it fails: the notes wait for the next time.
    func receiveNotes() {
        guard live, !locked, let notes = try? database?.inbox(), !notes.isEmpty else { return }
        let previous = snapshot()
        workspace.receive(notes)
        if !save() { restore(previous) }
    }

    func show(_ file: Artifact) {
        showHistory = false
        fileRole = file.role
        fileID = file.id
        if live { openBoard(.artifact(file)) }
    }
    func selectFiles(_ role: Role) {
        showHistory = false
        fileRole = role
        fileID = files.first?.id
    }

    func shutdown() async {
        chat.search?.cancel()
        routingJob?.cancel()
        sources.cancelAll()
        await runCoordinator.cancelAll()
        save()
        await persistence?.flush()
    }

    func dismiss(_ decision: Decision) {
        let previous = snapshot()
        workspace.dismiss(decision)
        archive.refreshInitiatives()
        if !save() { restore(previous) }
    }

    /// Does not touch the draft: the answer goes straight to the member who asked.
    @discardableResult func answer(_ decision: Decision, with text: String, material: [SearchHit] = [], choice: ModelChoice? = nil) -> Bool {
        guard live, !locked, plan == nil else { return false }
        rememberLogin(decision, answer: text)
        if material.isEmpty, text == CollectRequest.approve, let request = CollectRequest(question: decision.question) {
            collect(request, for: decision)
            return true
        }
        do {
            return try dispatchRuns { try $0.answerDecision(decision, text: text, material: material, choice: choice) }
        } catch {
            warning = error.localizedDescription
            return false
        }
    }
}

extension AppStore: ExecutionHost {
    var referenceDatabase: URL { database?.file ?? Self.localFile }
    var tokenBook: TokenArchive { archive.tokenArchive ?? TokenArchive() }

    func archiveTokens(_ receipt: TokenReceipt) {
        do {
            try commit {
                if $0.tokenArchive == nil { $0.tokenArchive = TokenArchive() }
                $0.tokenArchive?.append(receipt)
            }
        } catch { warning = "未能归档 Token 用量。" + error.localizedDescription }
    }

    func recordHandoff(_ run: Run, from: Engine, to: Engine, because: String, started: Date?, files: [String]?) throws {
        workspace.handOver(run, from: from, to: to, because: because, started: started, files: files)
        if started != nil, !save() { throw ClientError("保存失败，已停止换引擎。") }
    }

    func delegate(_ item: Delegation.Item, from run: Run) -> UUID? {
        let previous = snapshot()
        guard let given = workspace.delegate(item, from: run) else { return nil }
        guard save() else { restore(previous); return nil }
        start(given.started)
        return given.run
    }

    func withdraw(_ id: UUID, from role: Role, reason: String) {
        let previous = snapshot()
        workspace.withdraw(id, from: role, reason: reason)
        archive.refreshInitiatives()
        if !save() { restore(previous) }
    }

    func absorb(_ ids: [UUID], into run: Run) {
        let previous = snapshot()
        guard workspace.absorb(ids, into: run.id, of: run.assignment.role) else { return }
        if !save() { restore(previous) }
    }

    func answerInterjection(_ text: String, by role: Role) {
        let previous = snapshot()
        workspace.answerInterjection(text, by: role)
        if !save() { restore(previous) }
    }

    /// How long a member waits after the owner sends, in case the next sentence follows.
    static let launchGrace: TimeInterval = 2.5

    func holdsLaunch(_ run: Run) -> Bool {
        guard live else { return false }
        let role = run.assignment.role
        if groupFilter == role || draftMention?.name == role.title,
           !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let typed = chat.typedAt,
           Date().timeIntervalSince(typed) < 2 { return true }
        // Just sent by the owner (on the Mac or the phone): wait a moment, since people often send a sentence and then the rest.
        // A 补充 bundle, a restart after 插话, a queued task and work the team gave itself start at once.
        guard run.assignment.followups == nil, run.assignment.branch == nil,
              let i = workspace.events.lastIndex(where: { $0.runs?.contains(run.id) == true }), i > 0 else { return false }
        let dispatch = workspace.events[i], said = workspace.events[i - 1]
        guard dispatch.automatic != true, dispatch.by == nil, dispatch.parent == nil,
              case .user = said.kind, let sent = said.sentAt else { return false }
        return Date().timeIntervalSince(sent) < Self.launchGrace
    }

    func complete(_ run: Run, started: Date, result: RunResult) {
        let (next, moved, thread) = result.apply(to: &archive, run: run, started: started)
        if case .reply = result { ResearchFiling.file(run.id, into: &archive) }
        let saved = save()
        // A daily task's note about its retry may follow the run's own report.
        let note = workspace.events.last.map { if case .clarify = $0.kind { $0.automatic == true } else { false } } ?? false
        if saved, live, let event = workspace.events.dropLast(note ? 1 : 0).last, event.run == run.id,
           let receipt = MessageInbox.Receipt(event) {
            switch result {
            case .failure(_, true, _, _, _, _): break
            default: inbox.receive(receipt)
            }
        }
        if saved, showHistory, let thread, selectedHistory == thread {
            Task { await refreshHistory(select: thread) }
        }
        if let next {
            if saved { start([next]) }
            else { workspace.stop(next, reason: "保存失败，已暂停派发"); archive.refreshInitiatives() }
        }
        if saved, let moved { drive(moved) }
        if saved, !result.routineChanges.isEmpty {
            applyMemberRoutines(result.routineChanges, from: run)
        }
    }
}

import Observation
import Foundation
import MyteamCore

/// A nil defaults store isolates temporary workbenches from this Mac.
@MainActor @Observable
package final class AppSettings {
    package static var localFile: URL {
        URL.applicationSupportDirectory.appendingPathComponent("Myteam/team.sqlite3")
    }

    private let defaults: UserDefaults?
    package let linkedThread: UUID?
    package let requestsHistory: Bool
    package var infoTab = ProcessInfo.processInfo.environment["MYTEAM_TAB"] ?? "access"

    private static let classicKey = "classicLook"
    private static let secretaryPreference = "secretary.defaultModel"

    package init(defaults: UserDefaults?, arguments: [String] = CommandLine.arguments) {
        let link = arguments.firstIndex(of: "--link-thread")
        requestsHistory = link != nil
        if defaults != nil, let link, arguments.indices.contains(link + 1) {
            linkedThread = UUID(uuidString: arguments[link + 1])
        } else {
            linkedThread = nil
        }
        self.defaults = defaults
        classic = defaults?.bool(forKey: Self.classicKey) ?? false
        installedPlugins = defaults?.stringArray(forKey: Self.pluginKey).map(Set.init)
    }

    package var usesLocalFile: Bool { defaults != nil }

    private static let pluginKey = "installedPlugins"
    /// Nil until the user installs or uninstalls something.
    package var installedPlugins: Set<String>? {
        didSet { defaults?.set(installedPlugins?.sorted(), forKey: Self.pluginKey) }
    }
    /// The switch of versions before plugins. Temporary workbenches show everything.
    package var showedBusinessPages: Bool { defaults?.bool(forKey: "myteam.businessPages") ?? true }
    /// The plugin the market points at. Not saved.
    package var marketFocus: String?
    package var classic: Bool {
        didSet { defaults?.set(classic, forKey: Self.classicKey) }
    }
    package var secretaryModel: ModelChoice? {
        get { read(ModelChoice.self, for: Self.secretaryPreference) }
        set { save(newValue, for: Self.secretaryPreference) }
    }

    package func note(for key: String) -> CursorNote? { read(CursorNote.self, for: key) }
    package func saveNote(_ note: CursorNote?, for key: String) { save(note, for: key) }

    private func read<T: Decodable>(_ type: T.Type, for key: String) -> T? {
        defaults?.data(forKey: key).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    private func save<T: Encodable>(_ value: T?, for key: String) {
        defaults?.set(value.flatMap { try? JSONEncoder().encode($0) }, forKey: key)
    }

    package var showSetup = false
    package private(set) var preparing: [Engine: String] = [:]
    package private(set) var setupNotes: [Engine: String] = [:]
    @ObservationIgnored private var setupTasks: [Engine: Task<Void, Never>] = [:]
    package var status: [Engine: String] = [:]
    package var quota: CodexUsage?
    package var cursorNoteKey: String?
    package var cursorNote: CursorNote?
    package var checking = false
    package var lastCheck: Date?

    /// Folders the user allowed on this Mac. Kept out of the team's records, so a move to another Mac asks again.
    private static let trustKey = "trustedProjects"
    private static let setupKey = "setupConfirmed2"
    private static let shareKey = "sharesMemory"
    package var trustedProjects: Set<String> { Set(defaults?.stringArray(forKey: Self.trustKey) ?? []) }
    package var sharedProjects: Set<String> { Set(defaults?.stringArray(forKey: MacProjectFiles.key) ?? []) }
    package func isTrusted(_ project: String) -> Bool {
        usesLocalFile && (trustedProjects.contains(project) || MacProjectFiles.includes(project, in: sharedProjects))
    }
    package func shareProjects(_ projects: Set<String>) {
        defaults?.set(projects.filter(MacProjectFiles.validRoot).sorted(), forKey: MacProjectFiles.key)
    }
    package func trust(_ projects: Set<String>) {
        guard usesLocalFile else { return }
        defaults?.set(projects.sorted(), forKey: Self.trustKey)
    }
    package var sharesMemory: Bool { defaults?.bool(forKey: Self.shareKey) == true }
    package var setupConfirmed: Bool { defaults?.bool(forKey: Self.setupKey) == true }

    package func install(_ engine: Engine) { prepare(engine, "正在安装…") { try await ToolSetup().install(engine) } }
    package func signIn(_ engine: Engine) {
        guard let tool = engine.installed else { return }
        prepare(engine, "请在浏览器里登录…") { try await ToolSetup().signIn(engine, tool: tool) }
    }

    private func prepare(_ engine: Engine, _ label: String, _ work: @escaping @Sendable () async throws -> Void) {
        guard usesLocalFile, preparing[engine] == nil else { return }
        preparing[engine] = label
        setupNotes[engine] = nil
        setupTasks[engine] = Task { @MainActor in
            defer { preparing[engine] = nil; setupTasks[engine] = nil }
            do {
                try await work()
                // A tool installed later follows the choice already made.
                if setupConfirmed, defaults?.bool(forKey: Self.shareKey) == true, let tool = engine.installed { try await ToolSetup().connect(engine, tool: tool) }
            }
            catch is CancellationError { return }
            catch { setupNotes[engine] = error.localizedDescription }
            status[engine] = await engine.status()
        }
    }
    package func cancelSetup(_ engine: Engine) { setupTasks[engine]?.cancel() }

    /// Everything the user agreed to with one button.
    package func confirmSetup(share: Bool, projects: Set<String>, boundProjects: [String],
                              setup: ToolSetup = ToolSetup(), installed: (Engine) -> URL? = { $0.installed }) async -> Bool {
        guard usesLocalFile else { return true }
        var complete = true
        for engine in Engine.localCases {
            guard let tool = installed(engine) else { continue }
            setupNotes[engine] = nil
            do { if share { try await setup.connect(engine, tool: tool) } else { try await setup.disconnect(engine, tool: tool) } }
            catch { setupNotes[engine] = error.localizedDescription; complete = false }
        }
        guard complete else { return false }
        trust(trustedProjects.subtracting(boundProjects).union(projects.intersection(boundProjects)))
        shareProjects(projects)
        defaults?.set(share, forKey: Self.shareKey)
        defaults?.set(true, forKey: Self.setupKey)
        return complete
    }
}

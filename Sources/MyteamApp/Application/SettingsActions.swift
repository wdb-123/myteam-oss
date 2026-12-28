import MyteamSettings
import Foundation
import MyteamCore

extension AppStore {
    static var localFile: URL { AppSettings.localFile }

    var infoTab: String {
        get { settings.infoTab }
        set { settings.infoTab = newValue }
    }

    var classic: Bool {
        get { settings.classic }
        set { settings.classic = newValue }
    }
    var showSetup: Bool {
        get { settings.showSetup }
        set { settings.showSetup = newValue }
    }
    var status: [Engine: String] {
        get { settings.status }
        set { settings.status = newValue }
    }
    var checking: Bool {
        get { settings.checking }
        set { settings.checking = newValue }
    }
    var lastCheck: Date? {
        get { settings.lastCheck }
        set { settings.lastCheck = newValue }
    }
    var cursorNoteKey: String? {
        get { settings.cursorNoteKey }
        set { settings.cursorNoteKey = newValue }
    }
    var cursorNote: CursorNote? {
        get { settings.cursorNote }
        set { settings.cursorNote = newValue }
    }
    var quota: CodexUsage? {
        get { settings.quota?.activeWindows(at: Date()) }
        set { settings.quota = newValue }
    }

    var usesLocalFile: Bool { settings.usesLocalFile }
    var trustedProjects: Set<String> { settings.trustedProjects }
    var sharedProjects: Set<String> { settings.sharedProjects }
    var setupConfirmed: Bool { settings.setupConfirmed }
    var preparing: [Engine: String] { settings.preparing }
    var setupNotes: [Engine: String] { settings.setupNotes }

    var boundProjects: [String] { Set(workspace.roles.values.compactMap(\.directory)).sorted() }
    func isTrusted(_ project: String) -> Bool { settings.isTrusted(project) }
    func grantProject(_ folder: String) {
        settings.trust(settings.trustedProjects.union([folder]))
        settings.shareProjects(settings.sharedProjects.union([folder]))
    }
    func install(_ engine: Engine) { settings.install(engine) }
    func signIn(_ engine: Engine) { settings.signIn(engine) }
    func cancelSetup(_ engine: Engine) { settings.cancelSetup(engine) }

    func confirmSetup(share: Bool, projects: Set<String>) async -> Bool {
        await settings.confirmSetup(share: share, projects: projects, boundProjects: boundProjects)
    }
}

import Foundation
import MyteamCore
import MyteamNavigation

/// Resolve application data and preferences here. The router has no storage
/// dependencies and never touches the composer, reports or user defaults.
extension AppStore {
    var page: Page { navigation.page }
    var activePage: Page? { navigation.activePage }
    var fileBoard: FileBoardRoute? { navigation.fileBoard }
    var desktopMember: Role? { navigation.desktopMember }
    var studio: StudioTarget { navigation.studio }
    var showingChat: Bool { navigation.showingChat }
    var onDesk: Bool { navigation.onDesk }

    func navigate(to page: Page) { if canOpen(page) { navigation.select(page) } }
    func returnToChat() { navigate(to: .desk) }
    func openDesktop(for member: Role? = nil) { if canOpen(.desktops) { navigation.openDesktop(for: member) } }

    func openStudio(project: UUID? = nil, member: Role? = nil) {
        guard canOpen(.studio) else { return }
        if !navigation.openStudio(project: project, member: member, busy: studioBusy) {
            warning = "宣发任务正在执行，已返回当前作品。请在完成后再切换。"
        }
    }

    func openBoard(_ route: FileBoardRoute = .library(nil)) {
        guard live else { return }
        employees.expandedRole = nil
        showHistory = false
        if case .run(let id) = route, let entry = reportEntries.first(where: { $0.id == id }) {
            navigation.openBoard(.result(.assigned(entry.task, entry.day)))
        } else {
            navigation.openBoard(route)
        }
    }
}

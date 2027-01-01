import Foundation
import MyteamCore
import Observation

package enum Page: String, CaseIterable {
    case desk, projects, research, customers, books, studio, memory, desktops, plugins
    /// A page of an installed package; `packagePage` says which.
    case package
}

package enum FileBoardRoute {
    case library(Role?)
    case result(ScheduleDetail)
    case run(UUID)
    case artifact(Artifact)
    case preparation(UUID)
}

package struct StudioTarget: Identifiable {
    package let id = UUID()
    package let project: UUID?
    package let member: Role?

    package init(project: UUID? = nil, member: Role? = nil) {
        self.project = project
        self.member = member
    }
}

/// Navigation is window-local. The file board covers the selected page without
/// destroying its state. A new page selection always dismisses that overlay.
@Observable @MainActor
package final class WorkspaceRouter {
    package private(set) var page = Page.desk
    package private(set) var fileBoard: FileBoardRoute?
    package private(set) var desktopMember: Role?
    package private(set) var studio = StudioTarget()
    /// The computers page also keeps the device cards that platform staff maintain.
    package var showingDevices = false
    /// The customers page also holds the radar of public leads.
    package var showingRadar = false

    package private(set) var packagePage: String?

    package init() {}

    package var activePage: Page? { fileBoard == nil ? page : nil }
    package var onDesk: Bool { activePage == .desk }
    package var showingChat: Bool { onDesk }
    package var showingLibrary: Bool {
        if case .library(nil)? = fileBoard { return true }
        return false
    }

    package func select(_ destination: Page) {
        show(destination)
    }

    private func show(_ destination: Page, desktop: Role? = nil) {
        dismissBoard()
        if page != destination { page = destination }
        if desktop != nil || desktopMember != nil { desktopMember = desktop }
    }

    package func openDesktop(for member: Role?) {
        if showingDevices { showingDevices = false }
        show(.desktops, desktop: member)
    }
    package func openDevices() {
        show(.desktops)
        if !showingDevices { showingDevices = true }
    }

    package func openPackage(_ page: String) {
        show(.package)
        if packagePage != page { packagePage = page }
    }

    package func openRadar() {
        show(.customers)
        if !showingRadar { showingRadar = true }
    }

    package func openBoard(_ route: FileBoardRoute) { fileBoard = route }
    package func dismissBoard() {
        if fileBoard != nil { fileBoard = nil }
    }

    /// Keep the owner of an in-flight receipt alive when changing entry points.
    package func openStudio(project: UUID?, member: Role?, busy: Bool) -> Bool {
        show(.studio)
        guard !busy || (project == nil && member == nil) else { return false }
        if let project {
            studio = StudioTarget(project: project)
        } else if let member, studio.member != member || studio.project != nil {
            studio = StudioTarget(member: member)
        }
        return true
    }
}

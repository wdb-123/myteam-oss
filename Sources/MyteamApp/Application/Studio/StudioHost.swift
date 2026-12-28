import Foundation
import MyteamCore
import MyteamNavigation

/// What a studio session needs from the app, instead of the whole root store:
/// read the book and the team, save campaigns, and hand a request to chat.
@MainActor protocol StudioHost: AnyObject {
    var business: Business { get }
    var customers: [Customer] { get }
    var projects: [Initiative] { get }
    /// The team on screen (the demo team outside live mode).
    var team: Workspace { get }
    var locked: Bool { get }
    var savingError: String? { get }
    var usesLocalFile: Bool { get }
    var activePage: Page? { get }
    var warning: String? { get set }
    /// One studio job at a time across all studio pages.
    var studioBusy: Bool { get set }
    /// Who writes content when no author was picked: the content owner, else the first marketing member.
    var contentAuthor: Role? { get }
    /// The chat composer has no draft and no attachments.
    var chatIsFree: Bool { get }
    func updateBusiness(_ change: (inout Business) throws -> Void) throws
    func waitForSaves() async
    func navigate(to page: Page)
    /// Opens the member's chat (the desk in demo mode) with this text as the draft.
    func handToChat(_ member: Role, _ text: String)
}

extension AppStore: StudioHost {
    var contentAuthor: Role? { member(for: .content) ?? active.first { $0.duty == "市场" } }
    var chatIsFree: Bool { draft.isEmpty && attachments.isEmpty }
    func handToChat(_ member: Role, _ text: String) {
        openChat(member)
        if !live { navigate(to: .desk) }
        draft = text
    }
}

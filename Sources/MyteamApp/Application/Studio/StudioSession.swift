import MyteamNavigation
import MyteamVideo
import MyteamAssets
import MyteamAccounts
import MyteamPublishing
import Observation
import Foundation
import MyteamCore

private extension StudioTarget {
    @MainActor func author(in store: DemoStore) -> Role? {
        member ?? store.member(for: .content) ?? store.active.first { $0.duty == "市场" }
    }
}

/// One editing session per studio route. All panels see the same campaign.
@MainActor @Observable
final class StudioSession {
    enum Tab: String, CaseIterable {
        case edit = "视频创作", library = "素材与成片", channels = "渠道运营", send = "多平台发布", data = "发布记录", daily = "运营日报", accounts = "平台账号"
    }
    /// What the header shows: four areas; an area with two pages gets a small switch.
    enum Area: String, CaseIterable {
        case create = "创作", publish = "发布", data = "数据", accounts = "账号"
        var tabs: [Tab] {
            switch self {
            case .create: [.edit, .library]
            case .publish: [.send, .channels]
            case .data: [.data, .daily]
            case .accounts: [.accounts]
            }
        }
        var icon: String {
            switch self {
            case .create: "wand.and.stars"
            case .publish: "paperplane"
            case .data: "chart.bar"
            case .accounts: "person.crop.circle"
            }
        }
    }

    let store: DemoStore
    private let target: StudioTarget
    // Retained pages must follow roster changes unless an author was explicitly chosen.
    var member: Role? { target.author(in: store) }
    let library: StudioLibrary
    let accounts = PlatformAccounts()
    var selection = PublicationSelection()
    var settings: VideoSettings
    var draft: Campaign
    var tab: Tab
    var status = ""
    var busy: Bool { store.studioBusy }

    var assetFilter = "全部"
    var writing = false
    var day = Date()
    var dailyRecord: ReleaseRecord?
    var registering = false
    var editing: ReleaseRecord?
    var showAuth = false
    var accountPage: Outlet?
    var provider = Publisher.douyin
    var key = ""
    var profile = ""
    var video: URL?
    /// Promo material found in the project folders; referenced, not copied.
    var promo: [PromoWork] = []
    var promoScanned = false
    var promoSignature = 0
    var promoSource: [String] = []
    var promoScannedAt: Date?

    init(store: DemoStore, target: StudioTarget, start: Tab, library: StudioLibrary = StudioLibrary()) {
        self.store = store
        self.library = library
        self.tab = start
        self.target = target
        let work = store.business.campaigns?.first { target.project == nil || $0.project == target.project }
            ?? Campaign(project: target.project)
        draft = work
        settings = VideoSettings(draft: work, cloud: target.author(in: store) != nil)
    }

    var materials: CampaignAssets { CampaignAssets(draft) }
    var brief:String { (draft.brief ?? "").trimmingCharacters(in:.whitespacesAndNewlines) }
    var titled: Bool { !draft.title.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }
    var frozen: Bool { draft.releases.contains { $0.state != .rejected } }

    func leavePage() {
        accounts.invalidate()
        key = ""
        profile = ""
        if !busy, !saveIfNeeded() { store.warning = status }
    }

    var area: Area { Area.allCases.first { $0.tabs.contains(tab) } ?? .create }

    func select(_ area: Area) {
        guard self.area != area, let first = area.tabs.first else { return }
        select(first)
    }

    /// Unsaved edits; the save button only appears then.
    var dirty: Bool {
        let saved = store.business.campaigns?.first { $0.id == draft.id }
        if saved == nil { return titled || !brief.isEmpty || !draft.caption.isEmpty || !draft.script.isEmpty }
        return draft != saved || settings.duration != (draft.studioDuration ?? 30) || settings.vertical != (draft.portrait ?? true)
    }

    func select(_ page: Tab) {
        guard tab != page, saveIfNeeded() else { return }
        tab = page
        status = ""
    }

    func save(_ updated: Campaign) throws {
        var next = updated
        next.studioDuration = settings.duration; next.portrait = settings.vertical
        try store.updateBusiness { $0.put(next) }
        draft = store.business.campaigns?.first { $0.id == updated.id } ?? updated
    }

    func saveIfNeeded() -> Bool {
        if draft == store.business.campaigns?.first(where:{ $0.id == draft.id }), settings.duration == (draft.studioDuration ?? 30), settings.vertical == (draft.portrait ?? true) { return true }
        if !titled && brief.isEmpty && materials.assets.isEmpty && draft.caption.isEmpty && draft.script.isEmpty && draft.releases.isEmpty && (draft.channelPlans ?? []).isEmpty { return true }
        if !titled { draft.title = !brief.isEmpty ? String(brief.prefix(25)) : "未命名草稿 " + String(draft.id.uuidString.prefix(5)) }
        do { try save(draft); status = "已保存 · " + draft.title; return true }
        catch { status = error.localizedDescription; return false }
    }

    func switchTo(_ item: Campaign) {
        guard draft.id != item.id, saveIfNeeded() else { return }
        draft = item
        tab = .edit
        selection.chosen = []
        selection.reviewedCopy = nil
        settings.duration = item.studioDuration ?? 30
        settings.vertical = item.portrait ?? true
        writing = false
        reloadFilm()
        status = ""
    }

    /// An external action must not start if its pending receipt failed to save.
    func waitForReceipt() async throws {
        await store.waitForSaves()
        guard !store.locked else { throw ClientError(store.savingError ?? "发布记录保存失败。") }
    }

    func run(_ label:String, task:@escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        store.studioBusy = true
        status = label
        Task { @MainActor [self] in
            defer { store.studioBusy = false }
            do { try await task() }
            catch { status = error is ClientError || error is Stalled ? error.localizedDescription : "操作未完成，请检查网络、授权或文件权限。" }
        }
    }
}

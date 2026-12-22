@preconcurrency import AVFoundation
import MyteamAccounts
import MyteamPublishing
import Foundation
import MyteamCore

extension StudioSession: PublicationHost {
    var candidate: ApprovedCopy? { ApprovedCopy.candidate(for: draft, projects: store.projects) }
    var canDistribute: Bool { selection.allows(draft, candidate: candidate) }
    var selected: [Outlet] { Outlet.allCases.filter { selection.chosen.contains($0) } }

    func send() {
        guard canDistribute, let video, titled, !selection.chosen.isEmpty else { return }
        let batch: PublicationBatch
        do {
            batch = try PublicationBatch(draft: draft, video: video,
                                         targets: selection.targets(in: destinations), review: candidate)
        } catch { status = error.localizedDescription; return }
        run("检查视频和目标账号…") { [self] in
            guard video.pathExtension.lowercased() == "mp4",
                  try await AVURLAsset(url:video).loadTracks(withMediaType:.video).first != nil else { throw ClientError("请重新选择有效的 MP4 成片。") }
            let count = try await batch.execute(on: self)
            status = "已处理 \(count) 个平台。请刷新核实发布结果，未确认的不会自动重发。"
        }
    }

    func credential(for provider: Publisher) async throws -> PublishingAccount {
        try await accounts.credential(provider)
    }

    func bindings(for provider: Publisher, account: PublishingAccount) async throws -> [Outlet:String] {
        try await accounts.read(provider, account)
    }

    func stillApproved(_ original: Campaign, review: ApprovedCopy?) -> Bool {
        canDistribute && candidate == review && draft.id == original.id && draft.project == original.project
            && draft.selectedFilm == original.selectedFilm && draft.copy == original.copy
    }

    func stagePublication(_ staged: Campaign) async throws {
        try save(staged)
        try await waitForReceipt()
        selection.chosen = []
        tab = .data
    }

    func submit(_ record: ReleaseRecord, draft: Campaign, video: URL, account: PublishingAccount) async -> ReleaseRecord {
        status = "正在提交 \(record.outlet.title)…"
        return await DistributionAPI().publish(record, draft: draft, video: video, account: account)
    }

    func commit(_ record: ReleaseRecord) throws {
        try save(draft.recording(record, among: store.business.campaigns ?? []))
        selection.chosen.remove(record.outlet)
    }

    func recordResult(_ record: ReleaseRecord) async throws {
        try commit(record)
        try await waitForReceipt()
    }

    func refresh(_ entry: ReleaseRecord) {
        run("从 Upload-Post 读取\(entry.outlet.title)回执…") { [self] in
            let account = try await credential(for: .overseas)
            guard entry.account.hasPrefix(account.profile + " · ") else { throw ClientError("请载入原发布 Profile。") }
            let result = try await DistributionAPI().refresh(entry,account:account)
            try commit(result)
            status = result.note.isEmpty ? "已更新 · " + result.state.rawValue : result.note
        }
    }

}

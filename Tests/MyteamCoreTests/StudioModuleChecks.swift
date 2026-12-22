import Foundation
import MyteamCore
import MyteamVideo
import MyteamAssets
import MyteamChannels
import MyteamPublishing
import MyteamAccounts

@MainActor func checkStudioModules() async throws {
    var draft = Campaign()
    var settings = VideoSettings(draft: draft, cloud: false)
    settings.updateBrief("横屏 12 秒", draft: &draft)
    expect(!settings.vertical && settings.duration == 12, "extract video format from brief")
    settings.duration = 60
    settings.updateBrief("横屏 12 秒，增加字幕", draft: &draft)
    expect(settings.duration == 60, "do not overwrite manual duration")
    VideoSettings.importing("标题：新品\n文案：预告", into: &draft)
    expect(draft.title == "新品" && draft.caption == "预告", "script fields")

    let items = (1...13).map { StudioAsset(kind: .image, name: "\($0).png", owner: draft.id) }
    let film = StudioAsset(kind: .film, name: "preview.mp4", owner: draft.id)
    let ref = StudioAsset(kind: .reference, name: "reference.mp4", owner: draft.id)
    draft = try CampaignAssets(draft).attaching(Array(items.prefix(12)) + [ref, film, items[0]])
    let original = CampaignAssets(draft)
    expect(original.inputs.count == 12 && original.reference == ref && original.film == film, "reference and film are not inputs")
    expect((try? original.attaching([items[12]])) == nil && original.assets.count == 14, "input limit is atomic")
    let removed = CampaignAssets(original.removing(items[0]))
    let all = removed.catalog(in: [draft, draft])
    expect(removed.inputs.count == 11 && all.count == 14 && removed.filtered("成片", in: all) == [film], "library preserves files and deduplicates")
    let copy = VideoSettings.copy(of: draft)
    expect(copy.id != draft.id && copy.selectedFilm == film.id && copy.releases.isEmpty, "copy retains material references")

    let plan = ChannelPlan(.rednote, campaign: draft)
    try draft.putPlan(plan)
    let handoff = try ChannelHandoff(plan, draft: draft, review: nil, confirmed: nil)
    expect(handoff.copiesText && handoff.receipt.state == .checking, "handoff stays pending")
    expect((try? ChannelHandoff(plan, draft: handoff.staged, review: nil, confirmed: nil)) == nil, "no second handoff")
    var selection = PublicationSelection()
    selection.chosen = [.youtube, .douyin]
    selection.reconcile(nil, nil)
    expect(selection.chosen == [.douyin], "overseas invalidation keeps domestic selections")
    expect((try? selection.targets(in: [:])) == nil, "no empty binding")

    let targets: [Outlet:String] = [.youtube: "test", .douyin: "local"]
    let batch = PublicationBatch(draft: draft, video: URL(fileURLWithPath: "/test.mp4"), targets: targets, review: nil)
    let host = TestPublicationHost()
    let count = try await batch.execute(on: host)
    expect(count == 2 && host.events == ["stage", "send", "receipt", "send", "receipt"], "stage before submission and store each receipt")
    expect(host.saved?.releases.allSatisfy { $0.movie == film.id } == true, "receipt records the confirmed film")
    for failure in [TestPublicationHost.Failure.binding, .save, .revoked, .receipt] {
        let stopped = TestPublicationHost()
        stopped.failure = failure
        do { _ = try await batch.execute(on: stopped); fatalError("unexpected publication") } catch {}
        switch failure {
        case .binding: expect(stopped.events == ["reset"], "changed binding stops before staging")
        case .save: expect(stopped.events == ["stage"], "failed staging stops before upload")
        case .revoked: expect(stopped.events == ["stage", "send", "receipt"], "review checked for every upload")
        case .receipt: expect(stopped.events == ["stage", "send", "receipt"], "failed receipt stops remaining uploads")
        }
    }
    print("PASS: studio video, library, channel handoff, targets, staging and partial failure")
}

@MainActor private final class TestPublicationHost: PublicationHost {
    enum Failure { case binding, save, revoked, receipt }
    var failure: Failure?
    var events: [String] = []
    var saved: Campaign?

    func credential(for provider: Publisher) throws -> PublishingAccount {
        try PublishingAccount(profile: "demo", secret: "test-only")
    }

    func bindings(for provider: Publisher, account: PublishingAccount) -> [Outlet:String] {
        [.youtube: failure == .binding ? "changed" : "test", .douyin: "local"]
    }

    func reset(_ provider: Publisher) { events.append("reset") }
    func stillApproved(_ draft: Campaign, review: ApprovedCopy?) -> Bool {
        failure != .revoked || !events.contains("receipt")
    }
    func stagePublication(_ staged: Campaign) throws {
        events.append("stage")
        if failure == .save { throw ClientError("simulated failure") }
        saved = staged
    }
    func submit(_ record: ReleaseRecord, draft: Campaign, video: URL, account: PublishingAccount) -> ReleaseRecord {
        precondition(saved?.releases.contains { $0.id == record.id } == true)
        events.append("send")
        return record
    }
    func recordResult(_ record: ReleaseRecord) throws {
        events.append("receipt")
        if failure == .receipt { throw ClientError("simulated failure") }
        saved = try saved?.recording(record, among: [])
    }
}

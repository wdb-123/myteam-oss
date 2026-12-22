import Foundation
@preconcurrency import AVFoundation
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
    try checkProjectPromo()
    checkCutTiming()
    try await checkNarratedCut()
    print("PASS: studio video, library, channel handoff, targets, staging and partial failure, project promo")
}

/// Finished promo work in a project folder is found, grouped and classified without copying.
@MainActor private func checkProjectPromo() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("myteam-promo-\(UUID())")
    defer { try? fm.removeItem(at: root) }
    let files = [
        "宣传片/Myteam-30秒宣传片.mp4", "宣传片/AI重度用户/发布文案.md", "宣传片/AI重度用户/分镜.jpg",
        "宣传片/AI重度用户/V7/Myteam-官网改版演示.mp4", "宣传片/AI重度用户/V7/V7-安明远.wav", "宣传片/AI重度用户/V7/voice.txt",
        "宣传片/AI重度用户/V7/dub.py", "宣传片/AI重度用户/V7/scratch/anmingyuan/01.wav", "宣传片/AI重度用户/V6/旁白.srt",
        "宣传片/AI重度用户/制作/3.png", "宣传片/AI重度用户/制作/music.wav", "宣传片/分众短片/内容运营.mov",
        "website/assets/myteam-mac.mp4", "website/assets/favicon.png", "Sources/App.swift",
    ]
    for path in files {
        let url = root.appendingPathComponent(path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(path.hasSuffix(".srt") ? "1\n00:00:01,000 --> 00:00:02,000\n一个人带一支 AI 团队\n".utf8 : "x".utf8).write(to: url)
    }
    let works = ProjectPromo.scan([root, root])
    let byName = Dictionary(works.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
    let heavy = byName["AI重度用户"]
    expect(heavy?.versions.map(\.name) == ["V7", "V6", ""], "versions grouped newest first, shared files last")
    let v7 = heavy?.versions.first
    expect(v7?.matching(.film).count == 1 && v7?.matching(.voice).map(\.name) == ["V7-安明远.wav"] && v7?.matching(.script).count == 1,
           "film, narration and script per version; scratch and code skipped")
    let shared = heavy?.versions.last
    expect(shared?.matching(.caption).count == 1 && shared?.matching(.storyboard).count == 1 && shared?.matching(.music).count == 1
           && shared?.matching(.image).isEmpty == true, "workshop frames skipped, storyboard and music kept")
    expect(byName["宣传片"]?.files.map(\.role) == [.film] && byName["分众短片"]?.files.first?.role == .film, "loose films and work folders")
    expect(byName["官网"]?.files.map(\.name) == ["myteam-mac.mp4"], "website assets contribute videos only")
    expect(!works.flatMap(\.files).contains { $0.url.path.contains("Sources") }, "only conventional promo places")
    let srt = try ProjectPromo.text(heavy!.versions[1].matching(.script)[0])
    expect(srt == "一个人带一支 AI 团队", "subtitles keep spoken lines")

    var draft = Campaign()
    let voice = StudioAsset(kind: .voice, name: "V7.wav", owner: draft.id)
    draft = try CampaignAssets(draft).attaching([voice])
    expect(CampaignAssets(draft).voice == voice && CampaignAssets(draft).inputs.isEmpty, "narration is not a clip")
    expect(CampaignAssets(CampaignAssets(draft).removing(voice)).voice == nil, "narration can be removed")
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

/// Subtitles follow the narration, and cuts skip silence.
@MainActor private func checkCutTiming() {
    let srt = "1\r\n00:00:01,000 --> 00:00:02,500\r\n一个人\r\n带一支团队\r\n\r\n2\r\n00:00:03,000 --> 00:00:04,000\r\n开始吧\r\n"
    expect(StudioCue.parse(srt: srt) == [StudioCue(start: 1, end: 2.5, text: "一个人 带一支团队"), StudioCue(start: 3, end: 4, text: "开始吧")],
           "srt cues keep timing and join wrapped lines")
    let spread = StudioCue.spread(script: "标题：新品\n先看效果。再讲三个亮点！", over: 10)
    expect(spread.map(\.text) == ["先看效果", "再讲三个亮点"] && spread.first?.start == 0 && abs((spread.last?.end ?? 0) - 10) < 0.001
           && (spread[1].end - spread[1].start) > (spread[0].end - spread[0].start), "script spreads over narration by length, headings skipped")
    expect(StudioCue.spread(script: "", over: 10).isEmpty && StudioCue.spread(script: "有字", over: 0).isEmpty, "no cues without script or narration")

    // 1 s silence, 2 s sound, 0.3 s pause, 1 s sound, 2 s silence.
    let levels = [Float](repeating: 0.001, count: 10) + [Float](repeating: 0.3, count: 20) + [Float](repeating: 0.001, count: 3)
        + [Float](repeating: 0.3, count: 10) + [Float](repeating: 0.001, count: 20)
    let spans = Audible.spans(levels: levels, duration: 6.3)
    expect(spans.count == 1 && abs(spans[0].lowerBound - 0.8) < 0.001 && abs(spans[0].upperBound - 4.5) < 0.001, "short pauses stay, ends trimmed")
    let apart = Audible.spans(levels: [Float](repeating: 0.3, count: 10) + [Float](repeating: 0.001, count: 20) + [Float](repeating: 0.3, count: 10), duration: 4)
    expect(apart.count == 2 && abs(Audible.length(apart) - 2.4) < 0.001, "long silence splits spans")
    let point = Audible.real(1.5, in: apart)
    expect(abs(point.start - 3.1) < 0.001 && abs(point.room - 0.9) < 0.001 && abs(Audible.effective(3.1, in: apart) - 1.5) < 0.001,
           "audible clock maps both ways")
    expect(Audible.spans(levels: [Float](repeating: 0.001, count: 30), duration: 3).isEmpty, "silent clip keeps its normal cuts")
}

/// A real export: one still, a generated narration and spread subtitles.
@MainActor private func checkNarratedCut() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("myteam-narration-\(UUID())")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    // 2 s tone then 2 s silence, 8 kHz mono 16-bit WAV.
    let rate = 8000
    func tone(_ n: Int) -> Int16 {
        guard n < rate * 2 else { return 0 }
        let phase: Double = Double(n) * 2 * Double.pi * 440 / Double(rate)
        return Int16(9000 * sin(phase))
    }
    let samples: [Int16] = (0..<(rate * 4)).map(tone)
    var wav = Data("RIFF".utf8)
    func put<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { wav.append(contentsOf: $0) } }
    put(UInt32(36 + samples.count * 2)); wav.append(Data("WAVEfmt ".utf8))
    put(UInt32(16)); put(UInt16(1)); put(UInt16(1)); put(UInt32(rate)); put(UInt32(rate * 2)); put(UInt16(2)); put(UInt16(16))
    wav.append(Data("data".utf8)); put(UInt32(samples.count * 2))
    for sample in samples { put(sample) }
    let voiceFile = dir.appendingPathComponent("voice.wav")
    try wav.write(to: voiceFile)

    let library = StudioLibrary(folder: dir.appendingPathComponent("library"))
    let owner = UUID()
    let photo = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Sources/MyteamApp/Resources/role-art.png")
    let stills = try await library.importing([photo, photo], owner: owner)
    let voice = try await library.importing([voiceFile], owner: owner, as: .voice).first!
    let output = dir.appendingPathComponent("narrated.mp4")
    let plan = try await StudioDirector.render(brief: "旁白测试", sources: stills, reference: nil, library: library, seconds: 12, vertical: true,
                                               to: output, voice: voice, notes: "第一句。第二句。")
    let film = AVURLAsset(url: output)
    let length = try await film.load(.duration).seconds
    let sound = try await film.loadTracks(withMediaType: .audio)
    expect(abs(length - 12) < 0.3 && sound.count == 1, "narrated film keeps its length and carries the voice")
    expect(plan.shots?.map(\.id) == stills.map(\.id) && plan.shots?.allSatisfy { $0.seconds > 5 } == true, "shots record each still")
}

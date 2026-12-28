import MyteamStudio
import Foundation
import MyteamCore
@preconcurrency import AVFoundation

@MainActor func checkDistribution() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
    defer { try? FileManager.default.removeItem(at:dir) }
    let video = dir.appendingPathComponent("video.mp4")
    try Data("mock-movie".utf8).write(to:video)
    let api = DistributionAPI { request,file in
        let path = request.url!.path
        if let file {
            let bytes = try String(contentsOf:file,encoding:.utf8)
            precondition(bytes.contains("mock-movie") && bytes.contains("name=\"video\""))
            if path == "/api/upload" {
                precondition(bytes.contains("platform[]") && bytes.contains("youtube"))
                return (Data(#"{"request_id":"rid"}"#.utf8),202)
            }
            precondition(path.contains("upload_video"))
            return (Data(#"{"data":{"error_code":0,"video":{"video_id":"one"}}}"#.utf8),200)
        }
        if path.contains("create_video") {
            precondition(String(decoding:request.httpBody!,as:UTF8.self).contains("one"))
            return (Data(#"{"data":{"error_code":0,"item_id":"douyin-receipt"}}"#.utf8),200)
        }
        if path.hasSuffix("/users/demo") {
            return (Data(#"{"profile":{"username":"demo","social_accounts":{"youtube":{"username":"user1","handle":"@test"},"instagram":"","x":{"username":"other","reauth_required":true}}}}"#.utf8),200)
        }
        if path.hasSuffix("/status") {
            return (Data(#"{"status":"completed","results":[{"platform":"x","success":false},{"platform":"youtube","success":true,"message":"Published","post_url":"https://example.com/demo"}]}"#.utf8),200)
        }
        precondition(path.hasSuffix("/post-analytics/rid"))
        return (Data(#"{"platforms":{"youtube":{"success":true,"post_metrics":{"views":200,"likes":10,"comments":1,"shares":0}}}}"#.utf8),200)
    }
    let account = try PublishingAccount(profile:"demo",secret:"fixture-value")
    try await checkOverseasConnections(account)
    let bindings = try await api.channels(account)
    precondition(bindings.count == 1 && bindings[.youtube] != nil)
    let project = try Initiative(goal:"上线第一条公开演示片")
    var campaign = Campaign(project:project.id)
    campaign.title = "演示"
    var targets = bindings
    targets[.douyin] = "test-id"
    let batch = try campaign.stage(targets)
    precondition(batch.count == 2 && !campaign.available(.youtube))
    precondition((try? campaign.stage(targets)) == nil)
    let pending = await api.publish(batch[0],draft:campaign,video:video,account:account)
    precondition(pending.state == .submitted && pending.remoteID == "douyin-receipt")
    let queued = await api.publish(batch[1],draft:campaign,video:video,account:account)
    precondition(queued.state == .queued && queued.requestID == "rid")
    let posted = try await api.refresh(queued,account:account)
    precondition(posted.state == .published)
    var metrics = try await api.refresh(posted,account:account)
    precondition(metrics.reach.views == 200 && metrics.reach.interactions == 11)
    let lost = DistributionAPI { _,_ in throw URLError(.timedOut) }
    let missing = await lost.publish(batch[1],draft:campaign,video:video,account:account)
    precondition(missing.state == .checking)
    let refused = DistributionAPI { _,_ in (Data(),403) }
    let fail = await refused.publish(batch[1],draft:campaign,video:video,account:account)
    precondition(fail.state == .rejected)
    campaign.releases = [pending,metrics]
    var book = Business()
    book.initiatives = [project]
    book.put(campaign)
    var buyer = Customer()
    buyer.project = project.id
    buyer.name = "test"
    buyer.source = "YouTube"
    buyer.received = 60
    func summary() -> CampaignFigures {
        CampaignFigures(outlet:.youtube,project:project.id,campaigns:book.campaigns!,customers:[buyer,buyer])
    }
    precondition(summary().cac == nil)
    metrics.reach.spent = 18
    metrics.reach.views = 400
    campaign.releases[1] = metrics
    book.put(campaign)
    precondition(summary().cac == 18 && summary().views == 400 && summary().paying == 1)
    precondition(book.initiatives?.first?.posts.count == 1 && book.initiatives?.first?.posts.first?.views == 400)
    let db = try TeamDatabase(url:dir.appendingPathComponent("marketing.sqlite"))
    var first = StudioDay(), second = StudioDay()
    first.views = 80; first.qualified = 2; first.leads = 1
    precondition((try? first.validate()) == nil)
    first.leads = 4; second.views = 10
    campaign.releases[1].daily = ["2026-12-11":first,"2026-12-12":second]
    first.views = 90
    campaign.releases[1].daily?["2026-12-11"] = first
    let summaryDay = StudioDay.total(Array(campaign.releases[1].daily!.values))
    precondition(summaryDay.views == 100 && summaryDay.leads == nil && campaign.releases[1].reach.views == 400)
    let film = StudioAsset(kind:.film,name:"finished.mp4",owner:campaign.id)
    campaign.selectedFilm = film.id
    campaign.assets = [film]
    book.put(campaign)
    var archive = try db.load()
    archive.business = book
    try db.save(archive)
    let restored = try db.load()
    precondition(restored.business?.campaigns == book.campaigns)
    try await WeChatOfficial.verifyProtocol()
    try checkStudioChannels(db)
    print("日增量、同日覆盖、缺失值与素材索引持久化通过")
    print("Distribution · mock upload, review, timeout, rejection, status, analytics, attribution and SQLite passed")
}

func checkCut() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
    defer { try? FileManager.default.removeItem(at:dir) }
    let file = dir.appendingPathComponent("bars.mp4")
    let writer = try AVAssetWriter(outputURL:file,fileType:.mp4)
    let input = AVAssetWriterInput(mediaType:.video, outputSettings:[AVVideoCodecKey:AVVideoCodecType.h264, AVVideoWidthKey:320,AVVideoHeightKey:180])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:input, sourcePixelBufferAttributes:[kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA])
    writer.add(input)
    guard writer.startWriting() else { throw writer.error ?? ClientError("writer") }
    writer.startSession(atSourceTime:.zero)
    for n in 0..<160 {
        while !input.isReadyForMoreMediaData {
            guard writer.status == .writing else { throw ClientError("writer failed") }
            try await Task.sleep(for:.milliseconds(5))
        }
        var image: CVPixelBuffer?
        CVPixelBufferCreate(nil,320,180,kCVPixelFormatType_32BGRA,nil,&image)
        CVPixelBufferLockBaseAddress(image!,[])
        memset(CVPixelBufferGetBaseAddress(image!)!,Int32(n+60),CVPixelBufferGetDataSize(image!))
        CVPixelBufferUnlockBaseAddress(image!,[])
        precondition(adaptor.append(image!,withPresentationTime:CMTime(value:Int64(n),timescale:10)))
    }
    input.markAsFinished()
    await writer.finishWriting()
    let library = StudioLibrary(folder:dir.appendingPathComponent("library"))
    let owner = UUID()
    let photo = URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent("Sources/MyteamApp/Resources/role-art.png")
    let sources = try await library.importing([file,photo],owner:owner)
    let ref = try await library.importing([file],owner:owner,as:.reference).first!
    let output = dir.appendingPathComponent("smart.mp4")
    let plan = try await StudioDirector.render(brief:"测试快剪",sources:sources,reference:ref,library:library,seconds:12,vertical:false,to:output) { query in
        precondition(query.contains("测试快剪") && query.contains("2. 图片") && !query.contains(dir.path))
        return #"{"title":"demo","caption":"preview","cards":["A","B"],"order":[2,1],"pace":2}"#
    }
    let mixed = try await AVURLAsset(url:output).load(.duration).seconds
    precondition(plan.order == [2,1] && abs(mixed-12)<0.25)
    var storyboard = Campaign()
    storyboard.title = "本机分镜"
    storyboard.brief = "测试开场。第二幕"
    storyboard.studioDuration = 12
    let settings = VideoSettings(draft: storyboard, cloud: false)
    let (updated, asset) = try await settings.render(draft: storyboard, inputs: [], reference: nil,
                                                    library: library, member: nil, engine: nil)
    precondition(updated == storyboard && asset.owner == storyboard.id && asset.kind == .film)
    let words = library.url(asset)
    let slide = try await AVAssetImageGenerator(asset:AVURLAsset(url:words)).image(at:CMTime(seconds:8,preferredTimescale:30)).image
    precondition(slide.width == 720)
    print("Vision + 参考片 + 图片混剪 + 模拟 AI 编排 + 纯文字分镜解码通过")
    let ks = DistributionAPI { req,_ in
        let path = req.url!.path
        if path.contains("start_upload") {
            return (Data(#"{"result":1,"endpoint":"uploader.test.gifshow.com","upload_token":"test-ticket"}"#.utf8),200)
        }
        if path.contains("publish") {
            precondition(req.httpBody?.isEmpty == false)
            return (Data(#"{"result":1,"video_info":{"photo_id":"sample"}}"#.utf8),200)
        }
        precondition(req.url?.scheme == "https" && !req.url!.absoluteString.contains("fixture-value"))
        return (Data(#"{"result":1}"#.utf8),200)
    }
    let fixture = try PublishingAccount(profile:"demo",secret:"fixture-value")
    let receipt = await ks.publish(ReleaseRecord(.kuaishou,account:"demo"),draft:Campaign(),video:file,account:fixture)
    precondition(receipt.remoteID == "sample" && receipt.state == .submitted)
    print("Kuaishou · local cover, mock chunk upload and receipt passed")
    for vertical in [true,false] {
        let output = dir.appendingPathComponent("out-\(vertical).mp4")
        try await RoughCut.export(vertical ? [file] : [file,file],seconds:12,vertical:vertical,to:output)
        let asset = AVURLAsset(url:output)
        let duration = try await asset.load(.duration).seconds
        let track = try await asset.loadTracks(withMediaType:.video).first!
        let size = try await track.load(.naturalSize)
        let frame = try await AVAssetImageGenerator(asset:asset).image(at:CMTime(seconds:6,preferredTimescale:30)).image
        precondition(abs(duration-12) < 0.2 && (size.height > size.width) == vertical && frame.width == Int(size.width))
        print("MP4 decode passed",duration,size)
    }
}

private func checkStudioChannels(_ db: TeamDatabase) throws {
    precondition(Outlet.officialAccount.portal == "https://mp.weixin.qq.com/" && Outlet.wechat.sauName == "tencent")
    precondition(Outlet.studioChannels.allSatisfy { $0.provider == nil })
    for name in ["", "..", "a/b", "--help", "a\n", "a b", "a;open",String(repeating:"a",count:33)] {
        precondition((try? SocialUpload.accountArgs(.rednote,alias:name,login:true)) == nil)
    }
    let login = try SocialUpload.accountArgs(.rednote,alias:"brand_cn",login:true)
    precondition(login == ["xiaohongshu","login","--account","brand_cn","--headed"])
    precondition((try? SocialUpload.accountArgs(.youtube,alias:"test",login:true)) == nil)
    let text = "【小红书】\n标题：样稿\n正文：一\n二\n【完】\n明天\n【微信公众号】\n标题：文章\n正文：三\n【完】"
    precondition(ChannelCopy.extract(text,outlet:.rednote)?.body == "一\n二")
    precondition(ChannelCopy.extract(text,outlet:.officialAccount)?.title == "文章")
    precondition(ChannelCopy.extract(text,outlet:.wechat) == nil)
    precondition(ChannelCopy.extract(text.replacingOccurrences(of:"【完】",with:""),outlet:.rednote) == nil)

    let old = try JSONDecoder().decode(Campaign.self,from:Data("""
        {"id":"\(UUID())","title":"旧版","caption":"正文","script":"","releases":[]}
        """.utf8))
    precondition(old.channelPlans == nil)
    var work = old
    work.project = UUID()
    var plan = ChannelPlan(.officialAccount,campaign:work)
    precondition(plan.route == .official && plan.outlet.sauName == nil)
    plan.coverID = "demo_cover"
    plan.account = "main"
    plan.planned = Date(timeIntervalSince1970:1_800_000_000)
    try work.putPlan(plan)
    let txt = URL(fileURLWithPath:"/tmp/稿 件.txt")
    precondition((try? SocialUpload.draftArgs(plan,file:txt)) == nil)
    precondition((try? SocialUpload.accountArgs(.officialAccount,alias:"main",login:true)) == nil)
    var legacy = plan
    legacy.route = .local
    precondition((try? legacy.validate()) == nil)
    legacy.route = .official
    legacy.coverID = nil
    precondition((try? legacy.validate()) == nil)
    let review = UUID()
    precondition((try? work.stagePlan(plan,approvedReview:nil,confirmedReview:nil)) == nil)
    precondition((try? work.stagePlan(plan,approvedReview:review,confirmedReview:UUID())) == nil)
    var changed = plan
    changed.body = "未审核"
    precondition((try? work.stagePlan(changed,approvedReview:review,confirmedReview:review)) == nil)
    try work.putPlan(changed)
    precondition((try? work.stagePlan(changed,approvedReview:review,confirmedReview:review)) == nil)
    try work.putPlan(plan)
    let receipt = try work.stagePlan(plan,approvedReview:review,confirmedReview:review)
    precondition(receipt.state == .checking && !work.available(.officialAccount))
    precondition((try? work.stagePlan(plan,approvedReview:review,confirmedReview:review)) == nil)
    precondition(CampaignFigures(outlet:.officialAccount,project:nil,campaigns:[work],customers:[]).posts == 0)
    work.releases[0].state = .rejected
    precondition(work.available(.officialAccount))
    let image = StudioAsset(kind:.film,name:"demo.mp4",owner:work.id)
    work.assets = [image]; work.selectedFilm = image.id
    var video = ChannelPlan(.wechat,campaign:work)
    video.route = .local; video.account = "demo"
    let videoArgs = try SocialUpload.draftArgs(video,file:URL(fileURLWithPath:"/tmp/用 户.mp4"))
    precondition(videoArgs.first == "tencent" && videoArgs.contains("--draft"))
    try work.putPlan(video)
    work.selectedFilm = nil
    precondition((try? work.stagePlan(video,approvedReview:review,confirmedReview:review)) == nil)
    var note = ChannelPlan(.rednote,campaign:work)
    note.route = .local; note.account = "demo"
    precondition((try? SocialUpload.draftArgs(note,file:txt)) == nil)
    for site in AiToEarn.Site.allCases {
        precondition(site.options.contains(where: { $0.contains(site.endpoint) }))
        precondition(AiToEarn.Query.allCases.allSatisfy { $0.rawValue.hasPrefix("list_channel_") })
    }
    var archive = try db.load()
    var book = archive.business ?? Business()
    work.project = nil
    book.put(work)
    archive.business = book
    try db.save(archive)
    let reopened = try db.load()
    precondition(reopened.business?.campaigns?.first == work)
    print("Channel plans · isolated logins, staged drafts, approval, deduplication and migration passed")
}

private func checkOverseasConnections(_ account: PublishingAccount) async throws {
    let service = DistributionAPI { request,file in
        precondition(file == nil && request.url?.host == "api.upload-post.com")
        precondition(request.value(forHTTPHeaderField:"Authorization") == "Apikey fixture-value")
        if request.httpMethod == "GET" {
            precondition(request.url?.query == nil)
            if request.url?.path == "/api/uploadposts/users" {
                return (Data(#"{"success":true,"profiles":[{"username":"other","social_accounts":{}},{"username":"demo","social_accounts":{"youtube":{"handle":"@team","reauth_required":false}}}]}"#.utf8),200)
            }
            precondition(["/api/uploadposts/users/demo","/api/uploadposts/users/missing"].contains(request.url!.path))
            return (Data(#"{"success":true,"profile":{"username":"demo","social_accounts":{"youtube":{"username":"channel1","handle":"@team"},"tiktok":{"username":"-1","reauth_required":false},"x":{"username":"2","reauth_required":true},"linkedin":{"username":"invalid user"},"instagram":null,"threads":""}}}"#.utf8),200)
        }
        precondition(request.httpMethod == "POST" && request.url?.path == "/api/uploadposts/users/generate-jwt")
        let body = try JSONSerialization.jsonObject(with:request.httpBody!) as! [String:Any]
        precondition(body.count == 3 && body["username"] as? String == "demo")
        precondition(body["preserve_settings"] as? Bool == true && body["platforms"] as? [String] == ["youtube"])
        return (Data(#"{"success":true,"settings_preserved":true,"access_url":"https://app.upload-post.com/connect?token=fixture.only.test"}"#.utf8),200)
    }
    let names = try await service.profileNames(secret:"fixture-value")
    precondition(names == ["other","demo"])
    let profile = try await service.overseasProfile(account)
    precondition(profile.channels.count == 2 && profile.channels[.youtube] == "demo · @team [channel1]" && profile.expired == [.x])
    let link = try await service.connectionURL(account,outlet:.youtube)
    precondition(link.host == "app.upload-post.com")
    let invalid = try PublishingAccount(profile:"missing",secret:"fixture-value")
    let missing = try? await service.overseasProfile(invalid)
    precondition(missing == nil)
    let domestic = try? await service.connectionURL(account,outlet:.douyin)
    precondition(domestic == nil)
    for bad in ["http://app.upload-post.com/connect?token=fake","https://app.upload-post.com.invalid/connect?token=fake",
                "https://app.upload-post.com/connect?token=fake&next=elsewhere","https://app.upload-post.com/login?token=fake",
                "https://app.upload-post.com/connect?token=","https://other@app.upload-post.com/connect?token=fake"] {
        let invalidService = DistributionAPI { _,_ in
            (try JSONSerialization.data(withJSONObject:["success":true,"settings_preserved":true,"access_url":bad]),200)
        }
        let accepted = try? await invalidService.connectionURL(account,outlet:.youtube)
        precondition(accepted == nil)
    }
    let ambiguous = DistributionAPI { _,_ in
        (Data(#"{"profiles":[{"username":"demo","social_accounts":{}},{"username":"Demo","social_accounts":{}}]}"#.utf8),200)
    }
    let duplicate = try? await ambiguous.profileNames(secret:"fixture-value")
    precondition(duplicate == nil)
    print("Overseas · profile isolation, stable channel ID, reauthorization, restricted link and unsafe URL rejection passed")
}

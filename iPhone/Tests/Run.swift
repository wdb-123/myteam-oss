import CryptoKit
import Network
import Foundation

@main @MainActor
struct PhoneTest {
    static func until(_ ok: () -> Bool) async throws {
        for _ in 0..<300 {
            if ok() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw ClientError("Timed out waiting for phone state")
    }

    static func videoLoopback() async throws {
        precondition(DesktopChannel.isPrivate("10.0.0.1") && DesktopChannel.isPrivate("192.168.0.1"))
        precondition(!DesktopChannel.isPrivate("8.8.8.8") && !DesktopChannel.isPrivate("example.org"))
        let secret = DesktopChannel.randomKey()
        let parameters = DesktopChannel.parameters()
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters)
        let (connections, sink) = AsyncStream<NWConnection>.makeStream()
        listener.newConnectionHandler = { sink.yield($0) }
        listener.start(queue: .global())
        defer { listener.cancel(); sink.finish() }
        try await until { (listener.port?.rawValue ?? 0) != 0 }
        let socket = NWConnection(host: .ipv4(.loopback), port: listener.port!, using: DesktopChannel.parameters())
        let client = try DesktopChannel(socket, secret: secret, server: false)
        defer { client.cancel() }
        var incoming = connections.makeAsyncIterator()
        guard let accepted = await incoming.next() else { throw DesktopChannel.Failure.closed }
        let server = try DesktopChannel(accepted, secret: secret, server: true)
        defer { server.cancel() }
        async let agreed: Void = server.authenticate()
        try await client.authenticate()
        try await agreed
        let frame = Data(repeating: 17, count: 600_000)
        server.send(.avc, Data([1,2,3]))
        server.send(.picture, frame)
        let config = try await client.read()
        let picture = try await client.read()
        precondition(config.0 == .avc && config.1 == Data([1,2,3]))
        precondition(picture.0 == .picture && picture.1 == frame)
        client.send(.pong)
        let pong = try await server.read()
        precondition(pong.0 == .pong && pong.1.isEmpty)
        print("PASS: authenticated local channel and ordered 600 KB video payload")
    }

    static func main() async throws {
        try await videoLoopback()
        let url = URL(string: CommandLine.arguments[1])!
        precondition(url.host == "127.0.0.1")
        let device = try await AccountAPI(server: url).startPairing()
        let standalone = RemoteAPI(server: url, token: device.token)
        let macKey = RemoteCrypto.publicKey(of: P256.KeyAgreement.PrivateKey())
        let macID = try await standalone.register(name: "Test", publicKey: macKey)
        for scan in [true, false] {
            let code = try await standalone.issueCode()
            var saved: PhoneSession?
            func fresh() -> PhoneModel { PhoneModel(server: url, load: { saved }, save: { saved = $0 }) }
            let trial = fresh()
            try await trial.connect(scan ? RemoteInvite(mac: macID, publicKey: macKey, code: code).string : code)
            let observer = Task { await trial.listen() }
            try await until { trial.code != nil }
            let phone = try await standalone.devices().first { !$0.isMac }!
            precondition(phone.link == .pending && trial.code == RemoteCrypto.confirmationCode(macKey: macKey, phoneKey: phone.publicKey))
            try await standalone.approve(phone.id)
            try await until { trial.paired }
            observer.cancel()
            let restored = fresh()
            let second = Task { await restored.listen() }
            try await until { restored.paired }
            try await standalone.unlink(phone.id)
            try await until { !restored.signedIn && saved == nil }
            second.cancel()
        }
        print("PASS: QR and digits, approval, relaunch and revocation without email")
        let mac = RemoteAPI(server: url, token: CommandLine.arguments[2])
        let key = P256.KeyAgreement.PrivateKey()
        let pub = RemoteCrypto.publicKey(of: key)
        let desktop = try await mac.register(name: "Mac", publicKey: pub)
        var stored: PhoneSession?
        func make() -> PhoneModel { PhoneModel(server: url, load: { stored }, save: { stored = $0 }) }
        let phone = make()
        try await phone.login(email: "phone@example.com", code: CommandLine.arguments[3])
        var poll = Task { await phone.listen() }
        try await until { !phone.macs.isEmpty }
        try await phone.pair(scan: RemoteInvite(mac: desktop, publicKey: pub).string)
        poll.cancel()
        poll = Task { await phone.listen() }
        try await until { phone.code != nil }
        let peers = try await mac.devices()
        let peer = peers.first { !$0.isMac }!
        precondition(peer.link == .pending && phone.code == RemoteCrypto.confirmationCode(macKey: pub, phoneKey: peer.publicKey))
        try await mac.approve(peer.id)
        let shared = try RemoteCrypto.sharedKey(key, peer: peer.publicKey, macID: desktop, phoneID: peer.id)
        var cursor = 0
        // hello and the first history request go out side by side, so either may come first.
        var early: [RemotePacket] = [], opening = true
        func read(_ type: String) async throws -> RemotePacket {
            defer { if type == "history" { opening = false; early = [] } }
            if let i = early.firstIndex(where: { $0.t == type }) { return early.remove(at: i) }
            for _ in 0..<6 {
                let batch = try await mac.poll(after: cursor, wait: 2)
                for msg in batch.messages {
                    cursor = msg.id
                    let p = try RemoteCrypto.open(msg.body, key: shared, from: peer.id, to: desktop)
                    if p.t == type { return p }
                    if opening && (p.t == "hello" || p.t == "history") { early.append(p) }
                }
            }
            throw ClientError("Missing packet \(type)")
        }
        func write(_ p: RemotePacket) async throws {
            try await mac.send(try RemoteCrypto.seal(p, key: shared, from: desktop, to: peer.id), to: peer.id)
        }
        let greeting = try await read("hello")
        precondition(greeting.live == true, "phone asks for pushed pages and live text")
        let history = try await read("history")
        precondition(history.member == "")
        try await write(.init("roster", members: [.init(id: "r", name: "员工", job: "测试", busy: false, avatar: 17)]))
        try await write(.init("page", member: "", items: [.init(id: "1", r: "m", x: "测试记录")]))
        try await until { phone.members.count == 1 && phone.items.first?.x == "测试记录" }
        precondition(phone.members.first?.avatar == 17)
        try await write(.init("roster", members: [.init(id: "r", name: "员工", job: "测试", busy: false, avatar: 12)]))
        try await until { phone.members.first?.avatar == 12 }
        let load = Task { try await phone.catalog("财报", after: nil) }
        let request = try await read("library")
        precondition(request.text == "财报")
        try await write(.init("catalog", id: request.id, items: [.init(id: "run-test", r: "2026-01-01", x: "财报", avatar: 12)]))
        let result = try await load.value
        precondition(result.items?.first?.avatar == 12 && phone.firstPage == nil)
        let fetchFirst = Task { try await phone.catalog("", after: nil) }
        let firstRequest = try await read("library")
        try await write(.init("catalog", id: firstRequest.id, items: result.items))
        _ = try await fetchFirst.value
        precondition(phone.recent(phone.firstPage) && phone.firstPage?.items == result.items)
        let library = Task { try await phone.catalog("", after: nil, literature: true) }
        let papers = try await read("library")
        precondition(papers.name == "papers")
        try await write(.init("catalog", id: papers.id, name: "papers", items: [.init(id: "paper-test", r: "阅读 PDF", x: "论文")]))
        let paperList = try await library.value
        precondition(paperList.items?.first?.id == "paper-test" && phone.firstPage?.items == result.items)
        let grouped = Task { try await phone.paperList("", after: nil) }
        for i in 0..<2 {
            let req = try await read("library")
            precondition(req.before == (i == 0 ? nil : "paper-24"))
            let batch = (i * 25..<min(i * 25 + 25, 44)).map { index in
                var item = RemotePacket.Item(id: "paper-\(index)", r: "阅读 PDF", x: "论文")
                item.paperTopic = "研究方向\(index % 8)"
                item.paperAuthor = "作者"
                return item
            }
            try await write(.init("catalog", id: req.id, name: "papers", items: batch, more: i == 0))
        }
        let whole = try await grouped.value
        let groups = PhoneModel.paperGroups(whole.items)
        precondition(!whole.more && whole.items.count == 44 && groups.count == 8 && groups.first?.papers.count == 6)
        precondition(groups.last?.papers.last?.paperAuthor == "作者")
        let previewTask = Task { try await phone.document("paper-test", page: 2) }
        let pageReq = try await read("document")
        precondition(pageReq.paperPage == 2 && pageReq.ev == "paper-test")
        let previewData = Data(repeating: 0x25, count: 73_600)
        for start in stride(from: 0, to: previewData.count, by: RemotePacket.chunkSize) {
            var block = RemotePacket("chunk", id: pageReq.id, name: "page.jpg", n: start)
            block.paperPages = 41
            block.bytes = previewData.subdata(in: start..<min(previewData.count, start + RemotePacket.chunkSize))
            block.total = previewData.count
            try await write(block)
        }
        let loaded = try await previewTask.value
        precondition(loaded.data == previewData && loaded.paperPages == 41 && loaded.name == "page.jpg")
        print("PASS: 44 papers in 8 groups across pages and single page preview over relay")
        let pdfTask = Task { try await phone.document("paper-test") }
        let pdfRequest = try await read("document")
        precondition(pdfRequest.ev == "paper-test" && pdfRequest.n == nil)
        var pdfChunk = RemotePacket("chunk", id: pdfRequest.id, name: "paper.pdf", n: 0)
        pdfChunk.bytes = Data("%PDF-1.7".utf8)
        pdfChunk.total = pdfChunk.bytes?.count
        try await write(pdfChunk)
        let paperFile = try await pdfTask.value
        precondition(paperFile.name == "paper.pdf" && paperFile.data == pdfChunk.bytes)
        print("PASS: paired library PDF request, response and separate report catalog")
        // paper-v2: a header packet, then sealed 48 KB frames in any order, checked by SHA-256.
        var pdfBytes = Data("%PDF-1.7\n".utf8)
        pdfBytes.append(Data(repeating: 7, count: 100_000))
        let paperWhole = Task { try await phone.paperFile("paper-test", progress: { _ in }) }
        let wholeRequest = try await read("document")
        precondition(wholeRequest.name == "paper-v3" && wholeRequest.ev == "paper-test" && wholeRequest.paperPage == nil)
        var header = RemotePacket("paperStart", id: wholeRequest.id, text: "", name: "paper.pdf")
        header.total = pdfBytes.count
        header.before = Data(SHA256.hash(data: pdfBytes)).base64EncodedString()
        try await write(header)
        for offset in [96_000, 0, 48_000, 0] {
            var frame = Data([1])
            frame.append(contentsOf: wholeRequest.id!.utf8)
            withUnsafeBytes(of: UInt32(offset).bigEndian) { frame.append(contentsOf: $0) }
            frame.append(pdfBytes.subdata(in: offset..<min(offset + 48_000, pdfBytes.count)))
            let sealed = try AES.GCM.seal(frame, using: shared, authenticating: Data("\(desktop)>\(peer.id)".utf8))
            try await mac.send(sealed.combined!.base64EncodedString(), to: peer.id)
        }
        let wholeFile = try await paperWhole.value
        precondition(wholeFile.data == pdfBytes && wholeFile.name == "paper.pdf")
        // An older Mac answers paper-v2 with ordinary chunks; the download lands on the phone.
        phone.download(.init(id: "paper-test", r: "阅读 PDF", x: "论文"))
        let saveRequest = try await read("document")
        precondition(saveRequest.name == "paper-v3")
        var legacy = RemotePacket("chunk", id: saveRequest.id, name: "paper.pdf", n: 0)
        legacy.bytes = Data("%PDF-1.7 saved".utf8)
        legacy.total = legacy.bytes?.count
        try await write(legacy)
        try await until { phone.saved("paper-test") != nil && phone.downloads.isEmpty }
        let keptPaper = phone.saved("paper-test")!
        let keptBytes = try Data(contentsOf: PaperShelf.url(keptPaper.file))
        precondition(keptBytes == legacy.bytes)
        var eta = PaperDownload(row: .init(id: "p", r: "阅读 PDF", x: "t"), fraction: 0.25, started: true)
        eta.since = Date().addingTimeInterval(-120)
        precondition(eta.remaining() == "约 6 分钟")
        eta.fraction = 0.9
        precondition(eta.remaining() == "不到 1 分钟")
        eta.since = nil
        precondition(eta.remaining() == nil && RemotePacket.paperLimit == 200 * 1024 * 1024)
        print("PASS: paper-v3 frames out of order with SHA-256 check, legacy chunks, download kept on the phone, time left")
        try await write(.init("roster", members: [.init(id: "r", name: "员工", job: "测试", busy: false, avatar: 12),
                                                  .init(id: "y", name: "阿研", job: "研究员", busy: false)]))
        try await until { phone.researcher?.id == "y" }
        phone.startReading(.init(id: "paper-test", r: "阅读 PDF", x: "论文"))
        let studyTask = try await read("task")
        precondition(studyTask.name == "study-reading" && studyTask.ev == "paper-test" && studyTask.member == "y")
        try await write(.init("accepted", id: studyTask.id, member: "y", text: "阿研"))
        var step = RemotePacket("steps", id: studyTask.id, member: "y", n: 1)
        step.draft = "## 解读"
        step.draftAt = 0
        try await write(step)
        try await until { phone.study(for: "paper-test")?.study.draft == "## 解读" }
        precondition(phone.progress[studyTask.id!] == nil && phone.activities.isEmpty, "reader work stays out of the chat")
        var studyDone = RemotePacket("reply", id: studyTask.id, member: "y", text: "## 解读", n: 0)
        studyDone.ev = "paper-test"
        try await write(studyDone)
        let readingRequest = try await read("library")
        precondition(readingRequest.name == "reading" && readingRequest.ev == "paper-test")
        try await write(.init("reading", id: readingRequest.id, text: "## 解读全文", ev: "paper-test"))
        try await until { phone.cachedReading("paper-test") == "## 解读全文" }
        precondition(phone.hasReading("paper-test") && phone.study(for: "paper-test") == nil)
        let zh = Task { try await phone.translate("Hello world") }
        let ask = try await read("translateText")
        precondition(ask.text == "Hello world")
        try await write(.init("translatedText", id: ask.id, text: "你好"))
        let zhText = try await zh.value
        let cachedZh = try await phone.translate("Hello world")
        precondition(zhText == "你好" && cachedZh == "你好")
        // The iPhone's own translation comes first and never touches the relay.
        phone.offlineTranslate = { "离线：" + $0 }
        let local = try await phone.translation("Offline paragraph")
        precondition(local.text == "离线：Offline paragraph" && local.source.hasPrefix("iPhone 离线翻译"))
        let chineseAlready = try await phone.translation("这一段已经是中文了")
        precondition(chineseAlready.text == "这一段已经是中文了")
        // Without a language pack it falls back to the Mac.
        phone.offlineTranslate = { _ in throw ClientError("未下载") }
        let failing = Task { try await phone.translate("Second") }
        let secondAsk = try await read("translateText")
        try await write(.init("error", id: secondAsk.id, text: "系统翻译不可用"))
        do { _ = try await failing.value; preconditionFailure("error reply must fail") }
        catch { precondition(error.localizedDescription == "系统翻译不可用") }
        phone.offlineTranslate = nil
        let askID = phone.ask(paper: keptPaper, page: 2, question: "讲讲这段", instruction: "讲清这段", quote: "A paragraph",
                              excerpt: "", picture: nil, box: nil)!
        let guide = try await read("task")
        precondition(guide.name == "study-guide" && guide.paperPage == 3 && guide.ev == "paper-test"
                     && guide.text?.contains("A paragraph") == true)
        var partial = RemotePacket("steps", id: guide.id, member: "y", n: 1)
        partial.draft = "回"
        partial.draftAt = 0
        try await write(partial)
        try await until { phone.asks(for: "paper-test").first { $0.id == askID }?.draft == "回" }
        try await write(.init("reply", id: guide.id, member: "y", text: "回答", n: 0))
        try await until { phone.asks(for: "paper-test").first { $0.id == askID }?.answer == "回答" }
        precondition(phone.readingSizes["paper-test"] != nil, "an answer never replaces the 解读")
        try await write(.init("roster", members: [.init(id: "r", name: "员工", job: "测试", busy: false, avatar: 12)]))
        try await until { phone.members.count == 1 }
        print("PASS: one-tap 解读 with live draft, paragraph translation cached, 问 AI on a paragraph with live answer")
        let readReport = Task { try await phone.document("run-test") }
        let reportRequest = try await read("document")
        let raw = Data(String(repeating: "财报", count: 6000).utf8)
        for offset in [0, RemotePacket.chunkSize] {
            var part = RemotePacket("chunk", id: reportRequest.id, n: offset)
            part.total = raw.count
            part.bytes = raw.subdata(in: offset..<min(offset + RemotePacket.chunkSize, raw.count))
            if offset == 0 { part.attachments = ["原始财报.pdf"] }
            try await write(part)
        }
        let report = try await readReport.value
        precondition(report.data == raw && report.attachments == ["原始财报.pdf"])
        let getFile = Task { try await phone.document("run-test", attachment: 0) }
        let fileRequest = try await read("document")
        precondition(fileRequest.ev == "run-test" && fileRequest.n == 0)
        var binary = RemotePacket("chunk", id: fileRequest.id, name: "原始财报.pdf", n: 0)
        binary.bytes = Data([255, 0, 36, 177])
        binary.total = 4
        try await write(binary)
        let file = try await getFile.value
        precondition(phone.lastReport?.content.data == raw)
        precondition(file.name == "原始财报.pdf" && file.data == binary.bytes)
        let aborted = Task { try await phone.document("run-test") }
        let unfinished = try await read("document")
        aborted.cancel()
        _ = await aborted.result
        let stop = try await read("cancelDocument")
        precondition(stop.id == unfinished.id)
        print("PASS: avatar sync, catalog, multi-part UTF8, original file, preview cancellation")
        let listTask = Task { try await phone.request(.init("devices"), expecting: "devices") }
        let listRequest = try await read("devices")
        var devices = RemotePacket("devices", id: listRequest.id)
        devices.desktops = [.init("test-machine", "测试电脑")]
        devices.desktopAccess = true
        devices.supportsVideo = true
        try await write(devices)
        let list = try await listTask.value
        precondition(list.desktopAccess == true && list.desktops?.first?.name == "测试电脑")
        let viewer = UUID().uuidString
        var live = RemotePacket("video", ev: "test-machine")
        live.viewerID = viewer
        let negotiate = Task { try await phone.request(live, expecting: "video") }
        let req = try await read("video")
        precondition(req.viewerID == viewer && req.ev == "test-machine" && list.supportsVideo == true)
        var accepted = RemotePacket("video", id: req.id)
        accepted.viewerID = viewer
        accepted.videoOffer = .init(addresses:["192.168.1.5"], port: 52112, secret: DesktopChannel.randomKey())
        try await write(accepted)
        let offer = try await negotiate.value
        precondition(offer.videoOffer == accepted.videoOffer && offer.viewerID == viewer)
        let preview = Task { try await phone.request(.init("thumbnail", ev: "test-machine"), expecting:"thumbnail") }
        var thumb = RemotePacket("thumbnail", id: try await read("thumbnail").id)
        thumb.bytes = Data(repeating: 0x3f, count: 32000)
        try await write(thumb)
        let thumbnail = try await preview.value
        precondition(thumbnail.bytes == thumb.bytes)
        print("PASS: sealed video offer, viewer binding and thumbnail round trip")
        let screenTask = Task { try await phone.screen("test-machine", viewer: viewer) }
        let frameRequest = try await read("screen")
        precondition(frameRequest.ev == "test-machine" && frameRequest.viewerID == viewer)
        var frame = RemotePacket("screen", id: frameRequest.id)
        frame.previewOnly = true
        frame.bytes = Data(repeating: 255, count: 34_000)
        try await write(frame)
        let shown = try await screenTask.value
        precondition(shown.data == frame.bytes && shown.preview)
        let hd = Task { try await phone.screen("test-machine", viewer: viewer) }
        let hdRequest = try await read("screen")
        precondition(hdRequest.highResolution == true)
        let original = Data((0..<RemotePacket.screenLimit).map { UInt8(truncatingIfNeeded: $0) })
        for offset in stride(from: 0, to: original.count, by: RemotePacket.screenPartSize) {
            var part = RemotePacket("screen", id: hdRequest.id, n: offset)
            part.viewerID = viewer
            part.bytes = original.subdata(in: offset..<(offset + RemotePacket.screenPartSize))
            part.total = original.count
            try await write(part)
        }
        let received = try await hd.value
        precondition(received.data == original && !received.preview)
        let brokenFrame = Task { try? await phone.screen("test-machine", viewer: viewer) }
        var missing = RemotePacket("screen", id: try await read("screen").id, n: RemotePacket.screenPartSize)
        missing.viewerID = viewer
        missing.total = original.count
        missing.bytes = original.prefix(RemotePacket.screenPartSize)
        try await write(missing)
        let discardedFrame = await brokenFrame.value
        precondition(discardedFrame == nil)
        print("PASS: encrypted HD desktop, legacy JPEG and missing frame part")
        await phone.closeScreen(viewer)
        let closed = try await read("closeScreen")
        precondition(closed.viewerID == viewer)
        var revoke = RemotePacket("devices")
        revoke.desktopAccess = false
        try await write(revoke)
        try await until { phone.deviceSnapshot?.desktopAccess == false }
        let blocked = try? await phone.screen("test-machine", viewer: viewer)
        precondition(blocked == nil)
        let statsTask = Task { try await phone.request(.init("tokenUsage", n: 7), expecting: "tokenUsage") }
        let query = try await read("tokenUsage")
        precondition(query.n == 7 && query.member == nil)
        var stats = RemotePacket("tokenUsage", id: query.id)
        stats.usageRows = [.init(id:"a", name:"员工", count:3, unknown:1, input:52, cached:31, output:5)]
        stats.usageTotal = stats.usageRows?.first
        try await write(stats)
        let usageReply = try await statsTask.value
        precondition(usageReply.usageRows == stats.usageRows && usageReply.usageTotal?.unknown == 1)
        print("PASS: paired phone receives token statistics outside chat")
        let modelsTask = Task { try await phone.request(.init("providers"), expecting: "providers") }
        let modelsRequest = try await read("providers")
        var models = RemotePacket("providers", id: modelsRequest.id)
        var provider = RemotePacket.Provider(id: "test", name: "工具", status: "可用", enabled: true)
        provider.options = [.init("custom", "测试模型")]
        provider.balances = ["本周剩余额度"]
        models.providers = [provider]
        models.teamModel = .init(count: 3, engine: nil, modelID: nil, label: "混合", pending: 0, revision: "a")
        try await write(models)
        let reply = try await modelsTask.value
        precondition(reply.providers?.first == provider)
        let mixed = ["Cursor", "test", "Codex", "Claude Code"].map { RemotePacket.Provider(id: $0, name: $0 == "Claude Code" ? "Claude · Cage" : $0, status: "", enabled: true) }
        precondition(ToolBrand.sorted(mixed).map(\.id) == ["Claude Code", "Codex", "Cursor", "test"])
        precondition(ToolBrand.title(mixed[3]) == "Claude Code" && ToolBrand.title(mixed[1]) == "test")
        precondition(ToolBrand.logo("Codex") == "ToolCodex" && ToolBrand.logo("test") == nil)
        print("PASS: model cards list Claude Code, Codex, Cursor with their own names")
        let switching = Task { await phone.switchTeam(engine: "test", modelID: "custom") }
        let change = try await read("switchTeam")
        precondition(change.teamModel == models.teamModel && change.engine == "test" && change.modelID == "custom")
        precondition(phone.switchingTeam && phone.teamModel?.engine == nil)
        var applied = RemotePacket("teamModel", id: change.id, text: "3 位员工已设为 测试模型")
        applied.teamModel = .init(count: 3, engine: "test", modelID: "custom", label: "测试模型", pending: 1, revision: "b")
        try await write(applied)
        await switching.value
        precondition(!phone.switchingTeam && phone.teamModel == applied.teamModel && phone.switchError.isEmpty)
        precondition(phone.switchNotice == "3 位员工已设为 测试模型", "the Mac's answer is shown, so a switch never looks like nothing happened")
        var changed = RemotePacket("teamModel")
        changed.teamModel = .init(count: 3, engine: "test", modelID: nil, label: "默认", pending: 0, revision: "c")
        try await write(changed)
        try await until { phone.teamModel == changed.teamModel }
        // A member finishing work changes the revision in between: retry once against the new state.
        let raced = Task { await phone.switchTeam(engine: "test", modelID: "custom") }
        let first = try await read("switchTeam")
        var moved = RemotePacket("documentError", id: first.id, text: "团队设置已变化，请按最新列表重新选择。")
        moved.teamModel = .init(count: 3, engine: "test", modelID: nil, label: "默认", pending: 0, revision: "d")
        try await write(moved)
        let second = try await read("switchTeam")
        precondition(second.teamModel?.revision == "d" && second.modelID == "custom")
        var done = RemotePacket("teamModel", id: second.id, text: "已切换")
        done.teamModel = .init(count: 3, engine: "test", modelID: "custom", label: "测试模型", pending: 0, revision: "e")
        try await write(done)
        await raced.value
        precondition(phone.switchError.isEmpty && phone.teamModel?.revision == "e" && phone.switchNotice == "已切换")
        // A command that reached the Mac late gets one fresh try.
        let late = Task { await phone.switchTeam(engine: "test", modelID: nil) }
        let slow = try await read("switchTeam")
        try await write(.init("documentError", id: slow.id, text: "切换请求已过期或 Mac 暂不可用。"))
        let fresh = try await read("switchTeam")
        precondition(fresh.id != slow.id && fresh.ts >= slow.ts && fresh.modelID == nil)
        var settled = RemotePacket("teamModel", id: fresh.id, text: "已切换为默认")
        settled.teamModel = .init(count: 3, engine: "test", modelID: nil, label: "默认", pending: 0, revision: "f")
        try await write(settled)
        await late.value
        precondition(phone.switchError.isEmpty && phone.switchNotice == "已切换为默认")
        var again = RemotePacket("teamModel")
        again.teamModel = changed.teamModel
        try await write(again)
        try await until { phone.teamModel == changed.teamModel }
        let failed = Task { await phone.switchTeam(engine: "test", modelID: "custom") }
        let invalid = try await read("switchTeam")
        try await write(.init("documentError", id: invalid.id, text: "未登录"))
        await failed.value
        precondition(phone.switchError == "未登录" && phone.teamModel == changed.teamModel)
        print("PASS: team-wide switch ack, Mac push, failed change retains selection, desktop permission revoke")
        phone.drafts[""] = "群聊草稿"
        phone.select("r")
        precondition(phone.items.isEmpty && phone.drafts["r"] == nil)
        phone.drafts["r"] = "员工草稿"
        phone.select("")
        precondition(phone.loaded && phone.items.first?.x == "测试记录" && phone.drafts[""] == "群聊草稿")
        phone.select("r")
        precondition(phone.drafts["r"] == "员工草稿" && phone.items.isEmpty)
        let individual = try await read("history")
        precondition(individual.member == "r")
        try await phone.send("检查进度", to: "r")
        let task = try await read("task")
        precondition(task.engine == nil && task.modelID == nil)
        precondition(task.text == "检查进度" && task.member == "r")
        precondition(phone.echoes(for: "r") == ["检查进度"] && phone.echoes(for: "").isEmpty, "sent words show at once")
        precondition(phone.activities.first?.stage == "task" && phone.activities.first?.member == "r")
        try await write(.init("steps", id: task.id, member: "r", steps: [.init(k: "test", x: "测试中")]))
        try await until { phone.progress[task.id!]?.steps?.first?.x == "测试中" }
        precondition(phone.activities.first?.title(at: Date()).contains("正在工作") == true)
        // The reply as it is written: a whole copy, then only what is new; a piece that does not line up is dropped.
        func draft(_ text: String, at offset: Int) -> RemotePacket {
            var packet = RemotePacket("steps", id: task.id, member: "r", n: 1)
            packet.draft = text
            packet.draftAt = offset
            return packet
        }
        try await write(draft("第一段", at: 0))
        try await until { phone.liveDrafts(for: "r").first?.text == "第一段" }
        try await write(draft("错位", at: 99))
        try await write(draft("，接着写", at: "第一段".utf16.count))
        try await until { phone.liveDrafts(for: "r").first?.text == "第一段，接着写" }
        precondition(phone.liveDrafts(for: "").isEmpty && phone.progress[task.id!]?.steps?.first?.x == "测试中", "draft stays in its conversation, steps kept")
        try await write(.init("reply", id: task.id, member: "r", text: "完成", n: 0))
        try await until { phone.liveDrafts(for: "r").first?.finished == true }
        try await write(.init("asks", asks: [.init(id: "q", member: "r", name: "员工", text: "继续吗", options: ["继续"])]))
        try await until { phone.questions.count == 1 && phone.progress.isEmpty }
        try await write(.init("asks", asks: phone.questions + [.init(id: "skip", member: "r", name: "员工", text: "有误的问题", options: ["同意"])]))
        try await until { phone.questions.count == 2 }
        let skipping = Task { try await phone.dismissQuestion("skip") }
        let skip = try await read("dismissAsk")
        precondition(skip.ask == "skip" && skip.text == nil && phone.questions.count == 2)
        try await write(.init("dismissedAsk", id: skip.id, ask: skip.ask))
        try await skipping.value
        precondition(phone.questions.map(\.id) == ["q"] && phone.progress.isEmpty)
        print("PASS: skip only the selected question after confirmation, no answer or task")
        try await phone.send("继续", to: "r", answer: "q")
        let answer = try await read("answer")
        precondition(answer.ask == "q" && answer.text == "继续")
        try await write(.init("reply", id: answer.id, text: "收到"))
        try await until { phone.progress.isEmpty }
        try await phone.send("交给谁", to: "")
        let group = try await read("task")
        precondition(group.engine == nil && group.modelID == nil)
        print("PASS: device listing, encrypted frames, disconnect, model and quota, conversation isolation")
        try await write(.init("route", id: group.id, member: "r", text: group.text, name: "员工"))
        try await until { !phone.routes.isEmpty && phone.progress.isEmpty }
        try await phone.send("交给谁", to: "r", route: group.id)
        let routed = try await read("task")
        precondition(routed.member == "r" && phone.routes.isEmpty)
        // A refused task stays on screen with a one-tap resend under a fresh id.
        try await phone.send("再试一次", to: "r")
        let refused = try await read("task")
        try await write(.init("error", id: refused.id, text: "这条任务送到时已经过了 10 分钟，没有执行。"))
        try await until { phone.failed.first?.id == refused.id }
        precondition(phone.failed.first?.text == "再试一次" && phone.failed.first?.sameID == false && phone.progress[refused.id!] == nil)
        precondition(phone.notice.isEmpty, "the failure card speaks for itself")
        try await phone.resend(refused.id!)
        let retried = try await read("task")
        precondition(retried.id != refused.id && retried.text == "再试一次" && phone.failed.isEmpty)
        try await write(.init("reply", id: retried.id, member: "r", text: "好了", n: 0))
        try await until { phone.progress[retried.id!] == nil }
        // A task the Mac never picks up is offered again under the same id, so the Mac can drop a late copy.
        PhoneModel.unanswered = .milliseconds(300)
        try await phone.send("没人接", to: "r")
        let unheard = try await read("task")
        try await until { phone.failed.first?.id == unheard.id }
        precondition(phone.failed.first?.sameID == true && phone.progress[unheard.id!] == nil)
        try await phone.resend(unheard.id!)
        let again2 = try await read("task")
        precondition(again2.id == unheard.id && again2.ts >= unheard.ts)
        try await write(.init("accepted", id: unheard.id, text: "员工"))
        try await until { phone.progress[unheard.id!]?.t == "accepted" }
        try await Task.sleep(for: .milliseconds(450))
        precondition(phone.failed.isEmpty, "an accepted task is never marked failed")
        try await write(.init("reply", id: unheard.id, member: "r", text: "收到", n: 0))
        try await until { phone.progress[unheard.id!] == nil }
        phone.drafts["r"] = nil
        try await phone.send("改个字", to: "r")
        let edited = try await read("task")
        try await write(.init("error", id: edited.id, text: "未执行"))
        try await until { !phone.failed.isEmpty }
        phone.discard(edited.id!, edit: true)
        precondition(phone.failed.isEmpty && phone.drafts["r"] == "改个字")
        phone.drafts["r"] = nil
        PhoneModel.unanswered = .seconds(45)
        // A picture travels in relay-sized chunks, then the task names it by upload id.
        PhoneModel.uploadPace = .milliseconds(5)
        let picture = PhoneModel.PhoneMedia(name: "photo.jpg", data: Data((0..<60_000).map { UInt8($0 % 251) }), video: false, preview: nil)
        phone.attachments["r"] = [picture]
        let sending = Task { try await phone.send("", to: "r", media: [picture]) }
        var parts: [RemotePacket] = []
        while parts.reduce(0, { $0 + ($1.bytes?.count ?? 0) }) < 60_000 { parts.append(try await read("upload")) }
        precondition(parts.count == 3 && Set(parts.map(\.id)).count == 1 && parts.map(\.n) == [0, 28_000, 56_000])
        precondition(parts.allSatisfy { $0.total == 60_000 && $0.name == "photo.jpg" } && phone.attachments["r"] == nil)
        precondition(phone.activities.contains { $0.stage == "upload" }, "upload shows its own progress")
        try await write(.init("uploaded", id: parts[0].id))
        let pictured = try await read("task")
        try await sending.value
        precondition(pictured.attachments == [parts[0].id!] && pictured.text == "请看附件。")
        precondition(phone.echoes(for: "r").last?.hasSuffix("📎 1 张图片") == true)
        try await write(.init("reply", id: pictured.id, member: "r", text: "看到了", n: 0))
        try await until { phone.progress[pictured.id!] == nil }
        // An upload the Mac refuses keeps the picture for a retry.
        let refusing = Task { try await phone.send("再看", to: "r", media: [picture]) }
        var bad: [RemotePacket] = []
        while bad.reduce(0, { $0 + ($1.bytes?.count ?? 0) }) < 60_000 { bad.append(try await read("upload")) }
        try await write(.init("documentError", id: bad[0].id, text: "图片损坏或分辨率过大。"))
        try await refusing.value
        try await until { phone.failed.first?.media == [picture] }
        precondition(phone.failed.first?.reason == "图片损坏或分辨率过大。")
        phone.discard(phone.failed.first!.id, edit: true)
        precondition(phone.attachments["r"] == [picture] && phone.drafts["r"] == "再看")
        phone.attachments["r"] = nil; phone.drafts["r"] = nil
        // Media in a message comes back by event id and index, once, then from memory.
        let fetch = Task { try await phone.media("event-1", index: 1) }
        let asked = try await read("media")
        precondition(asked.ev == "event-1" && asked.n == 1)
        var piece = RemotePacket("chunk", id: asked.id, name: "picture.jpg", n: 0)
        piece.bytes = Data([1, 2, 3]); piece.total = 3
        try await write(piece)
        let got = try await fetch.value
        precondition(got.data == Data([1, 2, 3]) && got.name == "picture.jpg")
        let again3 = try await phone.media("event-1", index: 1)
        precondition(again3.data == got.data, "second look comes from memory")
        print("PASS: pictures upload in chunks, refused uploads keep the file, message media fetch and cache")
        print("PASS: failed messages resend, Mac-held ids reused, edit puts words back")
        poll.cancel()
        phone.pause()
        await poll.value
        precondition(!phone.online && phone.lastReport?.content.data == raw && phone.firstPage != nil)
        let restored = make()
        poll = Task { await restored.listen() }
        _ = try await read("hello")
        _ = try await read("history")
        try await until { restored.online && restored.paired }
        restored.providers = [provider]
        restored.deviceSnapshot = devices
        restored.firstPage = result
        try await mac.unlink(peer.id)
        try await until { !restored.paired && stored?.pin == nil }
        poll.cancel()
        precondition(restored.firstPage == nil && restored.deviceSnapshot == nil && restored.providers.isEmpty)
        try await restored.logout()
        precondition(stored == nil)
        print("PASS: iPhone login, scan, confirmation, roster, history, dispatch, steps, answer, routing, reconnect, revoke and logout")
    }
}

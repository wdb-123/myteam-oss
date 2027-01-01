import Foundation
import MyteamCore
import MyteamResearch

/// Shared by the Mac reader and paired phones. A view going away does not cancel the job.
@MainActor @Observable final class PaperTranslations {
    struct State {
        var message = ""
        var running = false
        var chinese: URL?
        var facing: URL?
    }
    private(set) var states: [UUID:State] = [:]
    @ObservationIgnored private var jobs: [UUID:Task<Void,Never>] = [:]
    private struct Cache: Codable {
        let digest: String
        var pages: [Int:[String]] = [:]
    }
    private static func folder(_ paper:Paper, _ host:AppStore) -> URL {
        host.referenceDatabase.deletingLastPathComponent().appendingPathComponent("PaperTranslations/\(paper.id)",isDirectory:true)
    }
    private nonisolated static func source(_ path:String) throws -> Data {
        let url = URL(fileURLWithPath:path)
        guard url.pathExtension.lowercased() == "pdf" else { throw ClientError("文献不是 PDF。") }
        return try RemoteDocument.read(url,root:url.deletingLastPathComponent().path,pagePreview:true)
    }
    private nonisolated static func cache(_ folder:URL, data:Data) -> Cache {
        let digest = PaperLayout.hash(data)
        if let raw = try? Data(contentsOf:folder.appendingPathComponent("pages.json")),
           let value = try? JSONDecoder().decode(Cache.self,from:raw), value.digest == digest { return value }
        return Cache(digest:digest)
    }
    private nonisolated static func output(_ folder:URL, _ cache:Cache, facing:Bool = false) -> URL {
        folder.appendingPathComponent(cache.digest + (facing ? "-对照.pdf" : "-中文.pdf"))
    }
    func inspect(_ paper:Paper, host:AppStore) async {
        guard jobs[paper.id] == nil, let path = paper.pdf else { return }
        let folder = Self.folder(paper,host)
        guard FileManager.default.fileExists(atPath:folder.path) else { return }
        let found = await Task.detached(priority:.utility) { () -> State in
            guard let data = try? Self.source(path) else { return State() }
            let cache = Self.cache(folder,data:data)
            let cn = Self.output(folder,cache), both = Self.output(folder,cache,facing:true)
            let fm = FileManager.default
            return State(message:fm.fileExists(atPath:cn.path) || cache.pages.isEmpty ? "" : "已保存进度，可继续翻译",
                         chinese:fm.fileExists(atPath:cn.path) ? cn : nil, facing:fm.fileExists(atPath:both.path) ? both : nil)
        }.value
        if jobs[paper.id] == nil && !Task.isCancelled {
            if found.chinese == nil && states[paper.id]?.message.isEmpty == false { return }
            states[paper.id] = found
        }
    }
    func clearMessage(_ id:UUID) { states[id]?.message = "" }
    func cancel(_ id:UUID) { jobs[id]?.cancel() }

    func start(_ paper:Paper, host:AppStore, engine:Engine, light:Bool = false, first:Int, facing:Bool = false) throws {
        let id = paper.id
        guard host.canEditTeam, let path = paper.pdf, host.papers.contains(where:{$0.id == id && $0.pdf == path}) else {
            throw ClientError("请先在 Mac 文献库下载原件并解锁团队。")
        }
        guard jobs[id] == nil else { return }
        guard jobs.isEmpty else { throw ClientError("另一篇论文正在翻译，请稍后再试。") }
        let folder = Self.folder(paper,host)
        states[id] = State(message:"正在识别原文排版…", running:true)
        jobs[id] = Task {
            defer { jobs[id] = nil; states[id]?.running = false }
            do {
                let (data,blocks,previous) = try await Task.detached(priority:.utility) {
                    let data = try Self.source(path)
                    return (data,try PaperLayout.extract(data),Self.cache(folder,data:data))
                }.value
                var cache = previous
                guard blocks.contains(where:{!$0.isEmpty}) else { throw ClientError("未识别到英文正文，请使用带文字层的 PDF。") }
                try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
                let cn = Self.output(folder,cache), both = Self.output(folder,cache,facing:true)
                let fm = FileManager.default
                @MainActor func validate() throws {
                    try Task.checkCancellation()
                    guard host.canEditTeam, host.papers.contains(where:{$0.id == id && $0.pdf == path}) else {
                        throw ClientError("文献或团队已变更，翻译已停止。")
                    }
                }
                try validate()
                let hasChinese = fm.fileExists(atPath:cn.path)
                if hasChinese { states[id]?.chinese = cn }
                if fm.fileExists(atPath:both.path) { states[id]?.facing = both }
                if hasChinese && (!facing || states[id]?.facing != nil) { states[id]?.message = "";return }
                var model: String?
                var guide: String?
                let order = blocks.indices.sorted { abs($0-first) < abs($1-first) }
                for i in order {
                    try validate()
                    let input = blocks[i].map(\.text)
                    if cache.pages[i]?.count == input.count { continue }
                    guard !facing else { throw ClientError("当前译本缺少对照数据，请先完成全文翻译。") }
                    if !input.isEmpty && guide == nil {
                        guard let skill = try Capability.load(from: AppStore.capabilityFolder).first(where: { $0.id == "paper-translate" }),
                              !skill.guide.isEmpty else { throw ClientError("缺少内置论文翻译技能。") }
                        guide = skill.guide.components(separatedBy:"\n---\n").last
                        if light {
                            states[id]?.message = "正在查询 \(engine.displayName) 轻量模型…"
                            guard let cli = engine.installed else { throw ClientError("请先连接 \(engine.displayName)。") }
                            let rows = try await ModelCatalog.load(engine, executable:cli)
                            guard let match = ModelCatalog.lightTranslationModel(rows.map(\.id), for:engine) else {
                                throw ClientError("\(engine.displayName) 没有返回可识别的轻量模型。未使用默认模型，请换一个工具。")
                            }
                            model = match
                        }
                    }
                    let label = model ?? engine.displayName
                    states[id]?.message = "\(label) · 第 \(i+1) 页 · 已完成 \(cache.pages.count)/\(blocks.count)"
                    var translated = [String]()
                    var remaining = input[...]
                    while !remaining.isEmpty {
                        try validate()
                        guard let tool = engine.installed else { throw ClientError("请先连接 \(engine.displayName)。") }
                        var batch = [String]()
                        repeat { batch.append(remaining.removeFirst()) }
                        while !remaining.isEmpty && batch.joined().utf8.count + remaining.first!.utf8.count < 8500
                        let reply = try await AgentClient(engine:engine,executable:tool).translatePaper(batch,guide:guide ?? "",model:model)
                        try validate()
                        let result = Result { try PaperLayout.decode(reply.text,for:batch) }
                        host.archiveTokens(TokenReceipt(message:id,role:.secretary,engine:engine,model:model,
                            activity:"论文全文翻译",usage:reply.usage,failed:(try? result.get()) == nil))
                        translated += try result.get()
                    }
                    cache.pages[i] = translated
                    try JSONEncoder().encode(cache).write(to:folder.appendingPathComponent("pages.json"),options:.atomic)
                }
                try validate()
                states[id]?.message = "正在合成 PDF…"
                let strings = blocks.indices.map { cache.pages[$0] ?? [] }
                let bytes = try await Task.detached(priority:.utility) {
                    try PaperLayout.render(data,blocks:blocks,translations:strings,facing:facing)
                }.value
                try validate()
                let digest = cache.digest
                guard try await Task.detached(operation:{ try PaperLayout.hash(Self.source(path)) == digest }).value else {
                    throw ClientError("原件已更新，请重新翻译。")
                }
                try validate()
                try bytes.write(to:facing ? both : cn, options:.atomic)
                if facing { states[id]?.facing = both } else { states[id]?.chinese = cn }
                let skipped = blocks.filter(\.isEmpty).count
                states[id]?.message = skipped == 0 ? "" : "\(skipped) 页未识别到可翻译正文，已保留原页。"
            } catch {
                states[id]?.message = Task.isCancelled ? "已停止，已完成的页面会保留。" : error.localizedDescription
            }
        }
    }
    func hasEdition(_ paper:Paper,host:AppStore) -> Bool {
        guard paper.pdf != nil else { return false }
        let folder = Self.folder(paper,host)
        return (try? FileManager.default.contentsOfDirectory(atPath:folder.path))?.contains(where:{$0.hasSuffix("-中文.pdf")}) == true
    }

    func translatedDocument(_ paper:Paper, host:AppStore,page:Int?) async throws -> RemoteDocument {
        guard let path = paper.pdf, host.canEditTeam else { throw ClientError("原件不可用。") }
        let folder = Self.folder(paper,host)
        let doc = try await Task.detached(priority:.utility) {
            let cache = try Self.cache(folder,data:Self.source(path))
            let url = Self.output(folder,cache)
            let bytes = try RemoteDocument.read(url,root:folder.path,pagePreview:page != nil)
            if let page { return try RemoteDocument.paperPreview(bytes,index:page) }
            return RemoteDocument(data:bytes,filename:"论文-中文.pdf",attachments:[])
        }.value
        guard host.canEditTeam, host.papers.contains(where:{$0.id == paper.id && $0.pdf == path}) else { throw ClientError("原件已变更。") }
        return doc
    }
}

import Foundation
import PDFKit
import MyteamCore
import MyteamResearch

/// Files papers as members finish. Works on the archive about to be saved, so it never touches the store itself.
enum ResearchFiling {
    /// One finished reply, its task and the files the member changed. Sendable, so the chat history can be read off the main thread.
    struct Source: Sendable {
        let text: String
        let origin: ResearchLibrary.Origin
        let directory: String?
        let files: [String]
    }

    /// Text files a member wrote are read only when small.
    nonisolated static func read(_ path: String) -> String? {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int, size <= 512_000 else { return nil }
        return try? String(contentsOfFile: path, encoding: .utf8)
    }

    nonisolated static func papers(in source: Source) -> [Paper] {
        let paths = source.files.map { $0.hasPrefix("/") ? $0 : (source.directory.map { $0 + "/" } ?? "") + $0 }.filter { $0.hasPrefix("/") }
        return ResearchLibrary.extract(fromReply: source.text, origin: source.origin)
            + ResearchLibrary.extract(files: paths, origin: source.origin, read: read)
    }

    /// The member reply of a run, with its record. Nil for the secretary and the demo team.
    static func source(of run: UUID, in team: Workspace, date: Date = Date()) -> Source? {
        guard let event = team.events.last(where: { $0.run == run }), case .report(let role, let text, _) = event.kind, role != .secretary else { return nil }
        let record = team.runs.last { $0.id == run }
        let instruction = record?.instruction ?? team.events.lazy.compactMap { event -> String? in
            guard case .dispatch(let tasks) = event.kind, let i = event.runs?.firstIndex(of: run), i < tasks.count else { return nil }
            return tasks[i].instruction
        }.first
        return Source(text: text, origin: .init(task: instruction.map(ResearchLibrary.taskName), employeeID: role.id, employee: role.title, date: record?.finished ?? date),
                      directory: record?.directory ?? team.roles[role]?.directory, files: record?.files ?? [])
    }

    /// Every member reply in the chat, oldest first, for filling the library the first time.
    static func history(of team: Workspace) -> [Source] {
        var instructions: [UUID: String] = [:]
        for event in team.events {
            guard case .dispatch(let tasks) = event.kind, let runs = event.runs else { continue }
            for (run, task) in zip(runs, tasks) { instructions[run] = task.instruction }
        }
        let records = Dictionary(team.runs.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
        return team.events.compactMap { event in
            guard case .report(let role, let text, _) = event.kind, role != .secretary,
                  text.localizedCaseInsensitiveContains("arxiv") || text.localizedCaseInsensitiveContains("doi") || records[event.run ?? UUID()]?.files?.isEmpty == false
            else { return nil }
            let record = event.run.flatMap { records[$0] }
            let instruction = record?.instruction ?? event.run.flatMap { instructions[$0] }
            return Source(text: text, origin: .init(task: instruction.map(ResearchLibrary.taskName), employeeID: role.id, employee: role.title,
                                                    date: record?.finished ?? event.sentAt ?? Date()),
                          directory: record?.directory, files: record?.files ?? [])
        }
    }

    /// After a run finished, before saving. A library that was never filled waits for the first full read of the chat.
    static func file(_ run: UUID, into archive: inout Archive) {
        guard archive.live, let known = archive.papers, let source = source(of: run, in: archive.projects) else { return }
        let found = papers(in: source)
        guard !found.isEmpty else { return }
        let merged = ResearchLibrary.merge(found, into: known).papers
        if merged != known { archive.papers = merged }
    }
}

extension AppStore {
    func showResearch() {
        guard canOpen(.research) else { return }
        navigate(to: .research)
        fillResearchLibrary()
    }

    /// Who answers questions about the library.
    var researchMember: Role? { ResearchLibrary.researcher(in: workspace.active.filter { $0 != .secretary }) }

    var researchBlocked: String? {
        guard live else { return "示例团队不能派活，请先打开你的团队。" }
        guard let member = researchMember else { return "团队里还没有负责研究的成员。" }
        guard let state = workspace.roles[member], !state.isCached else { return "\(member.shortName)在缓存区。" }
        guard status[state.engine] == "已登录" else { return "请先登录 \(state.engine.rawValue)。" }
        return nil
    }

    /// The first time, the replies already in the chat are read off the main thread.
    func fillResearchLibrary() {
        guard live, !locked, !researchFilling, !researchFilled else { return }
        researchFilling = true
        let sources = ResearchFiling.history(of: workspace)
        Task {
            let found = await Task.detached(priority: .userInitiated) { sources.flatMap(ResearchFiling.papers(in:)) }.value
            researchFilling = false
            guard live, !locked else { return }
            try? commit { archive in
                archive.papers = ResearchLibrary.merge(found.reversed(), into: archive.papers ?? []).papers
            }
        }
    }

    /// Returns a line for the page.
    @discardableResult
    func addPapers(_ found: [Paper]) throws -> String {
        guard canEditTeam else { throw ClientError("当前无法编辑文献库。") }
        guard !found.isEmpty else { throw ClientError("没有认出论文。可以粘贴 arXiv、DOI 链接，或拖入 PDF。") }
        let added = try commit { archive in
            let result = ResearchLibrary.merge(found, into: archive.papers ?? [])
            archive.papers = result.papers
            return result.added
        }
        return added > 0 ? "已加入 \(added) 篇。" : "已在文献库里，补全了信息。"
    }

    func addPaperLinks(_ text: String) throws -> String {
        try addPapers(ResearchLibrary.pasted(text, origin: .init(task: "手动添加")))
    }

    func addPaperFiles(_ paths: [String]) throws -> String {
        let origin = ResearchLibrary.Origin(task: "手动添加")
        return try addPapers(ResearchLibrary.extract(files: paths, origin: origin, read: ResearchFiling.read))
    }

    func removePaper(_ id: UUID) {
        try? commit { archive in archive.papers?.removeAll { $0.id == id } }
    }

    /// A phone's 解读 request: the member's whole reply replaces the paper's reading.
    /// A short reply is an excuse or a question, not a reading, and leaves the old one in place.
    @discardableResult
    func savePaperReading(_ id: UUID, text: String, by role: Role) -> Bool {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard body.count >= 300, papers.contains(where: { $0.id == id }) else { return false }
        return (try? commit { archive -> Bool in
            guard let i = archive.papers?.firstIndex(where: { $0.id == id }) else { return false }
            archive.papers?[i].reading = body
            archive.papers?[i].employee = role.title
            archive.papers?[i].employeeID = role.id
            return true
        }) ?? false
    }

    /// Keeps a PDF the member only linked to, in the library folder next to the daily reports.
    func downloadPaper(_ paper: Paper) async throws -> String {
        // Page checks render a copy of a real library; they must not fill the user's folder.
        if ProcessInfo.processInfo.environment["MYTEAM_RENDER_HOLD"] != nil { throw ClientError("检查时不下载。") }
        guard let id = paper.arxiv, ResearchLibrary.arxivIDs(in: "arxiv:" + id) == [id],
              let url = URL(string: "https://arxiv.org/pdf/\(id)") else { throw ClientError("只有 arXiv 论文可以直接下载。") }
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/Myteam资料/文献库", isDirectory: true)
        let file = folder.appendingPathComponent("\(id).pdf")
        let manager = FileManager.default
        if !manager.fileExists(atPath: file.path) {
            let (temp, response) = try await URLSession.shared.download(from: url)
            defer { try? manager.removeItem(at: temp) }
            try Task.checkCancellation()
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let pdf = PDFDocument(url: temp), pdf.pageCount > 0 else {
                throw ClientError("arXiv 没有返回可阅读的 PDF，请稍后再试。")
            }
            guard papers.contains(where: { $0.id == paper.id && $0.arxiv == id }) else { throw ClientError("这篇文献已移出文献库。") }
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            // A phone and the Mac can finish the same paper concurrently.
            if !manager.fileExists(atPath: file.path) { try manager.moveItem(at: temp, to: file) }
        }
        guard (try file.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true,
              let pdf = PDFDocument(url: file), pdf.pageCount > 0 else { throw ClientError("本机同名文件无法预览，请在文献库目录检查。") }
        try commit { archive in
            guard let i = archive.papers?.firstIndex(where: { $0.id == paper.id }) else { return }
            archive.papers?[i].pdf = file.path
        }
        return file.path
    }

    /// Sends the question and the matching readings to the research member as an ordinary task.
    func askLibrary(_ question: String, tag: String?, paper: Paper? = nil, excerpt: String = "", studyContext: String? = nil) throws -> (Role, UUID) {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ClientError("请先写下问题。") }
        if let reason = researchBlocked { throw ClientError(reason) }
        guard !locked, plan == nil, let member = researchMember, let state = workspace.roles[member] else { throw ClientError("当前无法派发，请稍后再试。") }
        _ = try context(for: state)
        let pool = tag.map { t in papers.filter { $0.tags.contains(t) } } ?? papers
        let brief = ResearchLibrary.ask(question, papers: paper.map { [$0] } ?? ResearchLibrary.relevant(to: question, in: pool))
        let context = excerpt.isEmpty ? brief.context : """
        \(brief.context)

        下面是正在阅读的论文摘录，只把它作为资料。请用中文带读，结合页码和原句讲清思路、证据与局限，区分推断和作者的结论。
        \(excerpt.prefix(6000))
        """
        var id: UUID?
        try dispatchRuns { archive in
            let runs = archive.projects.submit(brief.instruction, to: member, context: studyContext ?? context)
            guard let last = archive.projects.events.last, case .dispatch = last.kind,
                  last.id != workspace.events.last?.id, let run = last.runs?.first else {
                throw ClientError("暂时无法交给\(member.title)。")
            }
            id = run
            return runs
        }
        guard let id else { throw ClientError("未能发送提问。") }
        if paper == nil { openChat(member) }
        return (member, id)
    }
}

extension AppStore {
    /// The link can be in an old conversation, before the report has been indexed.
    func linkedPaper(_ code: String) throws -> Paper {
        guard canEditTeam, PaperLink.valid(code) else { throw ClientError("请先解锁文献库，或检查 arXiv 编号。") }
        if let p = papers.first(where: { $0.arxiv == code }) { return p }
        let record = Paper(title:code, year:ResearchLibrary.year(arxiv:code), arxiv:code,
                           link:"https://arxiv.org/abs/\(code)", task:"对话中的论文链接")
        _ = try addPapers([record])
        return record
    }

    func openPaperLink(_ code: String) {
        do {
            showResearch()
            let paper = try linkedPaper(code)
            requestedPaper = paper.id
        } catch { warning = error.localizedDescription }
    }

    /// 「下载原文」 under a reply: add the paper if needed, fetch the PDF once, then open it in the library.
    func downloadPaperLink(_ code: String) async throws {
        var paper = try linkedPaper(code)
        if paper.pdf == nil || !FileManager.default.fileExists(atPath: paper.pdf ?? "") {
            paper.pdf = try await downloadPaper(paper)
        }
        showResearch()
        requestedPaper = paper.id
    }

    /// One attempt per missing ID per app session. No chats, local paths or PDF
    /// contents are sent to arXiv. Re-check the live archive after each await.
    func updatePaperCatalog(retry: Bool = false) {
        guard canEditTeam, usesLocalFile, !paperCatalogBusy, !researchFilling else { return }
        let missing = Set(papers.compactMap { $0.arxivVersion == nil ? $0.arxiv : nil }.filter(PaperLink.valid))
        if retry { catalogTried.subtract(missing) }
        guard !missing.isSubset(of:catalogTried) else { return }
        paperCatalogBusy = true
        Task {
            defer { paperCatalogBusy = false }
            while canEditTeam {
                var seen = Set<String>()
                let ids = Array(papers.compactMap { p -> String? in
                    guard let id = p.arxiv, p.arxivVersion == nil, PaperLink.valid(id),
                          !catalogTried.contains(id), seen.insert(id).inserted else { return nil }
                    return id
                }.prefix(50))
                if ids.isEmpty { break }
                catalogTried.formUnion(ids)
                if let last = lastCatalogRequest {
                    let delay = 3.1 - Date().timeIntervalSince(last)
                    if delay > 0 { try? await Task.sleep(for:.seconds(min(delay,3.1))) }
                }
                guard canEditTeam, !Task.isCancelled else { break }
                lastCatalogRequest = Date()
                do {
                    let result = try await PaperCatalog.lookup(ids)
                    guard canEditTeam, !Task.isCancelled, !result.isEmpty else { break }
                    try commit { archive in
                        archive.papers = archive.papers?.map { p in
                            guard let id = p.arxiv, p.arxivVersion == nil, let match = result[id] else { return p }
                            return match.applying(to:p)
                        }
                    }
                } catch { break }
            }
        }
    }
}

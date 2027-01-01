import Foundation
import PDFKit
import AppKit
import MyteamCore
import MyteamResearch

/// Prints what the library would file from markdown files, e.g. a copy of a daily report. Reads only.
func printResearchExtraction(_ paths: [String]) throws {
    for path in paths {
        let found = ResearchLibrary.extract(fromReply: try String(contentsOfFile: path, encoding: .utf8), origin: .init(task: ResearchLibrary.taskName(path)))
        print("== \(URL(fileURLWithPath: path).lastPathComponent): \(found.count)")
        for paper in found { print("  \(paper.arxiv ?? paper.doi ?? "-") | \(paper.title) | \(paper.tags.joined(separator: ",")) | reading \(paper.reading.count)") }
    }
}

/// A daily report in the shape the research member writes: an overview table, then one section per paper.
let researchReport = """
本周筛选出 3 篇值得关注的 VLA 新论文，最推荐 **ForceSteer**。

# VLA 最新论文日报｜2026-12-24

## 一、本周论文推荐排行

| 推荐 | 论文 | 发布日期 | 核心方向 | 链接 |
|---|---|---|---|---|
| 1 | ForceSteer | 12-22 | 力反馈、精密插接 | [PDF](https://arxiv.org/pdf/2612.37085) |
| 2 | PlanSpan | 12-22 | 动态动作块长度 | [PDF](https://arxiv.org/pdf/2612.30001v2) |
| 3 | COMET | 12-22 | 环境变化泛化、干扰物 | [PDF](https://arxiv.org/pdf/2612.30002) |

# 二、重点论文精读

## 01. ForceSteer —— 让机器人根据受力情况调整插入动作

**ForceSteer: Force-Guided Noise and Compliance Steering for Real-World VLA Reinforcement Learning**

作者：Alice Wang, Bob Li

[论文原文](https://arxiv.org/abs/2612.37085) · [下载 PDF](https://arxiv.org/pdf/2612.37085)

### 解决什么问题

插接任务需要力反馈。对比 [π0.5](https://arxiv.org/abs/2504.16054) 的基线。

```text
## 不是标题 https://arxiv.org/abs/2601.00001
```

## 02. PlanSpan —— 动作块该多长

[论文原文](https://arxiv.org/abs/2612.30001v2)

### 核心方法

按场景动态选择动作块长度，减少等待。
"""

@MainActor func checkResearchLibrary() throws {
    let sample = NSMutableData()
    var pageRect = CGRect(x:0,y:0,width:600,height:800)
    let sink = CGDataConsumer(data:sample)!
    let context = CGContext(consumer:sink,mediaBox:&pageRect,nil)!
    context.beginPDFPage(nil)
    for x in [45,315] {
        context.textPosition = CGPoint(x:x,y:530)
        let line = NSAttributedString(string:"The quick brown fox jumps over the lazy dog.",attributes:[.font:NSFont.systemFont(ofSize:10)])
        CTLineDraw(CTLineCreateWithAttributedString(line),context)
    }
    context.endPDFPage(); context.closePDF()
    let data = sample as Data
    let layout = try PaperLayout.extract(data)
    expect(layout.count == 1 && layout[0].count == 2,"translation keeps adjacent columns separate")
    let paragraphs = layout[0].map(\.text)
    let chinese = try PaperLayout.decode(#"["左栏正文","右栏文字"]"#,for:paragraphs)
    expect((try? PaperLayout.decode("[]",for:paragraphs)) == nil,"translation rejects missing paragraphs")
    for facing in [false,true] {
        let result = try PaperLayout.render(data,blocks:layout,translations:[chinese],facing:facing)
        let page = PDFDocument(data:result)?.page(at:0)
        expect(page?.bounds(for:.mediaBox).width == (facing ? 1200 : 600),"translation sheet width")
        expect(page?.string?.contains("左栏正文") == true,"translated text is embedded")
    }
    expect(sample as Data == data,"translation leaves original untouched")

    for path in ["abs/2601.12345","pdf/2601.12345v2.pdf","html/2601.12345v1#S2"] {
        expect(PaperLink.identifier(URL(string:"https://arxiv.org/" + path)!) == "2601.12345","canonical paper link " + path)
    }
    for other in ["https://notarxiv.org/pdf/2601.12345", "https://arxiv.org.evil.com/abs/2601.12345","https://arxiv.org/abs/2601.12345/other"] {
        expect(PaperLink.identifier(URL(string:other)!) == nil,"only paper URLs are handled")
    }
    let feed = """
    <feed xmlns="http://www.w3.org/2005/Atom" xmlns:a="http://arxiv.org/schemas/atom">
      <entry><id>http://arxiv.org/abs/2601.99999v1</id><title>Other</title></entry>
      <entry><id>http://arxiv.org/abs/2601.12345v2</id><title>Sense: Tactile &amp;
      Vision</title><author><name>A. Author</name></author><summary>Robot learning</summary>
      <category term="cs.CV"/><a:primary_category term="cs.RO"/></entry>
    </feed>
    """
    let records = try PaperCatalog.parse(Data(feed.utf8), requested:["2601.12345"])
    let paperBefore = Paper(title:"旧简称",arxiv:"2601.12345",pdf:"/work/old.pdf",reading:"原解读")
    let enriched = records["2601.12345"]!.applying(to:paperBefore)
    expect(records.count == 1 && enriched.title == "Sense: Tactile & Vision" && enriched.authors == ["A. Author"] && enriched.topic == "触觉与力控" && enriched.subjects == ["cs.RO","cs.CV"],"use only matched arXiv entries, distinguish primary subject and topic")
    expect(enriched.id == paperBefore.id && enriched.pdf == paperBefore.pdf && enriched.reading == paperBefore.reading && ResearchLibrary.filter([enriched], tag:nil, query:"旧简称").count == 1, "catalog keeps annotations, local copy, aliases and readings")
    let noisy = Paper(title:enriched.title + " 无关标题",arxiv:"2601.12345",tags:["不相关"])
    expect(ResearchLibrary.merge([noisy], into:[enriched]).papers == [enriched],"subsequent filing cannot overwrite original metadata")

    let day = Date(timeIntervalSince1970: 1_798_000_000)
    let origin = ResearchLibrary.Origin(task: ResearchLibrary.taskName("每日任务「你搜 VLA 的模型最新论文」 你帮我每天搜一下"), employeeID: "r", employee: "算法研究-阿研", date: day)
    expect(origin.task == "你搜 VLA 的模型最新论文", "task name comes from the daily task title")
    expect(ResearchLibrary.taskName("你看看coordi-pi吧 ，详读这篇论文的方法和改造思路") == "你看看coordi-pi吧 ，详读这篇论文的方法和改造思路", "a chat task keeps its first line")

    // Extraction from a reply: sections with one paper in their first lines are readings; table rows are entries.
    let found = ResearchLibrary.extract(fromReply: researchReport, origin: origin)
    let byID = Dictionary(found.compactMap { p in p.arxiv.map { ($0, p) } }, uniquingKeysWith: { a, _ in a })
    expect(found.count == 3, "three papers in the report, got \(found.map { $0.arxiv ?? $0.title })")
    expect(byID["2601.00001"] == nil && byID["2504.16054"] == nil, "a link inside code or a cited baseline is not a paper of the report")
    let steer = byID["2612.37085"]
    expect(steer?.title == "ForceSteer: Force-Guided Noise and Compliance Steering for Real-World VLA Reinforcement Learning", "full title from the bold line: \(steer?.title ?? "-")")
    expect(steer?.reading.hasPrefix("## 01. ForceSteer") == true && steer?.reading.contains("### 解决什么问题") == true && steer?.reading.contains("## 02.") == false,
           "the reading is the paper's section with its sub-sections only")
    expect(steer?.authors == ["Alice Wang", "Bob Li"] && steer?.year == 2026 && steer?.link == "https://arxiv.org/abs/2612.37085", "authors, year and link")
    expect(steer?.tags.contains("VLA") == true && steer?.tags.contains("触觉/力控") == true && steer?.task == "你搜 VLA 的模型最新论文" && steer?.added == day, "tags, task and date")
    expect(byID["2612.30001"]?.title == "PlanSpan" && byID["2612.30001"]?.reading.contains("动态选择") == true, "a version suffix is dropped and the short name stands as title")
    expect(byID["2612.30002"]?.title == "COMET" && byID["2612.30002"]?.reading.isEmpty == true, "a table row becomes an entry without a reading")

    let linked = ResearchLibrary.extract(fromReply: "| 论文 | 方向 |\n|---|---|\n| [GRAM](https://arxiv.org/abs/2612.40603) · [PDF](https://arxiv.org/pdf/2612.40603) | 抓取 |\n| DyQ-VLA [2603.07904](https://export.arxiv.org/abs/2603.07904) | 量化 |", origin: origin)
    expect(linked.map(\.title) == ["GRAM", "DyQ-VLA"], "link markup is dropped from table titles: \(linked.map(\.title))")
    expect(ResearchLibrary.tags(for: "reinforcement learning for VLA") == ["VLA", "强化学习"], "reinforcement is not force control")

    // An answer about one page or figure of a paper is filed, but never as the paper's 解读.
    let pageOrigin = ResearchLibrary.Origin(task: ResearchLibrary.taskName("带读论文《Auriga-Atom》第 2 页。\n讲清这张图"), employeeID: "r", employee: "算法研究-阿研", date: day)
    let figureAnswer = "# Auriga-Atom 第 2 页图 1 带读\n\n结论：(a) 讲结构。[论文](https://arxiv.org/abs/2612.40608) 图 1 有四层控制。\n\n" + String(repeating: "详细解释。", count: 200)
    let paged = ResearchLibrary.extract(fromReply: figureAnswer, origin: pageOrigin)
    expect(paged.count == 1 && paged.first?.arxiv == "2612.40608" && paged.first?.reading.isEmpty == true, "a page answer is not the paper's reading: \(paged.map(\.reading.count))")
    var ownReading = paged[0]; ownReading.reading = "## 解读\n\n原来的整篇解读。"
    expect(ResearchLibrary.merge(paged, into: [ownReading]).papers.first?.reading == ownReading.reading, "the paper keeps its own 解读")
    expect(ResearchLibrary.extract(fromReply: figureAnswer, origin: origin).first?.reading.isEmpty == false, "the same text from another task is still a reading")

    // A reply about one paper is its reading; a reply with no paper files nothing.
    let single = "# Coordi-π 精读：方法与改造思路\n\n## 结论\n\n改动很小。[论文](https://arxiv.org/html/2610.19753v1) 第 5 页，[PDF](https://arxiv.org/pdf/2610.19753#page=5)。"
    let one = ResearchLibrary.extract(fromReply: single, origin: origin)
    expect(one.count == 1 && one.first?.arxiv == "2610.19753" && one.first?.title == "Coordi-π" && one.first?.reading == single, "a single-paper reply: \(one.map(\.title))")
    expect(ResearchLibrary.extract(fromReply: "今日无新财报。来源：[SEC](https://www.sec.gov/edgar/search/)", origin: origin).isEmpty, "no paper, nothing filed")
    let doi = ResearchLibrary.extract(fromReply: "## AlphaFold 3\n\n见 https://doi.org/10.1038/s41586-024-07487-w 。\n\n蛋白结构预测。", origin: origin)
    expect(doi.first?.doi == "10.1038/s41586-024-07487-w" && doi.first?.tags.contains("AI4S") == true, "a DOI paper: \(doi.map { $0.doi ?? "-" })")

    // Files a member wrote: a PDF named by its id and the markdown reading of it come together.
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("myteam-research-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let pdf = folder.appendingPathComponent("2612.37085v1.pdf").path, note = folder.appendingPathComponent("ForceSteer 解读.md").path
    try Data("%PDF-1.4".utf8).write(to: URL(fileURLWithPath: pdf))
    try researchReport.write(toFile: note, atomically: true, encoding: .utf8)
    let files = ResearchLibrary.extract(files: [pdf, note, folder.appendingPathComponent("run.log").path], origin: origin) { try? String(contentsOfFile: $0, encoding: .utf8) }
    let filed = ResearchLibrary.merge(files, into: []).papers
    expect(filed.count == 3, "PDF and reading of the same paper are one entry: \(filed.map(\.title))")
    let local = filed.first { $0.arxiv == "2612.37085" }
    expect(local?.pdf == pdf && local?.reading.contains("### 解决什么问题") == true && local?.title.hasPrefix("ForceSteer:") == true, "the entry keeps the local PDF and the reading")

    // Dedupe: arXiv id, then DOI, then title; a longer reading wins, the first task and date stay.
    var known = ResearchLibrary.merge(found, into: []).papers
    let later = Paper(title: "forcesteer: force-guided noise and compliance steering for real-world VLA reinforcement learning", arxiv: "2612.37085",
                      tags: ["强化学习"], reading: String(repeating: "精读。", count: 2000), added: day.addingTimeInterval(86_400), task: "精读 ForceSteer")
    var merged = ResearchLibrary.merge([later, Paper(title: "Plan Span", reading: "短")], into: known)
    expect(merged.added == 0 && merged.papers.count == 3, "same arXiv id and same title letters are not added again: \(merged.papers.map(\.title))")
    let kept = merged.papers.first { $0.arxiv == "2612.37085" }
    expect(kept?.id == steer.map { s in known.first { $0.arxiv == s.arxiv }!.id } && kept?.reading.count == 6000 && kept?.task == "你搜 VLA 的模型最新论文"
           && kept?.added == day && kept?.tags.contains("强化学习") == true && kept?.tags.contains("VLA") == true, "longer reading wins, task and date stay, tags join")
    merged = ResearchLibrary.merge([Paper(title: "AlphaFold 3", doi: "10.1038/S41586-024-07487-W"), Paper(title: "Another title", doi: "10.1038/s41586-024-07487-w")], into: merged.papers)
    expect(merged.added == 1 && merged.papers.first?.doi?.lowercased() == "10.1038/s41586-024-07487-w", "same DOI in any case is one paper")
    known = merged.papers
    let pasted = ResearchLibrary.pasted("看看 https://arxiv.org/abs/2612.37085 和 arXiv:2701.01234", origin: .init(task: "手动添加"))
    expect(pasted.map(\.arxiv) == ["2612.37085", "2701.01234"] && ResearchLibrary.merge(pasted, into: known).added == 1, "a pasted known link adds nothing")

    // Tag filter and search.
    known.append(Paper(title: "V-JEPA 2: world models for planning", arxiv: "2506.09985", tags: ResearchLibrary.tags(for: "V-JEPA 2 world model"), reading: "自监督视频预测"))
    expect(Set(known.last?.tags ?? []) == ["JEPA", "世界模型"], "JEPA and world model tags")
    expect(ResearchLibrary.filter(known, tag: "JEPA", query: "").map(\.arxiv) == ["2506.09985"], "tag filter")
    expect(ResearchLibrary.filter(known, tag: nil, query: "plan").count == 2 && ResearchLibrary.filter(known, tag: "VLA", query: "force steering").map(\.arxiv) == ["2612.37085"],
           "search matches title and reading, every word")
    expect(ResearchLibrary.tagCounts(known).first?.tag == "VLA", "the most used tag comes first")

    // The ask brief carries the papers that answer the question, best first, and the question itself.
    known.append(Paper(title: "COMET-2: robust VLA under distractors", arxiv: "2612.40000", tags: ["VLA", "机器人"], reading: "研究桌面干扰物对 VLA 的影响，鲁棒性提升 20%。"))
    let picked = ResearchLibrary.relevant(to: "最近 VLA 在干扰物鲁棒性上有什么进展", in: known, limit: 3)
    expect(picked.first?.arxiv == "2612.40000" && picked.count <= 3 && !picked.contains { $0.arxiv == "2506.09985" }, "the distractor paper first, JEPA left out: \(picked.map(\.title))")
    let brief = ResearchLibrary.ask("最近 VLA 在干扰物鲁棒性上有什么进展", papers: picked)
    expect(brief.instruction == "文献库提问：最近 VLA 在干扰物鲁棒性上有什么进展", "the chat shows the question")
    expect(brief.context.contains("## [1] COMET-2: robust VLA under distractors") && brief.context.contains("鲁棒性提升 20%") && brief.context.contains("arXiv 2612.40000")
           && !brief.context.contains("自监督视频预测"), "the brief has the matching readings only")
    let long = ResearchLibrary.ask("x", papers: (0..<8).map { Paper(title: "P\($0)", reading: String(repeating: "长", count: 20_000)) })
    expect(long.context.count < ResearchLibrary.briefLimit + 2_000 && long.context.contains("已截断"), "long readings are cut to fit")
    expect(ResearchLibrary.ask("x", papers: []).context.contains("没有和这个问题相关"), "an empty match says so")
    func member(_ id: String, _ title: String, _ job: String) throws -> Role {
        try JSONDecoder().decode(Role.self, from: Data(#"{"rawValue":"\#(id)","title":"\#(title)","responsibility":"\#(job)","keywords":[],"index":1}"#.utf8))
    }
    let researcher = try member("r", "算法研究-阿研", "负责模型和算法：查论文"), sales = try member("s", "销售总监-喵猫", "找线索")
    expect(ResearchLibrary.researcher(in: [sales, researcher]) == researcher, "research questions go to the research member")

    // Stored with the team: written, read back, removed, and the filled marker survives an empty library.
    let dbFolder = try makeDatabaseTestFolder()
    defer { try? FileManager.default.removeItem(at: dbFolder) }
    let url = dbFolder.appendingPathComponent("team.sqlite3")
    var archive = Archive()
    archive.live = true
    known.append(enriched)
    archive.papers = known
    let db = try TeamDatabase(url: url)
    _ = try db.load()
    try db.save(archive)
    var loaded = try TeamDatabase(url: url).load()
    expect(loaded.papers == known, "papers round-trip in order")
    let reopened = try TeamDatabase(url: url)
    _ = try reopened.load()
    loaded.papers = []
    try reopened.save(loaded)
    let emptied = try TeamDatabase(url: url).load().papers
    expect(emptied == [], "an emptied library stays filled, so the chat is not read again")
}

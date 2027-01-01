import Foundation
import MyteamCore

/// The research library's rules: find papers in a member's reply or files, merge them without duplicates,
/// filter by tag and words, and write the question for the research member. No model is called here.
public enum ResearchLibrary {
    /// Tags in the order the page shows them, with the words that give them.
    public static let tagWords: [(tag: String, words: [String])] = [
        ("VLA", ["vla", "vision-language-action", "视觉-语言-动作", "π0", "pi0", "π₀", "openvla", "rdt"]),
        ("JEPA", ["jepa"]),
        ("世界模型", ["world model", "世界模型", "dreamer", "video prediction", "视频预测"]),
        ("AI4S", ["ai4s", "ai for science", "科学智能", "药物", "drug", "蛋白", "protein", "分子", "molecule", "材料", "生物制药"]),
        ("机器人", ["robot", "机器人", "机械臂", "manipulation", "双臂", "灵巧手", "抓取", "grasp"]),
        ("触觉/力控", ["tactile", "触觉", "force-", "force ", "力反馈", "力控", "柔顺", "插接", "六维力"]),
        ("强化学习", ["reinforcement", "强化学习", " rl ", "rlhf", "ppo", "reward"]),
        ("扩散/流匹配", ["diffusion", "扩散", "flow matching", "流匹配"]),
        ("感知", ["perception", "感知", "3d", "点云", "point cloud", "depth", "深度", "segmentation", "分割"]),
        ("燃料电池", ["fuel cell", "燃料电池", "电堆", "液流电池", "电池"]),
    ]

    public static func tags(for text: String) -> [String] {
        let lower = " " + text.lowercased() + " "
        return tagWords.filter { $0.words.contains(where: lower.contains) }.map(\.tag)
    }

    // MARK: - Identity

    private static let arxivPattern = try! NSRegularExpression(
        pattern: #"(?:arxiv\.org/(?:abs|pdf|html)/|arxiv:\s?)(\d{4}\.\d{4,5})(?:v\d+)?"#, options: [.caseInsensitive])
    private static let doiPattern = try! NSRegularExpression(
        pattern: #"(?:doi\.org/|doi:\s?)(10\.\d{4,9}/[^\s)\]>，。、;；"'<]+)"#, options: [.caseInsensitive])
    private static let barePDF = try! NSRegularExpression(pattern: #"^(\d{4}\.\d{4,5})(?:v\d+)?$"#)

    private static func matches(_ pattern: NSRegularExpression, in text: String) -> [String] {
        let range = NSRange(text.startIndex..., in: text)
        return pattern.matches(in: text, range: range).compactMap { match in
            Range(match.range(at: 1), in: text).map { String(text[$0]) }
        }
    }

    public static func arxivIDs(in text: String) -> [String] { matches(arxivPattern, in: text) }
    public static func dois(in text: String) -> [String] {
        matches(doiPattern, in: text).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".,")).lowercased() }
    }

    /// The year an arXiv id was submitted in: "2612.37085" is 2026.
    public static func year(arxiv: String) -> Int? {
        guard let yy = Int(arxiv.prefix(2)), arxiv.count >= 9 else { return nil }
        return 2000 + yy
    }

    static func normalized(_ title: String) -> String {
        String(title.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    /// Same paper: same arXiv id, else same DOI, else the same title letters.
    public static func key(_ paper: Paper) -> String {
        if let id = paper.arxiv { return "arxiv:" + id }
        if let doi = paper.doi { return "doi:" + doi.lowercased() }
        return "title:" + normalized(paper.title)
    }

    // MARK: - Merge

    /// Adds what is new and completes what is known. A longer reading replaces a shorter one; the first task stays.
    /// Newest first. Returns the list and how many papers were new.
    public static func merge(_ found: [Paper], into list: [Paper]) -> (papers: [Paper], added: Int) {
        var known = list, fresh: [Paper] = []
        var index: [String: (fresh: Bool, at: Int)] = [:]
        for (i, paper) in known.enumerated() {
            if index[key(paper)] == nil { index[key(paper)] = (false, i) }
            if index["title:" + normalized(paper.title)] == nil { index["title:" + normalized(paper.title)] = (false, i) }
        }
        for paper in found where !paper.title.trimmingCharacters(in: .whitespaces).isEmpty {
            // Without ids, a known title is the same paper.
            let place = index[key(paper)] ?? (paper.arxiv == nil && paper.doi == nil ? index["title:" + normalized(paper.title)] : nil)
            if let place {
                if place.fresh { fresh[place.at] = combined(fresh[place.at], paper) } else { known[place.at] = combined(known[place.at], paper) }
            } else {
                index[key(paper)] = (true, fresh.count)
                if index["title:" + normalized(paper.title)] == nil { index["title:" + normalized(paper.title)] = (true, fresh.count) }
                fresh.append(paper)
            }
        }
        return (fresh + known, fresh.count)
    }

    static func combined(_ old: Paper, _ new: Paper) -> Paper {
        var paper = old
        if paper.arxiv == nil { paper.arxiv = new.arxiv }
        if paper.doi == nil { paper.doi = new.doi }
        if paper.link == nil { paper.link = new.link }
        if paper.pdf == nil { paper.pdf = new.pdf }
        if paper.year == nil { paper.year = new.year }
        if paper.authors.isEmpty { paper.authors = new.authors }
        // A file name or a short alias gives way to the full title.
        if paper.arxivVersion == nil, new.title.count > paper.title.count, normalized(new.title).contains(normalized(paper.title)) || paper.pdf != nil && paper.reading.isEmpty {
            paper.title = new.title
        }
        if new.reading.count > paper.reading.count {
            paper.reading = new.reading
            if paper.employee == nil { (paper.employee, paper.employeeID) = (new.employee, new.employeeID) }
        }
        if paper.task == nil { paper.task = new.task }
        for tag in new.tags where paper.arxivVersion == nil && !paper.tags.contains(tag) { paper.tags.append(tag) }
        return paper
    }

    // MARK: - Finding papers

    /// Where a paper came from, stamped on everything found together.
    public struct Origin: Sendable {
        public var task: String?
        public var employeeID: String?
        public var employee: String?
        public var date: Date
        public init(task: String? = nil, employeeID: String? = nil, employee: String? = nil, date: Date = Date()) {
            self.task = task
            self.employeeID = employeeID
            self.employee = employee
            self.date = date
        }
    }

    /// The daily task's title from its instruction, else the instruction's first line.
    public static func taskName(_ instruction: String) -> String {
        if let open = instruction.range(of: "「"), let close = instruction.range(of: "」", range: open.upperBound..<instruction.endIndex),
           instruction[..<open.lowerBound].contains("每日任务") || instruction.hasPrefix("「") {
            return String(instruction[open.upperBound..<close.lowerBound])
        }
        let line = instruction.split(whereSeparator: \.isNewline).first.map(String.init) ?? instruction
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.count > 40 ? String(trimmed.prefix(40)) + "…" : trimmed
    }

    private struct Section {
        let level: Int
        let heading: String
        let lines: ArraySlice<String>
        /// Text before the first sub-heading, at most a few lines: where a reading names its paper.
        let lead: String
    }

    private static func headingLevel(_ line: String) -> Int? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes), line.dropFirst(hashes).first == " " else { return nil }
        return hashes
    }

    private static func sections(_ lines: [String]) -> [Section] {
        var result: [Section] = []
        var fenced = false
        var headings: [(Int, Int)] = []
        for (i, line) in lines.enumerated() {
            if line.hasPrefix("```") { fenced.toggle(); continue }
            if !fenced, let level = headingLevel(line) { headings.append((i, level)) }
        }
        for (n, (start, level)) in headings.enumerated() {
            let end = headings[(n + 1)...].first { $0.1 <= level }?.0 ?? lines.count
            let child = headings[(n + 1)...].first?.0 ?? lines.count
            let leadLines = lines[(start + 1)..<min(child, end, start + 9)]
            result.append(Section(level: level, heading: lines[start], lines: lines[start..<end], lead: leadLines.joined(separator: "\n")))
        }
        return result
    }

    /// "## 01. ForceSteer —— 让机器人……" gives "ForceSteer".
    static func name(from heading: String) -> String {
        var text = heading.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)
        text = text.replacingOccurrences(of: #"^(\d+[.、)]|[一二三四五六七八九十]+、)\s*"#, with: "", options: .regularExpression)
        for mark in ["——", " — ", " - ", "：", ":", "｜", "|"] {
            if let range = text.range(of: mark) { text = String(text[..<range.lowerBound]) }
        }
        text = text.replacingOccurrences(of: "**", with: "")
        for suffix in ["精读", "解读", "详读"] where text.hasSuffix(suffix) && text.count > suffix.count + 1 {
            text = String(text.dropLast(suffix.count))
        }
        return text.trimmingCharacters(in: .whitespaces)
    }

    /// A bold line with the full English title, if the lead has one.
    static func fullTitle(in lead: String) -> String? {
        for line in lead.split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: .whitespaces)
            guard text.hasPrefix("**"), text.hasSuffix("**"), text.count > 14 else { continue }
            let inner = String(text.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespaces)
            if inner.unicodeScalars.filter({ $0.isASCII && CharacterSet.letters.contains($0) }).count >= 8 { return inner }
        }
        return nil
    }

    /// "[GRAM](https://…) · [PDF](…)" gives "GRAM"; "DyQ-VLA [2603.07904](…)" gives "DyQ-VLA".
    static func plainCell(_ cell: String) -> String {
        var text = cell.replacingOccurrences(of: "**", with: "")
        text = text.replacingOccurrences(of: #"\s*\[\d{4}\.\d{4,5}(?:v\d+)?\]\([^)]*\)"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        if let range = text.range(of: " · ") { text = String(text[..<range.lowerBound]) }
        return text.trimmingCharacters(in: .whitespaces)
    }

    /// "结论" or "解决什么问题" names no paper; "Coordi-π" or "ForceSteer" does.
    static func generic(_ name: String) -> Bool { !name.unicodeScalars.contains { $0.isASCII && CharacterSet.letters.contains($0) } }

    static func authors(in text: String) -> [String] {
        for line in text.split(whereSeparator: \.isNewline).prefix(14) {
            let plain = line.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespaces)
            for label in ["作者：", "作者:", "Authors:", "Authors："] where plain.hasPrefix(label) {
                return plain.dropFirst(label.count).split(whereSeparator: { ",，、;；".contains($0) })
                    .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && $0.count < 60 }.prefix(12).map { $0 }
            }
        }
        return []
    }

    /// Papers a reply names. A section that names one paper in its first lines is that paper's reading;
    /// rows of an overview table are papers without a reading. A reply about a single paper is its reading.
    public static func extract(fromReply text: String, origin: Origin) -> [Paper] {
        let lines = text.components(separatedBy: "\n")
        var found: [Paper] = []
        var claimed: [Range<Int>] = []
        // An answer about one page, figure or passage (带读论文…) names its paper but is not the paper's 解读:
        // it would replace the real one, being longer. The paper is still filed, without a reading.
        let pageAnswer = origin.task?.hasPrefix("带读论文") == true
        func make(_ id: String?, doi: String?, title: String, reading: String) -> Paper {
            let reading = pageAnswer ? "" : reading
            return Paper(title: title, authors: authors(in: reading), year: id.flatMap(year(arxiv:)), arxiv: id, doi: id == nil ? doi : nil,
                  link: id.map { "https://arxiv.org/abs/\($0)" } ?? doi.map { "https://doi.org/\($0)" },
                  tags: tags(for: title + "\n" + reading + "\n" + (origin.task ?? "")), reading: reading, added: origin.date,
                  task: origin.task, employeeID: origin.employeeID, employee: origin.employee)
        }
        let all = sections(lines)
        for section in all {
            let start = section.lines.startIndex
            guard !claimed.contains(where: { $0.contains(start) }) else { continue }
            let ids = Set(arxivIDs(in: section.lead)), refs = Set(dois(in: section.lead))
            guard ids.count + (ids.isEmpty ? refs.count : 0) == 1 else { continue }
            let id = ids.first, doi = ids.isEmpty ? refs.first : nil
            var chosen = section
            // A sub-heading like "结论" belongs to the paper its parent heading names.
            if generic(name(from: section.heading)), fullTitle(in: section.lead) == nil,
               let parent = all.last(where: { $0.level < section.level && $0.lines.indices.contains(start) }) {
                let inside = parent.lines.joined(separator: "\n")
                let others = Set(arxivIDs(in: inside)).subtracting(ids)
                if others.isEmpty || id == nil, !generic(name(from: parent.heading)) { chosen = parent }
            }
            guard !claimed.contains(where: { $0.contains(chosen.lines.startIndex) }),
                  chosen.lines.startIndex != start || !generic(name(from: section.heading)) || !found.contains(where: { $0.arxiv != nil && $0.arxiv == id }) else { continue }
            let short = name(from: chosen.heading)
            let title = fullTitle(in: chosen.lead) ?? fullTitle(in: section.lead) ?? (generic(short) ? (id ?? short) : short)
            guard !title.isEmpty else { continue }
            found.append(make(id, doi: doi, title: title, reading: chosen.lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)))
            claimed.append(chosen.lines.indices)
        }
        // Overview tables: one row per paper.
        var header: [String]?
        for (i, line) in lines.enumerated() {
            let row = line.trimmingCharacters(in: .whitespaces)
            guard row.hasPrefix("|"), row.hasSuffix("|") else { header = nil; continue }
            let cells = row.dropFirst().dropLast().split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            if header == nil { header = cells; continue }
            if cells.allSatisfy({ $0.allSatisfy { "-: ".contains($0) } }) { continue }
            guard !claimed.contains(where: { $0.contains(i) }) else { continue }
            let ids = Set(arxivIDs(in: row))
            guard ids.count == 1, let id = ids.first, !found.contains(where: { $0.arxiv == id }) else { continue }
            let column = header?.firstIndex { ["论文", "标题", "title", "paper", "名称"].contains(where: $0.lowercased().contains) }
            let title = column.flatMap { $0 < cells.count ? cells[$0] : nil }
                ?? cells.first { cell in !cell.isEmpty && !cell.contains("](") && !cell.contains("★") && cell.rangeOfCharacter(from: .letters) != nil && cell.range(of: #"^\d{2,4}[-./]"#, options: .regularExpression) == nil }
            guard let title, !title.isEmpty else { continue }
            let plain = plainCell(title)
            var paper = make(id, doi: nil, title: plain, reading: "")
            paper.tags = tags(for: row + "\n" + (origin.task ?? ""))
            found.append(paper)
        }
        if found.isEmpty {
            let ids = arxivIDs(in: text)
            let counts = Dictionary(ids.map { ($0, 1) }, uniquingKeysWith: +)
            if let (id, count) = counts.max(by: { $0.value < $1.value }), Set(ids).count <= 3, count * 2 > ids.count || Set(ids).count == 1 {
                let heading = lines.first { headingLevel($0) != nil }
                let title = fullTitle(in: text) ?? heading.map(name(from:)) ?? id
                found.append(make(id, doi: nil, title: title.isEmpty ? id : title, reading: text.trimmingCharacters(in: .whitespacesAndNewlines)))
            }
        }
        return found
    }

    /// A PDF someone put in the library or a member wrote into the project. Its name may be an arXiv id.
    public static func paper(pdf path: String, origin: Origin) -> Paper {
        let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        let range = NSRange(name.startIndex..., in: name)
        let id = barePDF.firstMatch(in: name, range: range).flatMap { Range($0.range(at: 1), in: name) }.map { String(name[$0]) }
            ?? arxivIDs(in: "arxiv:" + name).first
        let title = name.replacingOccurrences(of: "_", with: " ")
        return Paper(title: title, year: id.flatMap(year(arxiv:)), arxiv: id, link: id.map { "https://arxiv.org/abs/\($0)" }, pdf: path,
                     tags: tags(for: title + "\n" + (origin.task ?? "")), added: origin.date, task: origin.task,
                     employeeID: origin.employeeID, employee: origin.employee)
    }

    /// Files a member wrote: PDFs become papers, markdown readings are read like a reply.
    /// `read` returns a text file's contents, or nil when it is too big or gone.
    public static func extract(files: [String], origin: Origin, read: (String) -> String?) -> [Paper] {
        var found: [Paper] = []
        for path in files.prefix(40) {
            let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
            if ext == "pdf" {
                found.append(paper(pdf: path, origin: origin))
            } else if ["md", "markdown"].contains(ext), let text = read(path) {
                found += extract(fromReply: text, origin: origin)
            }
        }
        // A reading of a PDF that came along points at it.
        let pdfs = Dictionary(found.compactMap { p in p.pdf.flatMap { pdf in p.arxiv.map { ($0, pdf) } } }, uniquingKeysWith: { a, _ in a })
        for i in found.indices where found[i].pdf == nil { found[i].pdf = found[i].arxiv.flatMap { pdfs[$0] } }
        return found
    }

    /// What the user pasted: arXiv or DOI links, or any other web link. Each becomes a paper without a reading.
    public static func pasted(_ text: String, origin: Origin) -> [Paper] {
        var found: [Paper] = []
        for id in arxivIDs(in: text) where !found.contains(where: { $0.arxiv == id }) {
            found.append(Paper(title: "arXiv \(id)", year: year(arxiv: id), arxiv: id, link: "https://arxiv.org/abs/\(id)", added: origin.date, task: origin.task))
        }
        for doi in dois(in: text) where !found.contains(where: { $0.doi == doi }) {
            found.append(Paper(title: "DOI \(doi)", doi: doi, link: "https://doi.org/\(doi)", added: origin.date, task: origin.task))
        }
        if found.isEmpty {
            for word in text.split(whereSeparator: { $0.isWhitespace }) {
                let link = String(word)
                guard let url = URL(string: link), ["http", "https"].contains(url.scheme ?? ""), let host = url.host else { continue }
                let last = url.deletingPathExtension().lastPathComponent
                found.append(Paper(title: last.count > 3 ? last : host, link: link, tags: tags(for: link), added: origin.date, task: origin.task))
            }
        }
        return found
    }

    // MARK: - Reading the library

    /// Tags present, most used first, in the page's order on a tie.
    public static func tagCounts(_ papers: [Paper]) -> [(tag: String, count: Int)] {
        var counts: [String: Int] = [:]
        for paper in papers { for tag in paper.tags { counts[tag, default: 0] += 1 } }
        let order = tagWords.map(\.tag)
        return counts.map { ($0.key, $0.value) }.sorted {
            $0.1 != $1.1 ? $0.1 > $1.1 : (order.firstIndex(of: $0.0) ?? 99, $0.0) < (order.firstIndex(of: $1.0) ?? 99, $1.0)
        }
    }

    /// Papers with the tag (nil: all) whose title, ids, task or reading contain every word of the query.
    public static func filter(_ papers: [Paper], tag: String?, query: String) -> [Paper] {
        let words = query.lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
        return papers.filter { paper in
            guard tag == nil || paper.tags.contains(tag!) else { return false }
            guard !words.isEmpty else { return true }
            let extra = [paper.previousTitle ?? "", paper.arxivVersion ?? "", (paper.subjects ?? []).joined(separator: " "), paper.tags.joined(separator:" ")]
            let haystack = [extra.joined(separator:" "), paper.title, paper.arxiv ?? "", paper.doi ?? "", paper.task ?? "", paper.authors.joined(separator: " "), paper.reading].joined(separator: "\n").lowercased()
            return words.allSatisfy(haystack.contains)
        }
    }

    /// Terms of a question: latin words, and two-character pieces of Chinese, minus filler.
    static func terms(_ question: String) -> [String] {
        let stop: Set<String> = ["最近", "什么", "有什", "么进", "进展", "哪些", "怎么", "如何", "一下", "我们", "的", "在", "上", "有", "是", "the", "and", "for", "what", "how", "of", "in", "on"]
        var result: [String] = []
        var latin = "", han: [Character] = []
        func flushHan() {
            if han.count == 1 { result.append(String(han)) }
            if han.count >= 2 { for i in 0..<(han.count - 1) { result.append(String(han[i...i + 1])) } }
            han = []
        }
        for ch in question.lowercased() {
            if ch.isASCII, ch.isLetter || ch.isNumber || ch == "-" || ch == "." { latin.append(ch); flushHan(); continue }
            if !latin.isEmpty { result.append(latin); latin = "" }
            if ch.unicodeScalars.first.map({ (0x4E00...0x9FFF).contains($0.value) }) == true { han.append(ch) } else { flushHan() }
        }
        if !latin.isEmpty { result.append(latin) }
        flushHan()
        var seen = Set<String>()
        return result.filter { !stop.contains($0) && seen.insert($0).inserted }
    }

    /// The papers that best answer a question, best first. Papers with a reading count more; the tag a question names counts most.
    public static func relevant(to question: String, in papers: [Paper], limit: Int = 8) -> [Paper] {
        let words = terms(question)
        let asked = Set(tags(for: question))
        guard !words.isEmpty || !asked.isEmpty else { return Array(papers.filter { !$0.reading.isEmpty }.prefix(limit)) }
        let scored: [(Paper, Int)] = papers.map { paper in
            let head = (paper.title + " " + paper.tags.joined(separator: " ")).lowercased()
            let body = paper.reading.lowercased()
            var score = paper.tags.filter(asked.contains).count * 6
            for word in words {
                if head.contains(word) { score += 4 }
                if body.contains(word) { score += word.count >= 4 || word.unicodeScalars.first.map({ !$0.isASCII }) == true ? 2 : 1 }
            }
            if score > 0, !paper.reading.isEmpty { score += 1 }
            return (paper, score)
        }
        return scored.filter { $0.1 > 0 }.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.added > $1.0.added }.prefix(limit).map(\.0)
    }

    /// Readings sent with a question, each cut to stay within a few thousand characters overall.
    public static let briefLimit = 24_000

    /// The task text for the research member: the question in the chat, the readings as background.
    public static func ask(_ question: String, papers: [Paper]) -> (instruction: String, context: String) {
        let instruction = "文献库提问：" + question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !papers.isEmpty else {
            return (instruction, "文献库里没有和这个问题相关的条目。请说明这一点，再按你的知识和公开资料回答，并标出哪些结论没有核对原文。")
        }
        let each = max(1_500, briefLimit / papers.count)
        var parts = ["以下是文献库里与问题最相关的 \(papers.count) 篇论文及团队之前写的解读。请先基于这些解读回答，引用时写论文名和链接；解读里没有的内容需要另查原文，并说明来源。"]
        for (n, paper) in papers.enumerated() {
            var head = "## [\(n + 1)] \(paper.title)"
            let meta = [paper.year.map(String.init), paper.arxiv.map { "arXiv \($0)" }, paper.doi.map { "DOI \($0)" }, paper.link,
                        paper.pdf.map { "本地 PDF：\($0)" }, paper.tags.isEmpty ? nil : "标签：" + paper.tags.joined(separator: "、")].compactMap { $0 }
            if !meta.isEmpty { head += "\n" + meta.joined(separator: " · ") }
            let reading = paper.reading.isEmpty ? "（只有条目，还没有解读）" : paper.reading.count > each ? String(paper.reading.prefix(each)) + "\n……（解读较长，已截断）" : paper.reading
            parts.append(head + "\n\n" + reading)
        }
        return (instruction, parts.joined(separator: "\n\n"))
    }

    /// Who answers questions about papers: the member whose job is research, else engineering.
    public static func researcher(in team: [Role]) -> Role? {
        team.first { $0.title.contains("研究") || $0.title.contains("算法") }
            ?? team.first { ["论文", "研究", "算法", "模型"].contains(where: $0.responsibility.contains) }
            ?? team.first { $0.department == .engineering }
    }
}

import Foundation
import MyteamCore

/// arXiv returns entries in its own order. Never correlate records by position.
public enum PaperCatalog {
    public struct Entry: Sendable {
        let title: String
        let authors: [String]
        let subjects: [String]
        let version: String
        let topic: String
        let tags: [String]

        public func applying(to old: Paper) -> Paper {
            guard let id = old.arxiv, version.hasPrefix(id + "v") else { return old }
            var p = old
            if p.title != title && p.previousTitle == nil { p.previousTitle = p.title }
            p.title = title
            if !authors.isEmpty { p.authors = authors }
            p.arxivVersion = version
            p.subjects = subjects
            p.topic = topic
            p.tags = tags
            p.year = ResearchLibrary.year(arxiv: id)
            return p
        }
    }

    // The research topics are local filters. Keep the primary and cross-listed
    // arXiv subjects separately, even if all papers share the same primary.
    private static let themes: [(String, [String])] = [
        ("装配与插接", ["assembl", "peg-in-hole", "insertion", "docking", "connector housing", "插接", "装配"]),
        ("触觉与力控", ["tactile", "force-", "force control", "force feedback", "visual-force", "触觉", "力控"]),
        ("仿真与迁移", ["sim-to-real", "real-to-sim", "sim2real", "real2sim", "real2world", "simulation to reality", "digital twin", "simulator", "dynamics gap", "proxy scene", "仿真"]),
        ("推理与部署", ["low-bit", "quantiz", "latency", "execution horizon", "prefix execution", "inference speed", "量化"]),
        ("世界模型与记忆", ["world model", "world-action", "world action", "memory", "history-dependent", "wam beats", "世界模型"]),
        ("双臂与灵巧操作", ["bimanual", "dual-hand", "dual-arm", "dexterous", "双臂", "灵巧手"]),
        ("三维感知与重建", ["3d ", "gaussian splat", "point cloud", "scene reconstruction", "三维"]),
        ("VLA 与策略学习", ["vla", "vision-language-action", "robot polic", "robot learning", "action model", "generalist polic", "policy learning", "pretraining", "策略学习"])
    ]

    public static func classify(title: String, abstract: String) -> (topic: String, tags: [String]) {
        func topics(_ text: String) -> [String] {
            let lower = text.lowercased()
            return themes.compactMap { name, words in words.contains(where: lower.contains) ? name : nil }
        }
        let specific = topics(title)
        let related = topics(abstract)
        let tags = ResearchLibrary.tags(for: title + " " + abstract)
        let topic = specific.first ?? related.first ?? tags.first ?? "其他研究"
        var ordered = [topic]
        for tag in specific + related + tags where !ordered.contains(tag) { ordered.append(tag) }
        return (topic, ordered)
    }

    public static func parse(_ data: Data, requested: Set<String>) throws -> [String:Entry] {
        let doc = try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever])
        let atom = "http://www.w3.org/2005/Atom"
        guard let root = doc.rootElement(), root.localName == "feed", root.uri == atom else {
            throw ClientError("arXiv 暂未返回题录。")
        }
        func clean(_ s: String?) -> String {
            (s ?? "").split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        }
        var result = [String:Entry]()
        for item in root.elements(forLocalName: "entry", uri: atom) {
            func field(_ key: String) -> String {
                clean(item.elements(forLocalName: key, uri: atom).first?.stringValue)
            }
            guard let url = URL(string: field("id")), let id = PaperLink.identifier(url),
                  requested.contains(id), url.lastPathComponent.hasPrefix(id + "v") else { continue }
            let title = field("title")
            guard !title.isEmpty else { continue }
            let authors = item.elements(forLocalName: "author", uri: atom).map {
                clean($0.elements(forLocalName:"name", uri:atom).first?.stringValue)
            }.filter { !$0.isEmpty }
            let primary = item.elements(forLocalName: "primary_category", uri: "http://arxiv.org/schemas/atom")
            var subjects = [String]()
            for category in primary + item.elements(forLocalName: "category", uri:atom) {
                if let code = category.attribute(forName:"term")?.stringValue, !subjects.contains(code) { subjects.append(code) }
            }
            let group = classify(title:title, abstract:field("summary"))
            result[id] = Entry(title:title, authors:authors, subjects:subjects, version:url.lastPathComponent,
                               topic:group.topic, tags:group.tags)
        }
        return result
    }

    public static func lookup(_ ids: [String]) async throws -> [String:Entry] {
        guard !ids.isEmpty, ids.count <= 50, ids.allSatisfy(PaperLink.valid),
              let url = URL(string:"https://export.arxiv.org/api/query?id_list=\(ids.joined(separator:","))&max_results=\(ids.count)") else { return [:] }
        var request = URLRequest(url:url,timeoutInterval:40)
        request.setValue("Myteam/1.0 (paper library)", forHTTPHeaderField:"User-Agent")
        let (data,response) = try await URLSession.shared.data(for:request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 8_000_000 else {
            throw ClientError("arXiv 题录暂时不可用。")
        }
        return try parse(data, requested:Set(ids))
    }
}

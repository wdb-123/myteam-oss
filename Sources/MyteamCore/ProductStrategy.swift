import Foundation

public extension Initiative {
    /// Evidence links identify where to check a claim. They never grant access or prove payment.
    struct Strategy: Sendable {
        public let gaps: [String]
        public let decision: String
        /// What the research report says about investment. A member wrote it; it never opens the gate.
        public let claim: String?
        public var allowsBuild: Bool { decision == "开发" && gaps.isEmpty }

        static let researchFormat = """
        查用户上一次实际操作、频率、耗时和已用替代品，优先核对已有用户社区、Reddit 原帖、工单和脱敏访谈。区分用户、卖方自荐和转帖。另查现有软件内置功能、插件、AI 接口、版本与套餐限制，写出能否直接解决及反证。不要把平台人数当买家数。
        每个独立需求单列【需求来源】原帖 HTTPS 链接或项目内相对文件路径 | 用户角色及实际行为。至少两份独立来源才考虑开发，同一帖子只算一次。
        另列一行【投入】已付款或已有预算或已承诺试点或未验证 | 对应证据链接或项目内相对文件路径 | 谁为哪项工作付钱、批预算或承诺何时提供什么。必须针对本项目。竞品价格、点赞、口头兴趣和合成数据不算投入。没有就写【投入】未验证 | 无 | 下一步验证办法。证据不足仍如实汇报，不做演示、不外联。
        """
        /// The company's own customers, tickets and products come before anything public.
        static let ownEvidenceFormat = """
        先核对业务系统里的现有客户、未处理工单和现有产品，它们比公开帖子更可信，再查外部。客户名和工单内容只在团队内引用，不写进检索词。
        另起两行，各用竖线分成三段以上：
        【现有用户】提出过这个问题的现有客户或工单 | 他们现在怎么做 | 已付款、已承诺或只是反馈 | 记录出处。没有就写【现有用户】无 | 已查的客户和工单范围 | 第一批用户去哪里找。
        【现有产品】我们已有的哪个产品覆盖了这个需求 | 覆盖到哪一步 | 还缺什么。没有就写【现有产品】无 | 已查的产品记录 | 新产品与现有产品的关系。
        """
        static let proposalFormat = """
        以下各写一行，用竖线分隔。只在有独立需求和本项目可查投入、替代品仍有缺口时建议开发。否则建议先验证或停止，禁止为凑格式编造数据。
        【判断】开发或验证或停止 | 关键反证和下一步
        【市场】用户与付款人 | 用户聚集地及可触达数量的来源与口径 | 现成方案和剩余缺口
        【定价】计费单位与候选价格 | 竞品和用户依据 | 单位贡献与回本条件 | 报价实验和否决条件
        【宣发】首发渠道及理由 | 两种信息与一个行动入口 | 预算上限与周期 | 有效线索到付费的指标和停止条件
        """
        private static func rows(_ text: String, _ tag: String) -> [[String]] {
            text.split(whereSeparator: \.isNewline).compactMap { raw in
                var line = raw.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("- ") { line.removeFirst(2) }
                guard line.hasPrefix(tag) else { return nil }
                return line.dropFirst(tag.count).components(separatedBy: "|").map {
                    $0.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }

        private static func source(_ text: String) -> String? {
            if var url = URLComponents(string: text), url.scheme == "https",
               let host = url.host?.lowercased(), host.contains("."), url.user == nil, url.password == nil {
                url.host = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
                // Reddit slugs, comment permalinks and share parameters do not make a second thread.
                if ["reddit.com", "old.reddit.com", "new.reddit.com", "m.reddit.com", "np.reddit.com", "redd.it"].contains(url.host ?? "") {
                    let parts = url.path.lowercased().split(separator: "/")
                    if host == "redd.it", let id = parts.first { return "reddit:" + id }
                    guard let i = parts.firstIndex(of: "comments"), parts.indices.contains(i + 1) else { return nil }
                    return "reddit:" + parts[i + 1]
                }
                url.fragment = nil
                url.queryItems = url.queryItems?.filter {
                    !$0.name.lowercased().hasPrefix("utm_") && !["ref","fbclid","gclid"].contains($0.name.lowercased())
                }
                if url.queryItems?.isEmpty == true { url.query = nil }
                if url.path.hasSuffix("/") { url.path.removeLast() }
                return url.string
            }
            guard !text.hasPrefix("/"), !text.contains(":"), !text.contains(".."),
                  !text.contains("?"), !text.contains("#"), !text.hasPrefix("~"),
                  !(text as NSString).pathExtension.isEmpty else { return nil }
            return (text as NSString).standardizingPath
        }

        public init(research: String, proposal: String, funded: Bool) {
            var missing: [String] = []
            if let gap = Initiative.researchGap(research) { missing.append(gap) }
            let examples = Self.rows(research, "【需求来源】").filter { $0.count == 2 && !$0[1].isEmpty }
            if Set(examples.compactMap { Self.source($0[0]) }).count < 2 || Set(examples.map { $0[1] }).count < 2 {
                missing.append("补充两份独立的用户需求来源，写明谁在哪一步遇到了问题。")
            }
            let signals = Self.rows(research, "【投入】").filter { $0.count == 3 && $0[0] != "未验证" }
            claim = signals.first.map { $0.joined(separator: " · ") }
            if !funded {
                missing.append("还没有你确认的付费承诺。先问到金额、拍板人和交付日期，再在项目页记录。")
            }
            let verdict = Self.rows(proposal, "【判断】")
            if verdict.count == 1, verdict[0].count == 2, ["开发","验证","停止"].contains(verdict[0][0]), !verdict[0][1].isEmpty {
                decision = verdict[0][0]
            } else {
                decision = "待补证"
                missing.append("请产品负责人给出唯一的开发、验证或停止建议及依据。")
            }
            for (tag, count) in [("【市场】",3), ("【定价】",4), ("【宣发】",4)] {
                let items = Self.rows(proposal, tag)
                if items.count != 1 || items[0].count != count || Set(items[0]).count != count ||
                    items[0].contains(where: { ["","未知","无","待定","待验证","未核实","待补","-"].contains($0) }) {
                    missing.append(tag + "缺少可审核的方案，补齐对应字段。")
                }
            }
            gaps = missing
        }
    }

    var strategy: Strategy {
        Strategy(research: steps.first { $0.work == .research }?.result ?? "",
                 proposal: steps.first { $0.work == .proposal }?.result ?? "", funded: funded)
    }

    /// A new discovery pass cannot inherit the previous estimates or recommendation.
    mutating func reassessDemand(_ notes: String, publicResearch: Bool = false) {
        let input = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        guard stage == .deciding, approved == nil, (1...8000).contains(input.count) else { return }
        self.publicResearch = publicResearch ? true : nil
        researchNotes = input
        stage = .preparing
        for i in steps.indices where Self.preparing.joined().contains(steps[i].work) {
            steps[i] = Step(work: steps[i].work)
        }
    }
}

public extension Initiative {
    /// A suggestion only. No part of a report becomes a shared method without review.
    var proposedLesson: String? {
        let lines = steps.first { $0.work == .proposal && $0.status == .done }?.result.split(whereSeparator: \.isNewline) ?? []
        guard let line = lines.first(where: { $0.hasPrefix("【复盘】") }) else { return nil }
        let value = line.dropFirst(4).trimmingCharacters(in: .whitespaces)
        return (1...300).contains(value.count) ? value : nil
    }
}

public extension Capability {
    /// Reuse the skill library's validation, persistence, export and rollback.
    func addingDiscoveryLesson(_ input: String) throws -> CapabilityRequest {
        let line = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard id == "product-discovery", duty == "产品", effects == [.analyse],
              (1...300).contains(line.count), !line.contains(where: \.isNewline),
              !guide.contains(line) else { throw ClientError("请填写一条新的通用经验，限一行、300 字以内。") }
        return try CapabilityRequest(block: """
        名称：\(name)
        岗位：\(duty)
        用途：\(purpose)
        作用：分析资料
        触发词：\(triggers.joined(separator: "、"))
        需要资料：\(needs.joined(separator: "；"))
        示例任务：\(example ?? "无")
        工作方法：
        \(guide)
        · \(line)
        """)
    }
}

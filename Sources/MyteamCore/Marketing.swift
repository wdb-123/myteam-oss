import Foundation

public enum Outlet: String, CaseIterable, Codable, Sendable {
    case douyin, rednote, bilibili, wechat, officialAccount, kuaishou, youtube, tiktok, instagram, x, linkedin, threads
    public var title: String {
        switch self {
        case .douyin: "抖音"
        case .rednote: "小红书"
        case .bilibili: "哔哩哔哩"
        case .wechat: "视频号"
        case .officialAccount: "微信公众号"
        case .kuaishou: "快手"
        case .youtube: "YouTube"
        case .tiktok: "TikTok"
        case .instagram: "Instagram"
        case .x: "X"
        case .linkedin: "LinkedIn"
        case .threads: "Threads"
        }
    }
    public var portal: String {
        switch self {
        case .douyin: "https://creator.douyin.com/"
        case .rednote: "https://creator.xiaohongshu.com/"
        case .bilibili: "https://member.bilibili.com/"
        case .wechat: "https://channels.weixin.qq.com/"
        case .officialAccount: "https://mp.weixin.qq.com/"
        case .kuaishou: "https://cp.kuaishou.com/"
        case .youtube: "https://studio.youtube.com/"
        case .tiktok: "https://www.tiktok.com/tiktokstudio"
        case .instagram: "https://www.instagram.com/"
        case .x: "https://x.com/compose/post"
        case .linkedin: "https://www.linkedin.com/"
        case .threads: "https://www.threads.com/"
        }
    }
    public var provider: Publisher? {
        switch self {
        case .douyin: .douyin
        case .kuaishou: .kuaishou
        case .rednote, .bilibili, .wechat, .officialAccount: nil
        default: .overseas
        }
    }
}

public enum Publisher: String, CaseIterable, Codable, Sendable {
    case douyin = "抖音开放平台", kuaishou = "快手开放平台", overseas = "Upload-Post"
}

public struct Reach: Equatable, Codable, Sendable {
    public var views: Int?
    public var likes: Int?
    public var comments: Int?
    public var shares: Int?
    public var spent: Decimal?
    public var updated: Date?
    public var imported = false
    public init() {}
    public var interactions: Int? {
        guard let likes, let comments, let shares else { return nil }
        return likes + comments + shares
    }
    public static func count(_ text: String) throws -> Int? {
        if text.isEmpty { return nil }
        guard let n = Int(text), (0...999_999_999_999).contains(n) else { throw ClientError("次数请填 0–12 位非负整数或留空。") }
        return n
    }
}

public struct ReleaseRecord: Equatable, Codable, Sendable, Identifiable {
    public enum State: String, Codable, Sendable {
        case checking = "待核实", queued = "平台处理中", rejected = "提交失败", submitted = "已提交审核", published = "已发布"
    }
    public let id: UUID
    public let outlet: Outlet
    public let account: String
    public var date = Date()
    public var state: State = .checking
    public var note = ""
    public var link = ""
    public var remoteID = ""
    public var requestID = ""
    public var officialDraftID: String?
    public var reach = Reach()
    public var projectPost: UUID?
    public var daily: [String: StudioDay]?
    public var movie: UUID?
    public init(_ outlet: Outlet, account: String = "") {
        self.id = UUID()
        self.outlet = outlet
        self.account = account
    }
}

public struct Campaign: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var title = ""
    public var caption = ""
    public var script = ""
    public var brief: String?
    public var assets: [StudioAsset]?
    public var selectedFilm: UUID?
    public var sourceIDs: [UUID]?
    public var referenceID: UUID?
    /// Narration that replaces the clips' own sound in the next cut.
    public var voiceID: UUID?
    /// The narration's own subtitles (.srt), when the project has them.
    public var narrationSRT: String?
    /// The last cut's shots in film order; the storyboard strip shows these.
    public var shots: [StudioShot]?
    public var studioDuration: Int?
    public var portrait: Bool?
    public var project: UUID?
    public var releases: [ReleaseRecord] = []
    public var channelPlans: [ChannelPlan]?
    public var copy: String { [title, caption].filter { !$0.isEmpty }.joined(separator: "\n") }
    public init(project: UUID? = nil) { id = UUID(); self.project = project }

    public func available(_ outlet: Outlet) -> Bool {
        !releases.contains { $0.outlet == outlet && $0.state != .rejected }
    }

    public mutating func stage(_ targets: [Outlet: String]) throws -> [ReleaseRecord] {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !targets.isEmpty else { throw ClientError("请填标题并选平台。") }
        var result: [ReleaseRecord] = []
        for outlet in Outlet.allCases {
            guard let account = targets[outlet] else { continue }
            guard outlet.provider != nil, !account.isEmpty, available(outlet) else { throw ClientError("请检查 \(outlet.title) 的授权和历史回执，不要重复发送。") }
            let record = ReleaseRecord(outlet, account: account)
            result.append(record)
        }
        releases += result
        return result
    }
}

public extension Business {
    /// Save a receipt and its project mirror in one existing SQLite transaction.
    mutating func put(_ draft: Campaign) {
        var draft = draft
        if let project = draft.project, let index = initiatives?.firstIndex(where: { $0.id == project }) {
            var posts = initiatives![index].posts
            for n in draft.releases.indices where draft.releases[n].state == .published {
                let record = draft.releases[n]
                let match = posts.firstIndex { $0.id == record.projectPost || (!$0.link.isEmpty && $0.link == record.link) }
                var post = match.map { posts[$0] } ?? Initiative.Post(platform: record.outlet.title)
                post.link = record.link
                post.views = record.reach.views ?? post.views
                if let match { posts[match] = post } else { posts.append(post) }
                draft.releases[n].projectPost = post.id
            }
            initiatives![index].posts = posts
        }
        if campaigns == nil { campaigns = [] }
        campaigns?.removeAll { $0.id == draft.id }
        campaigns?.insert(draft, at: 0)
    }
}

/// Channel-level CRM attribution, never multiplied by the number of posts.
public struct CampaignFigures {
    public let posts: Int
    public let views: Int?
    public let interactions: Int?
    public let spend: Decimal?
    public let leads: Int
    public let paying: Int
    public let received: Decimal?
    public var cac: Decimal? { paying == 0 ? nil : spend.map { $0 / Decimal(paying) } }
    public init(outlet: Outlet, project: UUID?, campaigns: [Campaign], customers: [Customer]) {
        let records = campaigns.filter { project == nil || $0.project == project }.flatMap(\.releases)
            .filter { $0.outlet == outlet && $0.state == .published }
        posts = records.count
        func total<T: AdditiveArithmetic>(_ numbers: [T?]) -> T? {
            let values = numbers.compactMap { $0 }
            return values.isEmpty || values.count != numbers.count ? nil : values.reduce(.zero, +)
        }
        views = total(records.map(\.reach.views))
        interactions = total(records.map(\.reach.interactions))
        spend = total(records.map(\.reach.spent))
        var seen = Set<UUID>()
        let people = customers.filter {
            (project == nil || $0.project == project) && $0.source.caseInsensitiveCompare(outlet.title) == .orderedSame && seen.insert($0.id).inserted
        }
        leads = people.count
        paying = people.filter(\.paid).count
        received = total(people.filter(\.paid).map(\.received))
    }
}

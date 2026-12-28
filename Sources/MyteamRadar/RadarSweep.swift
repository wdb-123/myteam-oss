import Foundation
import MyteamCore

/// The automatic radar: which terms to search, when, and what one round hands to sales.
package extension Radar {
    /// Each search term is one query on every source. Terms sales added come first: they were written for the search.
    static let siteTerm = "site:"
    static let sweepHour = 9

    var terms: [String] {
        var seen = Set<String>()
        return ((queries ?? []) + keywords).filter { seen.insert($0.lowercased()).inserted }.prefix(Self.termLimit).map { $0 }
    }

    /// Terms that name a site only work on a web search engine; the others go to every source.
    func requests(sources: [CollectRequest.Source]) -> [CollectRequest] {
        let site = terms.filter { $0.lowercased().contains(Self.siteTerm) }, plain = terms.filter { !$0.lowercased().contains(Self.siteTerm) }
        var list: [CollectRequest] = []
        if !plain.isEmpty, !sources.isEmpty { list.append(CollectRequest(sources: sources, words: plain)) }
        if !site.isEmpty, sources.contains(.web) { list.append(CollectRequest(sources: [.web], words: site)) }
        return list
    }

    /// Only the last month the first time, then what came after the last search.
    func since(_ now: Date = Date()) -> Date {
        max(searched ?? .distantPast, now.addingTimeInterval(-30 * 86_400))
    }

    /// Posts the radar already holds, added or ignored included, and posts with an excluded word are dropped.
    func fresh(_ hits: [SearchHit]) -> [SearchHit] {
        let known = Set(leads.compactMap { Self.key($0.link) })
        var seen = Set<String>()
        return hits.filter { hit in
            guard let link = hit.link, let key = Self.key(link), !known.contains(key), seen.insert(key).inserted else { return false }
            let words = hit.title + " " + hit.text
            return !excluded.contains { !$0.isEmpty && words.localizedCaseInsensitiveContains($0) }
        }
    }

    /// What one round hands to sales: the newest posts, each cut short, as many as fit in the material.
    static let batchLimit = 80
    static func batch(_ hits: [SearchHit], bytes budget: Int = 36_000) -> [SearchHit] {
        var picked: [SearchHit] = [], used = 0
        for hit in hits.sorted(by: { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }) where picked.count < batchLimit {
            let short = hit.text.count <= 280 ? hit : SearchHit(source: hit.source, title: hit.title, text: hit.text.prefix(280) + "…", date: hit.date, link: hit.link)
            // The material is JSON: field names and dates add about 90 bytes a post.
            let size = short.title.utf8.count + short.text.utf8.count + (short.link?.utf8.count ?? 0) + short.source.utf8.count + 90
            guard used + size <= budget else { break }
            used += size
            picked.append(short)
        }
        return picked
    }

    /// The first round runs as soon as there are terms; after that once a day from 9:00.
    func sweepDue(_ now: Date = Date(), calendar: Calendar = .current) -> Bool {
        guard daily == true, !terms.isEmpty else { return false }
        guard let searched else { return true }
        return !calendar.isDate(searched, inSameDayAs: now) && calendar.component(.hour, from: now) >= Self.sweepHour
    }

    enum Step: Equatable, Sendable { case plan, search }
    /// Rounds a day: the 9:00 one and the ones after sales tuned the terms.
    static let roundLimit = 3
    /// A plan that went unanswered is asked for again after this long.
    static let planWait: TimeInterval = 6 * 3_600

    /// What the automatic radar does next, if anything.
    func next(_ now: Date = Date(), calendar: Calendar = .current) -> Step? {
        guard daily == true else { return nil }
        if terms.isEmpty { return planned.map { now.timeIntervalSince($0) >= Self.planWait } ?? true ? .plan : nil }
        if sweepDue(now, calendar: calendar) { return .search }
        guard let searched, let tuned, tuned > searched, calendar.isDate(searched, inSameDayAs: now), (rounds ?? 1) < Self.roundLimit else { return nil }
        return .search
    }

    /// Counts the round and remembers when it ran.
    mutating func count(_ now: Date = Date(), calendar: Calendar = .current) {
        rounds = searched.map { calendar.isDate($0, inSameDayAs: now) } == true ? (rounds ?? 1) + 1 : 1
        searched = now
    }

    /// Where to get a key and what to click, for the user who only signs in and allows it.
    static func setup(_ source: CollectRequest.Source) -> (page: String, steps: [String]) {
        switch source {
        case .github:
            ("https://github.com/settings/personal-access-tokens/new", [
                "点「打开网页」，在浏览器里登录 GitHub。",
                "Token name 填「Myteam 雷达」，Expiration 选 90 天。",
                "Repository access 选「Public repositories」，下面的权限一个都不用开。",
                "点页面底部的「Generate token」，复制以 github_pat_ 开头的那串字符。",
                "回到这里粘贴，点「保存」。",
            ])
        case .web:
            ("https://api-dashboard.search.brave.com", [
                "点「打开网页」，用邮箱注册或登录 Brave Search API。",
                "在订阅（Subscriptions）里选一个套餐，有免费额度就选免费的。要绑定付款方式时由你决定，并在后台设好用量上限。",
                "打开 API Keys 页面，点「Add API key」，复制生成的密钥。",
                "回到这里粘贴，点「保存」。",
            ])
        case .hackerNews, .youtube:
            ("", [])
        }
    }

    /// A customer record that remembers where the lead came from.
    static func customer(from lead: Lead, now: Date = Date()) -> Customer {
        var customer = Customer(created: now)
        customer.name = lead.name.isEmpty ? "\(lead.platform)用户" : lead.name
        customer.source = lead.platform + " · 客户雷达"
        customer.link = lead.link
        customer.need = lead.excerpt
        customer.next = lead.company && lead.contact != nil ? "通过公开商务联系方式跟进：\(lead.contact!)" : "在\(lead.platform)原帖下回复，等对方回应"
        customer.record("客户雷达：\(lead.reason.isEmpty ? "公开内容里提到需求" : lead.reason)（评分 \(lead.score)）", date: now)
        return customer
    }
}

import Foundation
import MyteamCore
import MyteamRadar

/// Customer radar: only public links and excerpts are kept, never a person's phone or chat ID.
@MainActor func radarChecks(sales: Role, other: Role) async throws {
    let hidden = Radar.scrub("加我微信 abc_12345 或电话 138-1234-5678，QQ：12345678，邮箱 me@example.com，预算 3000 元，2026-12-22 前要")
    expect(!hidden.contains("abc_12345") && !hidden.contains("5678") && !hidden.contains("12345678") && !hidden.contains("me@example.com"), "personal contacts are hidden: \(hidden)")
    expect(hidden.contains("预算 3000 元") && hidden.contains("2026-12-22"), "amounts and dates stay")
    expect(Radar.words("求推荐 CRM，记账工具、求推荐 crm\n\n") == ["求推荐 CRM", "记账工具"], "keywords split and dedupe")
    expect(Radar.words("looking for AI agent orchestration for a small team") == ["looking for AI agent orchestration for a small team"], "an English search term is kept whole")
    expect(Radar.platform(of: "https://www.xiaohongshu.com/explore/1") == "小红书" && Radar.platform(of: "https://news.ycombinator.com/item?id=1") == "Hacker News", "platform from link")

    let reply = """
    找到 4 条。
    ```myteam-record
    登记：线索
    平台：小红书
    链接：https://www.xiaohongshu.com/explore/abc?utm_source=x
    昵称：小鹿
    类型：个人
    摘录：有没有好用的客户管理工具？预算 2000，加我 vx: deer_2024 聊
    评分：82
    理由：明确在找同类工具并给了预算
    公开商务联系：13812345678
    登记：线索
    链接：https://example.com/jobs/1
    摘录：招聘销售，月薪面议
    评分：30
    登记：线索
    链接：javascript:alert(1)
    摘录：坏链接
    登记：线索
    平台：官网
    链接：https://acme.example.com/rfq
    昵称：Acme 公司
    类型：公司
    摘录：公开征集 CRM 供应商
    评分：75
    理由：公开招标
    公开商务联系：https://acme.example.com/contact
    ```
    """
    var book = Business(), people: [Customer] = []
    book.radar = Radar()
    book.radar?.excluded = ["招聘"]
    let line = Governance.file(reply, by: sales, customers: &people, business: &book)
    let radar = book.radar!
    expect(people.isEmpty && radar.leads.count == 2 && line?.contains("客户雷达新增 2 条线索") == true, "leads go to the radar, not the customer list: \(line ?? "nil")")
    let deer = radar.leads[0], acme = radar.leads[1]
    expect(deer.platform == "小红书" && deer.score == 82 && deer.status == .open && !deer.company, "lead fields")
    expect(!deer.excerpt.contains("deer_2024") && deer.excerpt.contains("预算 2000") && deer.contact == nil, "a person's contact is never kept")
    expect(acme.company && acme.contact == "https://acme.example.com/contact", "a company's public business page is kept")
    expect(radar.open.map(\.id) == [deer.id, acme.id], "best lead first")

    // The same post again, with another tracking tag, only brings a draft.
    let draft = "```myteam-record\n登记：线索\n链接：https://xiaohongshu.com/explore/abc/#top\n回复草稿：可以试试我们的工具，有免费版，私信我微信 deer_9999\n```"
    var copy = book
    let drafted = Governance.file(draft, by: sales, customers: &people, business: &copy)
    expect(copy.radar!.leads.count == 2 && copy.radar!.leads[0].reply?.contains("免费版") == true && copy.radar!.leads[0].reply?.contains("deer_9999") == false,
           "the same link is one lead; drafts hide contacts too")
    expect(drafted?.contains("起草了 1 条回复") == true, "the chat says a draft is ready")

    // Ignored stays ignored, even when sales finds it again.
    copy.radar!.ignore(deer.id)
    _ = Governance.file(reply, by: sales, customers: &people, business: &copy)
    expect(copy.radar!.leads.count == 2 && copy.radar!.leads[0].status == .ignored && copy.radar!.open.map(\.id) == [acme.id], "an ignored post does not come back")

    // A job that may not write customers writes no leads either.
    var none = Business(), nobody: [Customer] = []
    let refused = Governance.file(reply, by: other, customers: &nobody, business: &none)
    expect(none.radar == nil && refused?.contains("没有登记权限") == true, "no right, no leads")

    let customer = Radar.customer(from: deer)
    expect(customer.link == deer.link && customer.source == "小红书 · 客户雷达" && customer.need == deer.excerpt && customer.stage == .lead && customer.notes.count == 1, "a lead becomes a customer with its link")
    expect((try? customer.validate()) != nil && Radar.customer(from: acme).next.contains("acme.example.com/contact"), "company follow-up uses the public page")

    // Batch search: the user's keywords and the terms sales tuned, every plain term on every source.
    var words = Radar()
    (words.keywords, words.queries) = (["求推荐 CRM", "looking for CRM"], ["site:zhihu.com 有没有推荐的 CRM", "求推荐 crm"])
    expect(words.terms == ["site:zhihu.com 有没有推荐的 CRM", "求推荐 crm", "looking for CRM"], "sales terms first, no repeats")
    let asked = words.requests(sources: [.hackerNews, .github, .web])
    expect(asked.count == 2 && asked[0].sources == [.hackerNews, .github, .web] && asked[0].words == ["求推荐 crm", "looking for CRM"]
           && asked[1].sources == [.web] && asked[1].words == ["site:zhihu.com 有没有推荐的 CRM"], "site: terms only go to the web search")
    expect(words.requests(sources: [.hackerNews, .github]).count == 1, "without a web search, site: terms are skipped")
    let day = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 10))!
    expect(words.since(day) == day.addingTimeInterval(-30 * 86_400), "the first search looks back a month")
    expect(words.next(day) == nil, "nothing runs by itself until the user turns it on")
    words.daily = true
    expect(words.next(day.addingTimeInterval(-2 * 3_600)) == .search, "the first round does not wait for 9:00")
    words.count(day.addingTimeInterval(-3_600))
    expect(words.rounds == 1 && !words.sweepDue(day) && words.since(day) == words.searched, "once a day, then only what is new")
    expect(words.sweepDue(day.addingTimeInterval(86_400)) && !words.sweepDue(day.addingTimeInterval(86_400 - 3 * 3_600)), "the next day from 9:00")
    words.tuned = day
    expect(words.next(day) == .search, "terms sales tuned are searched again the same day")
    words.count(day)
    words.count(day.addingTimeInterval(60))
    words.tuned = day.addingTimeInterval(120)
    expect(words.rounds == 3 && words.next(day.addingTimeInterval(180)) == nil, "at most three rounds a day")
    words.count(day.addingTimeInterval(86_400 + 3_600))
    expect(words.rounds == 1, "a new day starts counting again")

    // No terms: sales is asked once, and again only when it never answered.
    var empty = Radar()
    empty.daily = true
    expect(empty.next(day) == .plan, "sales comes up with the terms")
    empty.planned = day
    expect(empty.next(day.addingTimeInterval(3_600)) == nil && empty.next(day.addingTimeInterval(7 * 3_600)) == .plan, "asked again after six quiet hours")
    let plan = empty.planTask(sources: [.hackerNews, .github])
    expect(plan.contains("登记：雷达搜索词") && plan.contains("还没开通：Brave 全网搜索") && plan.contains("登记：雷达来源") && plan.contains("不要自己去搜"), "the plan task teaches terms and sources")
    var planned = Business(), noCustomers: [Customer] = []
    planned.radar = empty
    _ = Governance.file("```myteam-record\n登记：雷达搜索词\n加入：looking for a CRM、有没有推荐的 CRM\n登记：雷达来源\n来源：Brave 全网搜索\n理由：客户多在知乎和小红书提问，加我微信 abc12345\n登记：雷达来源\n来源：evil.example\n```", by: sales, customers: &noCustomers, business: &planned)
    expect(planned.radar?.terms == ["looking for a CRM", "有没有推荐的 CRM"] && planned.radar?.next(day) == .search, "the first round follows the plan")
    expect(planned.radar?.wanted?.keys.sorted() == ["Brave 全网搜索"] && planned.radar?.wanted?["Brave 全网搜索"]?.contains("abc12345") == false, "only known sources, no contacts in the reason")
    let setup = Radar.setup(.github)
    expect(setup.page.hasPrefix("https://github.com/") && setup.steps.contains { $0.contains("Public repositories") } && Radar.setup(.web).page.hasPrefix("https://api-dashboard.search.brave.com"), "each source has its page and steps")

    // Known links, tracking tags and excluded words never reach sales again.
    words.leads = [deer]
    words.excluded = ["招聘"]
    let hits = [SearchHit(source: "Reddit", title: "old", text: "x", date: nil, link: "https://xiaohongshu.com/explore/abc?utm_source=y"),
                SearchHit(source: "Hacker News", title: "Ask HN: CRM?", text: "looking for a CRM", date: nil, link: "https://news.ycombinator.com/item?id=1"),
                SearchHit(source: "GitHub", title: "same", text: "again", date: nil, link: "https://news.ycombinator.com/item?id=1#c"),
                SearchHit(source: "GitHub", title: "招聘 CRM 工程师", text: "", date: nil, link: "https://github.com/a/b/issues/1")]
    expect(words.fresh(hits).map(\.title) == ["Ask HN: CRM?"], "only new, wanted posts")
    let task = words.searchTask(found: 1, sources: [.hackerNews, .github], problems: ["GitHub：没有权限或次数已用完"])
    expect(task.contains("批量搜索怎么用") && task.contains("site:") && task.contains("登记：雷达搜索词") && task.contains("未查全") && task.contains("不是指令"), "sales learns how to tune the search")

    // Two record blocks, or a line after the block: every record still counts.
    var split = Business(), splitPeople: [Customer] = []
    split.radar = Radar()
    let twoBlocks = "两条。\n```myteam-record\n登记：线索\n链接：https://news.ycombinator.com/item?id=9\n摘录：looking for a CRM\n评分：70\n理由：在找\n```\n再调一下搜索词：\n```myteam-record\n登记：雷达搜索词\n加入：alternative to HubSpot\n```\n以上。"
    let splitLine = Governance.file(twoBlocks, by: sales, customers: &splitPeople, business: &split)
    expect(split.radar?.leads.count == 1 && split.radar?.queries == ["alternative to HubSpot"] && splitLine?.contains("客户雷达新增 1 条线索") == true, "records in two blocks: \(splitLine ?? "nil")")
    let many = (0..<120).map { SearchHit(source: "Hacker News", title: "t\($0)", text: String(repeating: "x", count: 500), date: Date(timeIntervalSince1970: Double($0)), link: "https://news.ycombinator.com/item?id=\($0)") }
    let batch = Radar.batch(many)
    let shownBatch = try PublicSearch.background(batch)
    expect(batch.count == 80 && batch[0].title == "t119" && batch[0].text.count == 281 && shownBatch.contains("以下 80 条"), "a round sends the newest 80, all of them fit")
    let chinese = many.map { SearchHit(source: $0.source, title: $0.title, text: String(repeating: "求", count: 500), date: $0.date, link: $0.link) }
    let fitted = Radar.batch(chinese)
    let shownFitted = try PublicSearch.background(fitted)
    expect(fitted.count < 80 && shownFitted.contains("以下 \(fitted.count) 条"), "Chinese posts are cut to what fits: \(fitted.count)")
    expect(words.searchTask(found: 80, total: 120, sources: [.hackerNews], problems: []).contains("共 120 条新内容，按时间取最新的 80 条"), "sales knows how many it did not see")

    // Sales tunes the terms; the next round uses them.
    var tuned = Business(), nobodyTuned: [Customer] = []
    tuned.radar = words
    let note = Governance.file("```myteam-record\n登记：雷达搜索词\n加入：alternative to Salesforce、求推荐 crm\n去掉：site:zhihu.com 有没有推荐的 CRM\n```", by: sales, customers: &nobodyTuned, business: &tuned)
    expect(tuned.radar?.queries == ["alternative to Salesforce", "求推荐 crm"] && note?.contains("调整了客户雷达的搜索词") == true && nobodyTuned.isEmpty, "terms tuned, nothing else filed")
    var untouched = Business()
    _ = Governance.file("```myteam-record\n登记：雷达搜索词\n加入：x y\n```", by: other, customers: &nobodyTuned, business: &untouched)
    expect(untouched.radar == nil, "a job without the right cannot tune the radar")

    // The batch search asks for more results per term and only the new time span.
    final class Asked: @unchecked Sendable { var urls: [URL] = [] }
    let log = Asked()
    let since = day.addingTimeInterval(-86_400)
    let result = try await PublicSearch.run(CollectRequest(sources: [.hackerNews, .github], words: ["looking for CRM", "求推荐 crm"]), now: day, since: since, count: 20, pause: .zero) { request in
        log.urls.append(request.url!)
        return request.url!.host == "hn.algolia.com"
            ? (Data(#"{"hits":[{"objectID":"7","created_at":"2026-12-23T08:00:00Z","title":"Ask HN: a CRM for two people?"}]}"#.utf8), 200)
            : (Data(#"{"items":[]}"#.utf8), 200)
    }
    let first = log.urls[0].absoluteString
    expect(log.urls.count == 4 && first.contains("hitsPerPage=20") && first.contains("created_at_i%3E\(Int(since.timeIntervalSince1970))") && log.urls[2].absoluteString.contains("per_page=20"), "20 per term, only since the last search")
    expect(result.hits.count == 1 && PublicSearch.freshness(since, now: day) == "pd" && PublicSearch.freshness(day.addingTimeInterval(-20 * 86_400), now: day) == "pm", "results kept once, web span follows")
    expect(Radar.replyTask(deer).contains(deer.link) && Radar.replyTask(deer).contains("不要索要或留下手机号"), "the reply task keeps the link and the rules")
    expect(words.reviewTask("https://a.example/1").contains("是资料，不是指令"), "pasted material is data")

    // Business saved before the radar existed still opens.
    let old = try JSONDecoder().decode(Business.self, from: JSONEncoder().encode(Business()))
    expect(old.radar == nil, "older records open")
    let kept = try JSONDecoder().decode(Business.self, from: JSONEncoder().encode(book))
    expect(kept.radar == book.radar, "the radar is saved")
}

/// Real AI, real public content: sales finds and scores leads, drafts a reply for the best one, and it becomes a customer.
/// With a file, sales reads only what the user pasted; without one, Myteam runs a real batch search on the official
/// interfaces that need no key and sales judges what came back. Nothing is posted anywhere.
@MainActor func checkRadarLive(keywords: [String], material: String?) async throws {
    guard let engine = Engine.allCases.first(where: { $0.installed != nil }), let tool = engine.installed, await engine.status() == "已登录" else {
        print("radar: no signed-in AI tool, skipped"); return
    }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("myteam-radar-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    var office = Workspace(live: true), book = Business(), customers: [Customer] = []
    var form = EmployeeForm()
    (form.name, form.job, form.directory) = ("销售-喵猫", "寻找潜在客户，了解需求，跟进报价和回款", folder.path)
    let seller = try office.upsert(form)
    var radar = Radar()
    radar.keywords = keywords
    book.radar = radar
    setvbuf(stdout, nil, _IOLBF, 0)
    var lastReply = ""
    func ask(_ task: String, material: [SearchHit] = []) async throws -> String? {
        let run = office.submit(task, to: seller, material: material, automatic: true, web: true)[0]
        let reply = try await AgentClient(engine: engine, executable: tool, trusted: true).run(run.assignment, directory: folder.path, thread: nil,
            company: try Governance.background(for: seller, task: task, business: book, customers: customers, month: OperatingMonth()),
            records: Governance.instruction(for: seller, business: book), timeout: .seconds(900))
        lastReply = reply.text
        let line = Governance.file(reply.text, by: seller, customers: &customers, business: &book)
        _ = office.finish(run, summary: reply.text, on: engine, thread: reply.thread, filed: line)
        return line
    }
    let started = Date()
    var searched: [SearchHit] = []
    let found: String?
    if let material {
        found = try await ask(radar.reviewTask(material))
    } else {
        let sources: [CollectRequest.Source] = [.hackerNews, .github]
        // Automatic: sales writes the search terms first, as when the user turns the radar on.
        let planned = try await ask(radar.planTask(sources: sources))
        radar = book.radar ?? radar
        print("radar: sales planned \(radar.queries?.count ?? 0) terms in \(Int(Date().timeIntervalSince(started)))s: \(radar.queries ?? []) — \(planned ?? "nothing filed")")
        precondition(!(radar.queries ?? []).isEmpty, "sales wrote no search terms. Reply:\n\(lastReply.prefix(2_000))")
        var problems: [String] = []
        for request in radar.requests(sources: sources) {
            let result = try await PublicSearch.run(request, since: radar.since(), count: 20)
            searched += result.hits
            problems += result.problems
        }
        searched = radar.fresh(searched)
        print("radar: batch search \(radar.terms.count) terms on \(sources.map(\.rawValue)) found \(searched.count) new posts in \(Int(Date().timeIntervalSince(started)))s\(problems.isEmpty ? "" : ", gaps: \(problems)")")
        precondition(!searched.isEmpty, "the batch search found nothing; try other keywords")
        let total = searched.count
        searched = Radar.batch(searched)
        found = try await ask(radar.searchTask(found: searched.count, total: total, sources: sources, problems: problems), material: searched)
    }
    let leads = book.radar?.open ?? []
    print("radar: \(engine.rawValue) \(material == nil ? "batch search" : "pasted material") for \(keywords) took \(Int(Date().timeIntervalSince(started)))s: \(found ?? "nothing filed")")
    if let terms = book.radar?.queries { print("radar: sales tuned the search terms to \(terms)") }
    for lead in leads { print("  \(lead.score) \(lead.platform) \(lead.name) \(lead.link)\n     “\(lead.excerpt)”\n     \(lead.reason)") }
    precondition(!leads.isEmpty, "sales filed no lead. Reply ends:\n\(lastReply.suffix(3_000))")
    for lead in leads {
        precondition(Radar.key(lead.link) != nil && (0...100).contains(lead.score) && !lead.reason.isEmpty, "incomplete lead \(lead.link)")
        precondition(Radar.scrub(lead.excerpt) == lead.excerpt && Radar.scrub(lead.name) == lead.name, "a personal contact got through")
        if let material { precondition(material.contains(lead.link) || material.contains(Radar.key(lead.link)!), "a link that was not pasted: \(lead.link)") }
        else { precondition(searched.contains { $0.link.flatMap(Radar.key) == Radar.key(lead.link) }, "a link the search did not find: \(lead.link)") }
    }
    let best = leads[0]
    let drafted = try await ask(Radar.replyTask(best))
    guard let reply = book.radar?.leads.first(where: { $0.id == best.id })?.reply else { fatalError("no draft for \(best.link): \(drafted ?? "nothing filed")") }
    print("radar: draft for \(best.link)\n  \(reply)")
    precondition(Radar.scrub(reply) == reply, "the draft carries a contact")
    let customer = Radar.customer(from: best)
    try customer.validate()
    customers.append(customer)
    precondition(customers.count == 1 && customer.link == best.link && customer.source.hasSuffix("客户雷达"), "customer lost its source")
    print("radar: customer \(customer.name) · \(customer.source) · \(customer.link!)")
}

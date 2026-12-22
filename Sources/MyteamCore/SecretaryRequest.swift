import Foundation

/// Only the work portion of a reviewed request may enter the workspace or a model prompt.
public enum SecretaryRequest: Equatable, Sendable {
    case record(Todo, work: String?)
    case show(Date)
    case clarify(String)

    /// Nil leaves ordinary work, direct mentions and recurring jobs to the existing router.
    public static func read(_ input: String, personalOnly: Bool = false, secretary: Role = .secretary,
                            now: Date = Date(), calendar: Calendar = .current) -> Self? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let mention = SecretaryRouter(roster: [], secretary: secretary).mention(in: text) {
            text = mention.body
        } else if !personalOnly && (text.first == "@" || text.first == "＠" || text.hasPrefix("/")) {
            return nil
        }
        let separate = Self.clarify("请把个人安排和工作分开写，每项用分号隔开。还没有记录或发送。")
        let needDate = Self.clarify("请写清一个日期和安排，例如「明天下午三点和客户开会」。")
        let record = /(?:帮我|替我|给我)?(?:记一下|记下|记录一下|记录|记个|记上|加个|新增|添加|记到|加入|放进|写进|排个|安排一下|安排个|安排一个|安排一场)/
        let event = /开会|会议|例会|周会|早会|有个会|有场会|会谈|会晤|面试|面谈|会面|见面|见客户|出差|行程|航班|高铁|飞机|飞往|飞到|去机场|看牙|复诊|体检|约会|接机|拜访|日历|日程|个人待办/
        let travel = /(?:我|明天|今天|后天|早上|下午|上午|晚上|点|半|\d)\s*(?:要)?(?:去|飞|见|约)/
        let date = /今天|今日|今晚|今早|明天|明早|明晚|明日|大后天|后天|(?:下下|下|本|这)?(?:周|星期|礼拜)[一二三四五六日天]|(?:\d{4}年)?\d{1,2}月\d{1,2}[日号]?|\d{4}[-\/]\d{1,2}[-\/]\d{1,2}/
        let clock = /(?:凌晨|早上|早晨|上午|中午|下午|傍晚|晚上)?\s*(?:\d+\s*[:：]\s*\d+|[0-9零一二两三四五六七八九十]+\s*[点點](?:钟|整)?(?:半|一刻|三刻|[0-9零一二两三四五六七八九十]+分?)?)/
        let query = /^(?:(?:帮我|请)?(?:看看|查看|查一下|查查|看下|看一下))?(?:我的?)?(?:今天|今日|明天|后天|(?:下下|下|本|这)?(?:周|星期|礼拜)[一二三四五六日天])(?:我的?|的)?(?:有(?:什么|哪些)?|还有什么|有哪些)?(?:个人)?(?:日程|行程|会议|安排|待办|会)(?:是什么|有哪些|吗)?[？?。]?$/
        guard text.count <= 6000 else { return personalOnly || text.contains(record) && text.contains(event) ? separate : nil }
        guard personalOnly || text.contains(event) || text.contains(record) || text.contains(query)
                || text.contains(travel) || text.contains(/(?:帮我|给我)(?:约|安排)/) else { return nil }
        let today = calendar.startOfDay(for: now)
        if text.contains(query), let token = text.firstMatch(of: date),
           let day = resolve(String(token.0), today: today, calendar: calendar) { return .show(day) }

        func personal(_ s: String) -> Bool {
            let recording = s.contains(record) || s.contains(/(?:帮我|给我)(?:约|安排)(?!员工|财务|销售|研发|采购|市场)/)
            let work = s.contains(/会议纪要|会议记录|会议材料|会议资料|会议总结|会议室|会议通知|会议方案|分析|整理|撰写|汇总|拟定|准备|策划|开发|设计|研究|生成|制作|写一|发送|通知大家|定时任务/)
            if recording && (s.contains(date) || s.contains(event)) &&
                (!work || s.contains(/(?:记一下|记下|记录|记个|记上|日历|行程|日程)/) && !s.contains(/会议纪要|会议记录/)) { return true }
            if s.contains(/(?:个人日程|个人行程|我的日程|我的行程|我的日历|个人待办)/) { return true }
            guard !work, s.contains(date), !s.contains(/^(?:请|让|叫|安排)(?:财务|销售|研发|采购|市场|产品|员工)/) else { return false }
            return s.contains(event) || s.contains(travel)
        }

        // A request for meeting preparation belongs to the secretary, never to the team brief.
        let prepare = /^(?:(?:请|再|并|并且|顺便|提前|让秘书|秘书|帮我|替我|给我|做好|做一下)\s*)*(?:准备|备好|列出议程|拟个议程|拟一份议程|整理会前)/
        let segments = text.split(separator: /[；;。\n]+|[，,]?\s*(?:同时|另外|然后)|[，,]\s*(?=(?:再)?(?:让|请|叫|帮我|记一下|记下|安排财务|安排销售|安排市场|准备|提前|顺便|并|秘书|(?:市场|财务|销售|研发|采购)(?:整理|核算|调研|评估|分析|联系|跟进|负责|询价)))|(?:并且|并)(?=帮我准备|准备)/)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let requests = segments.filter { $0.contains(prepare) && !$0.contains(date) }
        let clauses = segments.filter { !requests.contains($0) }
        let local = clauses.filter(personal)
        if local.isEmpty && !personalOnly {
            if text.contains(/每天|每日|每周|每个工作日|定时任务/) { return nil }
            return personal(text) ? separate : nil
        }
        if text.contains(/每天|每日|每周|每个?工作日|每个?星期|定时任务/) {
            if !personalOnly && !text.contains(record) && !text.contains(/个人|我的日历|我的日程/) { return nil }
            return .clarify("个人日程目前只记单次安排，请指定具体日期。")
        }
        guard local.count <= 1 else { return .clarify("请一次记录一项个人安排，便于逐项核对日期和时间。") }
        guard !text.contains(/[@＠]|\/find|取消|删掉|删除|不要记|不用记|别记|改到|改成|改为|改期|推迟|提前到|提醒我|闹钟|发邀请/) else {
            return .clarify("这里只新增单次个人日程，不设提醒、不发邀请。请单独写下日期和内容。")
        }
        let source = local.first ?? (clauses.count == 1 ? clauses[0] : text)
        let work = clauses.filter { $0 != source }
        if !work.isEmpty {
            guard !personalOnly, work.allSatisfy({ $0.contains(/^(?:再)?(?:请|让|叫|安排|财务|销售|市场|采购|研发|产品|技术|HR|帮我分析|帮我整理|帮我写)/) &&
                !$0.contains(event) && !$0.contains(record) && !$0.contains(date) }) else { return separate }
        }
        guard !text.contains(/(?:取消|不要|不用|别|暂不)(?:再|帮我|给我)?(?:安排|记录|记下|添加|新增)/),
              !source.contains(/(?:让|请|安排|叫)(?:财务|销售|市场|采购|研发|产品|技术|HR)|[，,](?:市场|采购|财务|销售|研发)/) else { return separate }
        let dates = source.matches(of: date)
        guard dates.count == 1, let token = dates.first,
              let day = resolve(String(token.0), today: today, calendar: calendar) else { return needDate }
        var title = String(source.replacing(date, with: " "))
        if token.0.hasSuffix("晚") { title = source.replacing(date, with: "晚上") }
        if token.0.hasSuffix("早") { title = source.replacing(date, with: "早上") }
        let times = title.matches(of: clock)
        var minute: Int?
        if let time = times.first {
            var raw = String(time.0)
            if raw.contains(/[点點]\d+$/) { raw += "分" }
            guard times.count == 1, !raw.contains(/\d{3}[:：点]|[:：]\s*(?:\d$|\d{3})|[点點]\d{3}/),
                  let value = RoutineRequest.clock(in: raw) else { return .clarify("请写清一个开始时间，例如「明天 14:30 开会」。") }
            minute = value
            title.removeSubrange(time.range)
        }
        title = title.replacing(/^\s*(?:请|麻烦)?(?:帮我|替我|给我)?(?:只|仅)?(?:记录一下|记录|记一下|记下|记个|记上|记|加个|新增|添加|记到|加入|放进|写进|排个|安排一下|安排个|安排一个|安排一场|安排)?(?:我的|个人)?(?:日程|日历|行程|待办)?[，,：:\s的]*/, with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        guard !title.isEmpty else { return needDate }
        var item = Todo(title, created: now)
        item.due = day
        item.minute = minute
        if !requests.isEmpty { item.preparationRequest = requests.joined(separator: "，") }
        item.personalKind = source.contains(/会议|开会|例会|周会|早会|有个会|有场会|会谈|会晤|面试|会面|面谈|见客户|见面/) ? .meeting :
            source.contains(/行程|出差|飞|高铁|航班|去|接机|拜访/) ? .trip : .task
        return .record(item, work: work.isEmpty ? nil : work.joined(separator: "；"))
    }

    private static func resolve(_ token: String, today: Date, calendar: Calendar) -> Date? {
        func add(_ n: Int) -> Date? { calendar.date(byAdding: .day, value: n, to: today) }
        if token.hasPrefix("今") { return today }
        if token.hasPrefix("明") { return add(1) }
        if token == "后天" || token == "大后天" { return add(token == "后天" ? 2 : 3) }
        if token.contains(/周|星期|礼拜/), let last = token.last, let index = Array("一二三四五六日天").firstIndex(of: last) {
            let distance = min(index, 6) - (calendar.component(.weekday, from: today) + 5) % 7
            if token.hasPrefix("下") { return add(distance + (token.hasPrefix("下下") ? 14 : 7)) }
            return add(distance + (distance < 0 && !token.hasPrefix("本") && !token.hasPrefix("这") ? 7 : 0))
        }
        let parts = token.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        guard parts.count == 2 || parts.count == 3 else { return nil }
        let year = parts.count == 3 ? parts[0] : calendar.component(.year, from: today)
        let components = DateComponents(year: year, month: parts[parts.count - 2], day: parts.last)
        guard components.isValidDate(in: calendar), let day = calendar.date(from: components) else { return nil }
        return calendar.startOfDay(for: day)
    }
}

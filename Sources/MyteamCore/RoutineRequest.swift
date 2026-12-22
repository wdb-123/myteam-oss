import Foundation

/// Reads "每天早上 8 点半让财务……" from the chat. Runs on this Mac; the user checks the form before anything is saved.
public struct RoutineRequest: Equatable, Sendable {
    public var at = 8 * 60 + 30
    /// No time was given, so the usual one is offered.
    public var guessed = true
    public var days: [Int] = []
    public var title = ""
    public var folder: String?
    public var web = false

    public init?(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count <= 6_000 else { return nil }
        func has(_ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }
        let daily = has("每[天日](?!任务)|天天|每早|每晚|每个?(早上|上午|中午|下午|晚上)"), work = has("(每个?)?工作日")
        let week = text.firstMatch(of: /每个?(?:周|星期|礼拜)([一二三四五六日天](?:(?:\s|、|和|跟|,|，|及|周|星期|礼拜)*[一二三四五六日天](?![个份篇点十次样家天]))*)/)
        let named = has("定时任务|每日任务|每天任务|定时(的|地|给|帮|让|做|执行|发|提醒|整理|准备)")
        let clock = Self.clock(in: text)
        guard daily || work || week != nil || named && clock != nil else { return nil }
        // "每天的销售额怎么看？" asks about every day. It does not ask for something every day.
        let asksFor = has("(给我|帮我|帮忙|替我|提醒|让|叫|派|安排|准备|整理|汇总|检查|搜集|收集|生成|写一|做一|发一|出一|看一下|查一)")
        let asks = has("([？?]|吗|呢|怎么样|多少|为什么)\\s*$") && !has("(可以|能|能不能|可不可以|行)吗?\\s*[？?]?\\s*$")
        guard named || (clock != nil || asksFor) && !asks else { return nil }
        guard !has("(取消|删除|删掉|停掉|暂停|修改|关掉|不要|别再).{0,12}(定时|每日任务|每天)") else { return nil }

        if let clock { at = clock; guessed = false }
        else if has("每晚|晚上") { at = 20 * 60 } else if has("下午") { at = 14 * 60 } else if has("中午") { at = 12 * 60 }
        if let week {
            let order: [Character: Int] = ["日": 1, "天": 1, "一": 2, "二": 3, "三": 4, "四": 5, "五": 6, "六": 7]
            days = Set(week.1.compactMap { order[$0] }).sorted()
        } else if work { days = [2, 3, 4, 5, 6] }
        web = has("联网|上网|网上|搜索|新闻|行业|财报|上市公司|公告|竞品|竞争对手|行情|政策|论文|公开资料|热点|(?i)(news|reddit|github|twitter|youtube)")
        if let path = text.firstMatch(of: /(?:^|[\s：:到在「“"'])((?:~|\/Users)\/[^\s，。；,;」”"']+)/) { folder = (String(path.1) as NSString).expandingTildeInPath }
        title = Self.title(of: text)
    }

    static func clock(in text: String) -> Int? {
        let numbers: [Character: Int] = ["零": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9]
        func number(_ text: Substring) -> Int? {
            if let value = Int(text) { return value }
            let parts = text.split(separator: "十", omittingEmptySubsequences: false)
            if parts.count == 1 { return text.count == 1 ? text.first.flatMap { numbers[$0] } : nil }
            guard parts.count == 2 else { return nil }
            guard let tens = parts[0].isEmpty ? 1 : parts[0].first.flatMap({ numbers[$0] }), let ones = parts[1].isEmpty ? 0 : parts[1].first.flatMap({ numbers[$0] }) else { return nil }
            return tens * 10 + ones
        }
        var hour: Int?, minute = 0, part: Substring?
        if let m = text.firstMatch(of: /(凌晨|早上|早晨|上午|中午|下午|傍晚|晚上|每早|每晚)?\s*(\d{1,2})\s*[:：]\s*(\d{2})(?!\d)/) {
            (part, hour, minute) = (m.1, Int(m.2), Int(m.3) ?? 60)
        } else if let m = text.firstMatch(of: /(凌晨|早上|早晨|上午|中午|下午|傍晚|晚上|每早|每晚)?\s*(\d{1,2}|[零一二两三四五六七八九十]{1,3})\s*[点點](?![^，。\s]{0,2}(?:建议|意见|内容|要求|想法))(?:钟|整)?\s*(半|一刻|三刻|(?:\d{1,2}|[零一二三四五六七八九十]{1,3})(?=\s*分))?/) {
            // "改大一点" is no time of day.
            if m.2 == "一", m.1 == nil, m.3 == nil, !m.0.hasSuffix("钟"), !m.0.hasSuffix("整") { return nil }
            (part, hour) = (m.1, number(m.2))
            switch m.3 {
            case nil: break
            case "半": minute = 30
            case "一刻": minute = 15
            case "三刻": minute = 45
            case let words?: minute = number(words) ?? 60
            }
        }
        guard var hour, (0..<24).contains(hour), (0..<60).contains(minute) else { return nil }
        if let part, ["下午", "傍晚", "晚上", "每晚"].contains(part), hour < 12 { hour += 12 }
        if part == "中午", hour < 3 { hour += 12 }
        return hour * 60 + minute
    }

    /// Only a suggestion; the form lets the user change it.
    static func title(of text: String) -> String {
        if let quoted = text.firstMatch(of: /[「“"]([^」”"]{2,20})[」”"]/) { return String(quoted.1) }
        var best = ""
        for part in text.components(separatedBy: CharacterSet(charactersIn: "，。；！？\n,;!?")) {
            var words = part
            for pattern in ["@\\S+\\s*", "(凌晨|早上|早晨|上午|中午|下午|傍晚|晚上)?\\s*(\\d{1,2}\\s*[:：]\\s*\\d{2}|[\\d零一二两三四五六七八九十]{1,3}\\s*点(钟|整|半|一刻|三刻|[\\d零一二三四五六七八九十]{1,3}分)?)",
                            "每(天|日|早|晚|个?工作日|个?(周|星期|礼拜)[一二三四五六日天]((、|和|跟|及|周|星期|礼拜)*[一二三四五六日天])*)(都|的)?|工作日|以后|定时(的|地)?|(设|建|加)(置|定|一)?个?.{0,2}任务",
                            "^\\s*(你这样|你)?\\s*(让|请|叫|派|安排)\\S{1,8}?(?=给|帮|做|准备|整理|汇总|检查|搜|收|生成|写|出|查|看|\\s|$)",
                            "(给|帮|替)(我|我们|公司)", "(准备|整理|汇总|生成|搜集|收集|检查|写|做|出|发|查|看)?(一下|一份|一个|一篇)"] {
                words = words.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
            }
            words = words.filter { !"/:\\「」“”\"".contains($0) }.trimmingCharacters(in: .whitespacesAndNewlines)
            if words.count >= 4 { best = words; break }
            if words.count > best.count { best = words }
        }
        return best.count < 2 ? "每日任务" : String(best.prefix(18)).trimmingCharacters(in: .whitespaces)
    }
}

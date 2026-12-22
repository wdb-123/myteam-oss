import Foundation

/// A single comparable row or column, never a mix of units or a guess from prose.
public struct ReportSeries: Sendable {
    public struct Point: Sendable {
        public let label: String
        public let value: Double
        public let original: String
    }

    public let name: String
    public let unit: String
    public let points: [Point]
    public let chronological: Bool
    public let isTrend: Bool

    /// Compare the final two observations. A signed or zero baseline is
    /// ambiguous as a percentage, so show the absolute difference instead.
    public var change: String? {
        guard chronological, points.count >= 2 else { return nil }
        let last = points[points.count - 1].value
        let previous = points[points.count - 2].value
        let delta = last - previous
        let relative = previous > 0 && last >= 0 && unit != "%"
        let number = relative ? delta / previous * 100 : delta
        guard number.isFinite else { return nil }
        let suffix = relative ? "%" : unit == "%" ? " 个百分点" : unit
        let text = number.formatted(.number.precision(.fractionLength(0...2)))
        return (number > 0 ? "+" : "") + text + suffix
    }

    private static func number(_ cell: String) -> (Double, String)? {
        let text = cell.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "，", with: ",")
            .replacingOccurrences(of: "−", with: "-").replacingOccurrences(of: "％", with: "%")
        guard let match = text.wholeMatch(of: /^([¥￥$€£]?)([+-]?(?:[0-9]{1,3}(?:,[0-9]{3})+|[0-9]+)(?:\.[0-9]+)?)(%|[万亿千百]*(?:美元|元|人民币|[件台人家吨套笔单个次份])|万|亿|倍|小时|天|个月|分钟|USD|CNY|RMB|[kKmMbB])?$/),
              let value = Double(match.2.replacingOccurrences(of: ",", with: "")),
              value.isFinite, abs(value) < 1e20 else { return nil }
        return (value, String(match.1) + String(match.3 ?? ""))
    }

    public static func statedUnit(_ text: String) -> String? {
        guard let match = text.firstMatch(of: /(?:单位[为:：]?|[(（])\s*([万亿千百]*(?:美元|人民币|元|件|台|人|家|吨|套|笔|单|个|次|份)|%|倍|USD|CNY|RMB|万|亿)(?:[)），,。；;\s]|$)/) else { return nil }
        return String(match.1)
    }

    private struct Period {
        let kind: String
        let order: Int
        init?(_ label: String) {
            let s = label.uppercased().replacingOccurrences(of: " ", with: "")
                .replacingOccurrences(of: "第一季度", with: "Q1").replacingOccurrences(of: "第二季度", with: "Q2")
                .replacingOccurrences(of: "第三季度", with: "Q3").replacingOccurrences(of: "第四季度", with: "Q4")
            if let m = s.wholeMatch(of: /(?:FY)?((?:19|20)[0-9]{2})(?:年|年度)?(上半年|下半年|前三季度|全年)?/) {
                kind = String(m.2 ?? "年")
                order = Int(m.1)!
            } else if let m = s.wholeMatch(of: /(?:(?:FY)?((?:19|20)[0-9]{2})[年.-]?)?Q([1-4])/) {
                kind = m.1 == nil ? "Q" : "年Q"
                order = (m.1.flatMap { Int($0) } ?? 0) * 4 + Int(m.2)!
            } else if let m = s.wholeMatch(of: /((?:19|20)[0-9]{2})[年.\/-](0?[1-9]|1[0-2])(?:[月.\/-](0?[1-9]|[12][0-9]|3[01])日?|月)?/) {
                kind = m.3 == nil ? "年月" : "年月日"
                let year = Int(m.1)!, month = Int(m.2)!
                if let day = m.3.flatMap({ Int($0) }) {
                    var calendar = Calendar(identifier: .gregorian)
                    calendar.timeZone = .gmt
                    guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day)),
                          calendar.component(.day, from: date) == day else { return nil }
                    order = Int(date.timeIntervalSince1970 / 86400)
                } else { order = year * 12 + month }
            } else if let m = s.wholeMatch(of: /(0?[1-9]|1[0-2])月/) {
                kind = "月"
                order = Int(m.1)!
            } else if let weekday = s.wholeMatch(of: /(?:周|星期|礼拜)([一二三四五六日天])/),
                      let index = ["一","二","三","四","五","六","日","天"].firstIndex(of: String(weekday.1)) {
                kind = "星期"
                order = min(6, index)
            } else { return nil }
        }
    }

    /// Accept both "metric | 2024 | 2025" and "quarter | revenue | cost".
    /// Comparisons without a time axis are always bars.
    public static func extract(_ rows: [[String]], unit: String? = nil) -> [Self] {
        guard let header = rows.first, header.count >= 2, header.count <= 80,
              rows.count >= 2, rows.count <= 500,
              rows.allSatisfy({ $0.count == header.count }) else { return [] }
        let body = rows.dropFirst()
        let dates = header.indices.dropFirst().filter { Period(header[$0]) != nil }
        func series(_ name: String, _ cells: [(String, String)], time: Bool) -> Self? {
            guard !name.isEmpty, (2...48).contains(cells.count),
                  Set(cells.map(\.0)).count == cells.count else { return nil }
            var points: [Point] = []
            var units = Set<String>()
            var periods: [Period] = []
            for (label, cell) in cells {
                guard !label.isEmpty, let (value, suffix) = number(cell) else { return nil }
                units.insert(suffix)
                points.append(Point(label: label, value: value, original: cell))
                if let period = Period(label) { periods.append(period) }
            }
            guard units.count == 1, let suffix = units.first else { return nil }
            var trend = false
            if time {
                guard periods.count == points.count, Set(periods.map(\.kind)).count == 1,
                      Set(periods.map(\.order)).count == points.count else { return nil }
                let orders = periods.map(\.order).sorted()
                let gaps = zip(orders.dropFirst(), orders).map { $0 - $1 }
                trend = orders.count >= 3 && Set(gaps).count == 1
                points = zip(periods, points).sorted { $0.0.order < $1.0.order }.map(\.1)
            } else if !periods.isEmpty { return nil }
            let scale = suffix.isEmpty ? statedUnit(name) ?? unit ?? "" : suffix
            return Self(name: name, unit: scale, points: points, chronological: time, isTrend: trend)
        }
        if dates.count >= 2 {
            return body.compactMap { row in
                series(row[0], dates.map { (header[$0], row[$0]) }, time: true)
            }
        }
        if !dates.isEmpty { return [] }
        let time = body.allSatisfy { Period($0[0]) != nil }
        if !time && ["指标", "财务指标", "项目指标"].contains(header[0]) && header.count > 2 {
            let indices = header.indices.dropFirst().filter { !["同比", "环比", "变化", "差额", "增幅", "备注"].contains(where: header[$0].contains) }
            guard indices.count > 1 else { return [] }
            return body.compactMap { row in
                series(row[0], indices.map { (header[$0], row[$0]) }, time: false)
            }
        }
        guard time || !["基本信息", "指标", "财务指标", "信息", "时间", "日期", "期间", "季度", "年份"].contains(header[0]) else { return [] }
        return header.indices.dropFirst().compactMap { column in
            let cells = body.filter { !["合计", "小计", "总计"].contains($0[0]) }.map { ($0[0], $0[column]) }
            return series(header[column], cells, time: time)
        }
    }
}

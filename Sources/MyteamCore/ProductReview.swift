import Foundation

public extension Initiative {
    /// Structural checks only. The reviewer must open the sources and judge the claims.
    static func researchGap(_ report: String) -> String? {
        let lines = report.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        var hosts = Set<String>(), names = Set<String>()
        for line in lines where line.hasPrefix("【竞品】") {
            let fields = line.dropFirst(4).components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
            guard fields.count == 3, !fields[0].isEmpty, !fields[2].isEmpty,
                  let url = URL(string: fields[1]), url.scheme == "https", url.user == nil,
                  var host = url.host?.lowercased(), host.contains(".") else { continue }
            if host.hasPrefix("www.") { host.removeFirst(4) }
            hosts.insert(host)
            names.insert(fields[0].lowercased())
        }
        guard hosts.count >= 2, names.count >= 2 else {
            return "待补两家不同来源的竞品，每项单独一行，格式为【竞品】名称 | https://原始页面 | 操作及局限。"
        }
        for tag in ["【用户证据】", "【差异】"] {
            guard lines.contains(where: { $0.hasPrefix(tag) && !$0.dropFirst(tag.count).trimmingCharacters(in: .whitespaces).isEmpty }) else {
                return "调研缺少单独一行的" + tag + "及其依据。"
            }
        }
        return nil
    }

    /// New research also answers from the company's own records. Kept apart from `researchGap`,
    /// so research written before this rule does not block a project that already waits for a decision.
    static func ownEvidenceGap(_ report: String) -> String? {
        let lines = report.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        for tag in ["【现有用户】", "【现有产品】"] {
            let complete = lines.contains { line in
                let body = line.hasPrefix("- ") ? String(line.dropFirst(2)) : line
                guard body.hasPrefix(tag) else { return false }
                let fields = body.dropFirst(tag.count).components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                return fields.count >= 3 && fields.prefix(3).allSatisfy { !$0.isEmpty }
            }
            if !complete { return "调研缺少单独一行的\(tag)，先核对业务系统里的客户、工单和产品记录，没有就写「无」及已查范围。" }
        }
        return nil
    }

    struct MaterialReview: Equatable, Codable, Sendable {
        public let run: UUID
        public let records: [String: String]
        public let approvedAt: Date
        public static let items = ["竞品与用户证据", "定价与回本依据", "宣发渠道与停止条件", "产品版本和实际流程", "网站与移动端预览", "演示视频和文案", "测试数据及复测结果"]
    }

    var materialsApproved: Bool {
        guard let materials, materials.run == reviewID, [.running, .release, .done].contains(stage) else { return false }
        return MaterialReview.items.allSatisfy { materials.records[$0]?.isEmpty == false }
    }

    @discardableResult mutating func approveMaterials(_ run: UUID, records: [String:String]) -> Bool {
        let cleaned = records.mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard run == reviewID, canComplete, remainingPhase == nil,
              step(.acceptance).member == ownerID, ownerID != nil,
              MaterialReview.items.allSatisfy({ (1...1000).contains(cleaned[$0]?.count ?? 0) }),
              Set(cleaned.values).count == MaterialReview.items.count, cleaned.count == MaterialReview.items.count else { return false }
        materials = MaterialReview(run: run, records: cleaned, approvedAt: Date())
        return true
    }
}

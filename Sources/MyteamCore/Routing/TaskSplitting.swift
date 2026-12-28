import Foundation

/// Where one message holds several tasks, and who owns each clause.
extension SecretaryRouter {
    /// Plain commas are usually details. They become task boundaries only when
    /// each clause clearly names a different top-level owner.
    func taskParts(of text: String) -> [Range<String.Index>] {
        let ordinary = Self.parts(of: text)
        guard !text.contains(/[：:]/) else { return ordinary }
        return ordinary.flatMap { splitOwners(in: text[$0]) }
    }

    func splitOwners(in text: Substring) -> [Range<String.Index>] {
        let ordinary = [text.startIndex..<text.endIndex]
        var comma: [Range<String.Index>] = [], start = text.startIndex
        for match in text.matches(of: /[，,、]/) {
            comma.append(start..<match.range.lowerBound)
            start = match.range.upperBound
        }
        comma.append(start..<text.endIndex)
        let useful = comma.filter { !text[$0].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard useful.count > 1 else { return ordinary }
        let owners = useful.map { topOwners(of: text[$0].trimmingCharacters(in: .whitespacesAndNewlines)) }
        let named = owners.flatMap { $0 }
        guard named.count >= 2, Set(named).count >= 2,
              owners.allSatisfy({ $0.count == 1 }) else { return ordinary }
        return useful
    }

    func topOwners(of part: String) -> [Role] {
        let direct = addressed(in: part).map { [$0] } ?? {
            let explicit = explicitRoles(in: part)
            return explicit.isEmpty ? evidence(for: part) : explicit
        }()
        var seen = Set<Role>()
        return direct.compactMap { role in
            let owner = top(of: role)
            return seen.insert(owner).inserted ? owner : nil
        }
    }

    /// Multiple explicit owners in one clause are one collaborative task.
    func collaborators(in part: String) -> [Role]? {
        guard part.contains(/一起|分别|各自|协作|协同|联合|共同|分工|会同/) else { return nil }
        let found = explicitRoles(in: part)
        return found.count > 1 ? found : nil
    }

    func explicitRoles(in part: String) -> [Role] {
        let aliases: [(Role, [String])] = roster.map { role in
            var words = [role.title, role.shortName, role.responsibility] + role.keywords
            words += ["财务", "会计", "采购", "供应商", "销售", "客户", "市场", "产品", "技术", "研发", "数据", "算法", "人事", "招聘"].filter { role.responsibility.contains($0) }
            switch role.department {
            case .hr: words += ["HR", "人事", "招聘"]
            case .engineering: words += ["研发", "技术", "开发", "工程", "架构", "算法", "数据"]
            case .marketing: words += ["市场", "营销", "宣发"]
            case .other: break
            }
            return (role, words)
        }
        var found: [Role] = []
        for (role, words) in aliases where words.contains(where: { contains(part, keyword: $0) }) {
            let owner = top(of: role)
            if !found.contains(owner) { found.append(owner) }
        }
        return found
    }

    static func parts(of text: String) -> [Range<String.Index>] {
        var result: [Range<String.Index>] = [], start = text.startIndex
        for match in text.matches(of: /[，,]?\s*(?:然后(?!呢)|并且|同时|另外|再(?=跑|查|把|检查|运行))|[；;\n]/) {
            result.append(start..<match.range.lowerBound)
            start = match.range.upperBound
        }
        result.append(start..<text.endIndex)
        return result.filter { !text[$0].allSatisfy(\.isWhitespace) }
    }
}

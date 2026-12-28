import Foundation

/// The signs in a request that point at a member, from a name down to shared words.
extension SecretaryRouter {
    /// "大黑，…", "让喵猫写…": the name opens the sentence and the rest is for that member.
    func addressed(in part: String) -> Role? {
        let found = roster.filter { role in
            var names = [role.title, role.shortName]
            if role.shortName.count == 3, role.shortName.unicodeScalars.allSatisfy({ (0x4E00...0x9FFF).contains($0.value) }) { names.append(String(role.shortName.suffix(2))) }
            return names.contains { name in
                part.range(of: "^(让|请|叫|找|问|问问|麻烦|给|交给|派给)?\\s*\(NSRegularExpression.escapedPattern(for: name))(?=[，,：:\\s你帮把去来给看做写查派安]|$)", options: [.regularExpression, .caseInsensitive]) != nil
            }
        }
        if found.count == 1 { return found[0] }
        // A job followed by an action names an owner. Nouns such as “销售数据” do not.
        guard let match = part.firstMatch(of: /^(?:请|让|叫|安排|交给|麻烦|再让)?\s*(研发|市场|销售|采购|财务|产品|HR|技术)\s*(?=评估|调研|分析|整理|负责|核算|询价|联系|跟进|制定|准备|设计|开发|实现|检查|验证|收集|盘点|对接|梳理|做|写|查|算|出一)/) else { return nil }
        let duty = match.1 == "技术" ? "研发" : String(match.1)
        let owners = present(chain(roster.filter { $0.duty == duty }))
        return owners.count == 1 ? owners[0] : nil
    }

    /// The one rule for the reporting hierarchy in routing: a lead answers for its people,
    /// so work and special fields of a member who reports to a lead count as the lead's.
    func top(of role: Role) -> Role { leads[role] ?? role }

    /// The leads of `roles`, in roster order.
    func chain(_ roles: [Role]) -> [Role] {
        let tops = Set(roles.map(top(of:)))
        return roster.filter(tops.contains)
    }
    /// Every member under the given leads, the leads included.
    func family(of tops: [Role]) -> [Role] { roster.filter { tops.contains(top(of: $0)) } }
    /// Prefer members who are here. If none is, keep everybody rather than nobody.
    func present(_ roles: [Role]) -> [Role] {
        let here = roles.filter { !cached.contains($0) }
        return here.isEmpty ? roles : here
    }

    static let hiring = ["招聘", "招人", "岗位", "职位", "求职", "简历", "面试", "猎头", "候选人", "JD"]

    /// Work that clearly belongs to a job nobody holds. Passing it to somebody else would be a guess.
    func vacancy(for part: String) -> String? {
        guard evidence(for: part).isEmpty else { return nil }
        if let item = capabilities.first(where: { !$0.localProjects && $0.wanted(in: part) && !roster.map(\.duty).contains($0.duty) }) {
            return "「\(item.name)」由\(item.duty)岗位负责，目前没有这个成员。请先新增\(item.duty)成员，或用 @ 指定其他人。"
        }
        if Self.hiring.contains(where: { contains(part, keyword: $0) }) { return "招聘由 HR 负责，目前没有这个成员。请先新增，或用 @ 指定其他人。" }
        if Department.intent(part) == .marketing { return "宣传由市场岗位负责，目前没有这个成员。请先新增，或用 @ 指定其他人。" }
        return nil
    }

    /// Clear signs only: names, methods, the department's own words and keywords. One shared word of a past task is not one.
    func evidence(for part: String) -> [Role] {
        // Teaching somebody goes to that member, whatever the new skill is about.
        let learners = Workspace.learners(in: part, among: roster)
        if !learners.isEmpty {
            let heads = learners.filter { leads[$0] == nil }
            return heads.isEmpty ? learners : heads
        }
        // Adding a member or moving one to another job is HR work, even though the sentence names that member.
        if part.contains(/(组建|搭建|组一支|成立)[^，。；]{0,22}团队/)
            || ["调岗", "转岗", "换岗", "改岗", "调职", "升职", "降职", "调整岗位", "岗位调整", "换岗位", "改岗位"].contains(where: part.contains)
            || part.contains(/^(请|帮我|再|给[^，。；]{1,10}?)?\s*(新增|增加|创建|加|配|招)[^，。；]{0,6}(员工|成员|下属)/)
            || roster.contains(where: { part.contains($0.shortName) }) && part.contains(/(角色|岗位|职位|职务)[^，。；]{0,6}(切换|对调|互换|调换|换成|改成|变成)|(切换|对调|互换|调换)[^，。；]{0,6}(角色|岗位|职位|职务)/) {
            let hr = roster.filter { $0.duty == "HR" }
            if !hr.isEmpty { return hr }
        }
        let named = roster.filter { contains(part, keyword: $0.title) }
        if !named.isEmpty { return named }
        // A job search for a designer is hiring work, not a design task.
        if Self.hiring.contains(where: { contains(part, keyword: $0) }) {
            return chain(roster.filter { role in
                if role.unit != nil { return role.department == .hr }
                let profile = ([role.title, role.responsibility] + role.keywords).joined(separator: " ")
                return ["HR", "人力资源", "人事", "招聘", "招人", "猎头", "人才招聘", "简历筛选"].contains {
                    contains(profile, keyword: $0)
                }
            })
        }
        // A module names its job, so the request goes to whoever holds that job.
        let duties = Set(capabilities.filter { $0.wanted(in: part) }.map(\.duty))
        let trained = roster.filter { duties.contains($0.duty) }
        if !trained.isEmpty { return chain(trained) }
        if let team = Department.intent(part) {
            let members = roster.filter { $0.department == team }
            if team == .marketing && members.isEmpty { return [] }
            if !members.isEmpty {
                let specific = members.filter { role in role.keywords.contains { contains(part, keyword:$0) } }
                return chain(specific.isEmpty ? members : specific)
            }
        }
        // Several matching keywords outweigh a single one that happens to occur.
        var counts: [Role: Int] = [:]
        for role in roster { counts[top(of: role), default: 0] += role.keywords.filter { contains(part, keyword: $0) }.count }
        let most = counts.values.max() ?? 0
        if most > 0 { return roster.filter { (counts[$0] ?? 0) * 2 > most } }
        // Everyday words of a job, for members whose keywords do not list them.
        let common = Self.everyday.filter { words in words.value.contains(where: part.contains) }.map(\.key)
        return common.count == 1 ? chain(roster.filter { $0.duty == common[0] }) : []
    }

    static let everyday = ["销售": ["客户", "买家", "线索", "成交", "愿意付钱", "付费意愿"], "财务": ["利润", "账单", "记账", "报销", "开票", "发票"],
                           "采购": ["供应商", "采购", "进货"], "产品": ["产品需求", "原型图", "产品规划", "竞品"]]

    /// Weak signs: words shared with somebody's responsibility, else with one of their finished tasks.
    func weakly(_ request: Set<String>) -> [Role] {
        guard !request.isEmpty else { return [] }
        let specialists = byResponsibility(in:roster, request:request)
        return specialists.isEmpty ? experienced(in:roster, request:request) : specialists
    }

    func byResponsibility(in pool: [Role], request: Set<String>) -> [Role] {
        let scores = pool.map { role in
            (role, request.intersection(Self.terms(role.responsibility)).count)
        }
        guard let best = scores.map(\.1).max(), best > 0 else { return [] }
        return scores.filter { $0.1 == best }.map(\.0)
    }

    // Score one completed task at a time: unrelated work cannot accumulate votes.
    func experienced(in pool: [Role], request: Set<String>) -> [Role] {
        let scores = pool.map { role in
            (role, completed[role]?.map { request.intersection($0).count }.max() ?? 0)
        }
        guard let best = scores.map(\.1).max(), best > 0 else { return [] }
        return scores.filter { $0.1 == best }.map(\.0)
    }
}

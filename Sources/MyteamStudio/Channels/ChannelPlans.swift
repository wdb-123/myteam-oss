import Foundation
import MyteamCore

package extension Campaign {
    func receipt(for plan: ChannelPlan) -> ReleaseRecord? { releases.first { $0.id == plan.receiptID } }

    mutating func putPlan(_ plan: ChannelPlan) throws {
        guard available(plan.outlet), Outlet.studioChannels.contains(plan.outlet) else { throw ClientError("该平台已有回执，请先核实。") }
        var items = channelPlans ?? []
        if let old = items.first(where: { $0.id == plan.id }), old.outlet != plan.outlet { throw ClientError("请新建其他渠道的计划。") }
        guard !items.contains(where:{ $0.outlet == plan.outlet && $0.id != plan.id }) else {
            throw ClientError("这份作品已有同平台计划，请编辑已有计划。")
        }
        items.removeAll { $0.id == plan.id }
        items.append(plan)
        channelPlans = items
    }

    /// Persist a pending receipt before touching a browser or uploader. Only manual verification
    /// with an actual work link can promote it to published.
    mutating func stagePlan(_ plan: ChannelPlan, approvedReview: UUID?, confirmedReview: UUID?) throws -> ReleaseRecord {
        guard channelPlans?.contains(plan) == true, available(plan.outlet) else { throw ClientError("计划已变化或已有回执，请重新核对。") }
        try plan.validate()
        if project != nil {
            guard let approvedReview, approvedReview == confirmedReview, plan.title == title,
                  plan.body == caption, plan.filmID == selectedFilm else { throw ClientError("项目审核或材料已变化，请重新核对。") }
        }
        if plan.outlet == .wechat {
            guard plan.filmID == selectedFilm, assets?.contains(where:{ $0.id == plan.filmID && $0.kind == .film }) == true
            else { throw ClientError("成片已变化，请重新编辑计划。") }
        }
        let label = plan.account.isEmpty ? plan.route.rawValue : plan.route.rawValue + " · " + plan.account
        var entry = ReleaseRecord(plan.outlet,account:label)
        entry.movie = plan.outlet == .wechat ? plan.filmID : nil
        entry.note = "待核对 · " + plan.action + " · " + plan.title
        releases.append(entry)
        if let i = channelPlans?.firstIndex(where:{ $0.id == plan.id }) { channelPlans?[i].receiptID = entry.id }
        return entry
    }
}

/// Import text only. A marketing reply cannot supply accounts, paths, approvals or actions.
package struct ChannelCopy: Equatable, Sendable {
    package let title: String
    package let body: String

    package static func extract(_ reply: String, outlet: Outlet) -> Self? {
        let lines = reply.components(separatedBy:.newlines)
        let marker = "【" + outlet.title + "】"
        guard let start = lines.firstIndex(of:marker), start + 3 < lines.count,
              let end = lines[(start+3)...].firstIndex(of:"【完】"),
              lines[start+1].hasPrefix("标题："), lines[start+2].hasPrefix("正文："),
              !lines[(start+2)..<end].contains(where:{ $0.hasPrefix("【") && $0.hasSuffix("】") }) else { return nil }
        let title = String(lines[start+1].dropFirst(3)).trimmingCharacters(in:.whitespaces)
        let body = String(lines[(start+2)..<end].joined(separator:"\n").dropFirst(3)).trimmingCharacters(in:.whitespacesAndNewlines)
        guard !title.isEmpty, !body.isEmpty else { return nil }
        return Self(title:title,body:body)
    }
}

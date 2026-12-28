import Foundation
import MyteamCore

/// Pending receipts and browser handoffs never count as published work.
package struct ChannelHandoff {
    package enum Destination {
        case official
        case local
        case browser(URL)
    }

    package let plan: ChannelPlan
    package let staged: Campaign
    package let receipt: ReleaseRecord

    package init(_ plan: ChannelPlan, draft: Campaign, review: UUID?, confirmed: UUID?) throws {
        var staged = draft
        receipt = try staged.stagePlan(plan, approvedReview: review, confirmedReview: confirmed)
        self.staged = staged
        self.plan = plan
    }

    package var copiesText: Bool {
        plan.route != .official && (plan.route != .local || plan.outlet == .rednote)
    }

    package var destination: Destination {
        switch plan.route {
        case .official: return .official
        case .local: return .local
        default:
            let site: AiToEarn.Site = plan.international ? .global : .china
            let url = plan.route == .cloud ? site.home : URL(string:plan.outlet.portal)!
            return .browser(url)
        }
    }

    package static func officialDraft(_ record: ReleaseRecord, in draft: Campaign) throws -> (ChannelPlan, String) {
        guard record.state == .checking, let id = record.officialDraftID,
              let plan = draft.channelPlans?.first(where:{ $0.receiptID == record.id && $0.route == .official })
        else { throw ClientError("没有可回读的微信草稿。") }
        return (plan, id)
    }

    package static func request(for draft: Campaign) -> String {
        let titled = !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let topic = titled ? draft.title : "（请补充主题）"
        return "为《\(topic)》准备渠道运营计划。分别给出小红书笔记、微信公众号文章、视频号文案和建议发布时间。按平台标注标题、正文、素材需求，未核实的卖点单列。只交草稿，不要登录、上传或发布。每份严格按以下纯文本格式输出，首行分别使用【小红书】【微信公众号】【视频号】。素材和时间放在各段【完】之后。\n【小红书】\n标题：标题文字\n正文：可多行\n【完】\n作品资料：\n\(draft.caption)"
    }
}

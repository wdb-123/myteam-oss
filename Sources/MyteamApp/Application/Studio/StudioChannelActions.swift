@preconcurrency import AVFoundation
import MyteamChannels
import MyteamPublishing
import Foundation
import MyteamCore

extension StudioSession {
    var channelReview: UUID? {
        store.projects.first { $0.id == draft.project && $0.materialsApproved && $0.stage != .dropped }?.reviewID
    }

    func askForChannels() {
        guard let member else { status = "请先添加市场成员。"; return }
        guard store.draft.isEmpty, store.attachments.isEmpty else { status = "请先处理对话里的草稿或附件。"; return }
        guard saveIfNeeded() else { return }
        store.openChat(member)
        if !store.live { store.navigate(to: .desk) }
        store.draft = ChannelHandoff.request(for: draft)
    }

    func handoff(_ plan: ChannelPlan, _ confirmedReview: UUID?,
                 copyText: @escaping (String) -> Void, open: @escaping (URL, URL?) throws -> Void) {
        run("正在核对计划及账号…") { [self] in
            if plan.route == .local { try await SocialUpload.connect(plan.outlet,alias:plan.account,login:false) }
            let movie = plan.outlet == .wechat ? film.map { library.url($0) } : nil
            if let movie {
                guard movie.pathExtension.lowercased() == "mp4",
                      try await AVURLAsset(url:movie).loadTracks(withMediaType:.video).first != nil else {
                    throw ClientError("请重新选择可播放的 MP4。")
                }
            }
            let handoff = try ChannelHandoff(plan, draft: draft, review: channelReview, confirmed: confirmedReview)
            var receipt = handoff.receipt
            try save(handoff.staged)
            try await waitForReceipt()
            guard draft.project == nil || channelReview == confirmedReview else { throw ClientError("项目审核已变化，暂停交接。") }
            selection.chosen.remove(plan.outlet)
            tab = .data
            if handoff.copiesText { copyText(plan.copy) }
            switch handoff.destination {
            case .official:
                status = "正在保存公众号草稿…"
                do { receipt.officialDraftID = try await WeChatOfficial().draft(plan) }
                catch { throw ClientError(error.localizedDescription + " 请先检查公众号草稿箱，核对回执后再重试。") }
                receipt.note = "微信已接收草稿，待回读 · 实发待验收"
                try await recordResult(receipt)
                try await verifyOfficialDraft(receipt)
                return
            case .local:
                status = plan.action + "…"
                do { try await SocialUpload.prepare(plan,film:movie) }
                catch { throw ClientError("操作未确认。请先检查创作中心，再手动核实回执。") }
            case let .browser(url):
                try open(url, movie)
            }
            receipt.note = "待平台核实 · " + plan.action + " · " + plan.title
            try commit(receipt)
            status = "已交接，请核对平台内容。发布后点「手动核实」填写作品链接。"
        }
    }

    func verifyOfficialDraft(_ record: ReleaseRecord) async throws {
        let (plan, id) = try ChannelHandoff.officialDraft(record, in: draft)
        var copy = record
        status = "正在从微信草稿箱回读…"
        do {
            try await WeChatOfficial().verifyDraft(plan,id:id)
        } catch {
            copy.note = "草稿待核对 · " + error.localizedDescription + " 请勿重复提交。"
            try commit(copy)
            throw error
        }
        copy.note = "微信草稿回读一致 · 实发待验收"
        try commit(copy)
        status = "标题、正文和封面素材 ID 均匹配。未对外发布。"
    }


    func checkDraft(_ record: ReleaseRecord) {
        run("核对微信草稿…") { [self] in try await verifyOfficialDraft(record) }
    }
}

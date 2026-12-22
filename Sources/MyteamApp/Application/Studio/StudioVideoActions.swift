import MyteamVideo
import MyteamAssets
import Foundation
import MyteamCore

extension StudioSession {
    var replies: [String] {
        guard let member else { return [] }
        var list: [String] = []
        for e in store.workspace.events.reversed() {
            if case .report(let role,let text,let artifact) = e.kind, role == member {
                let reply = artifact?.fullReply(for:text) ?? text
                if !list.contains(reply) { list.append(reply) }
                if list.count == 10 { break }
            }
        }
        return list
    }

    func updateBrief(_ text: String) {
        settings.updateBrief(text, draft: &draft)
    }

    func use(_ reply: String) {
        VideoSettings.importing(reply, into: &draft)
        status = "已导入，请检查标题和发布文案。"
    }
    func ask() {
        guard let member,store.draft.isEmpty,store.attachments.isEmpty else { status = "请先处理群聊草稿和附件。"; return }
        guard saveIfNeeded() else { return }
        let context = store.projects.first { $0.id == draft.project }?.goal ?? ""
        store.openChat(member)
        if !store.live { store.navigate(to: .desk) }
        store.draft = "为《\(draft.title)》准备视频脚本、12 秒样片分镜和平台文案。只交草稿，不发布。\n\(context)\n\(draft.caption)\n\(draft.script)"
    }

    func cut(keepOrder: Bool = false) {
        guard saveIfNeeded() else { return }
        run(keepOrder ? "按新顺序重新导出…" : "分析画面、编排镜头并导出 MP4…") { [self] in
            let engine = member.flatMap { store.workspace.roles[$0]?.engine }
            let (updated, output) = try await settings.render(draft: draft, inputs: inputs, reference: reference, voice: voice,
                                                               library: library, member: member, engine: engine, keepOrder: keepOrder)
            try save(CampaignAssets(updated).attaching([output]))
            reloadFilm()
            status = "成片已保存 · 请检查画面和\(voice == nil ? "原声" : "配音字幕")，再去发布。"
        }
    }

    /// The last cut's shots, while they still match the chosen material and a film exists.
    var storyboard: [(shot: StudioShot, asset: StudioAsset)] {
        guard video != nil, let shots = draft.shots, shots.count > 1,
              Set(shots.map(\.id)) == Set(inputs.map(\.id)) else { return [] }
        return shots.compactMap { shot in inputs.first { $0.id == shot.id }.map { (shot, $0) } }
    }

    /// Drag on the strip: move one shot before another and re-cut in that order.
    func move(_ id: UUID, before target: UUID) {
        guard !frozen, id != target else { return }
        var order = storyboard.map(\.shot.id)
        guard let from = order.firstIndex(of: id) else { return }
        order.remove(at: from)
        order.insert(id, at: order.firstIndex(of: target) ?? order.endIndex)
        draft.sourceIDs = order
        cut(keepOrder: true)
    }
}

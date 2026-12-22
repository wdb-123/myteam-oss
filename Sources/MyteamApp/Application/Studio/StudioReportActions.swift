import Foundation
import MyteamCore

extension StudioSession {
    func register(_ title: String, receipt: ReleaseRecord) throws {
        guard !(store.business.campaigns ?? []).flatMap(\.releases).contains(where:{ $0.link == receipt.link })
        else { throw ClientError("该链接已登记，请直接在作品列表中录入。") }
        var work = Campaign(project:draft.project)
        work.title = title
        work.releases = [receipt]
        try store.updateBusiness { $0.put(work) }
        status = "已登记《\(title)》，点「录入」填写当天数据。"
    }

    func saveDay(_ record:ReleaseRecord) throws {
        guard var work = store.business.campaigns?.first(where:{ $0.releases.contains { $0.id == record.id } }),
              let index = work.releases.firstIndex(where:{ $0.id == record.id }) else { throw ClientError("未找到这条发布记录。") }
        work.releases[index] = record
        try store.updateBusiness { $0.put(work) }
        if work.id == draft.id { draft = store.business.campaigns?.first(where:{ $0.id == work.id }) ?? work }
        status = "已保存 \(StudioDay.key(day)) · \(record.outlet.title)"
    }

    func figures(_ outlet: Outlet) -> CampaignFigures {
        CampaignFigures(outlet:outlet,project:draft.project,campaigns:store.business.campaigns ?? [],customers:store.customers)
    }
    func review() {
        guard let member,store.draft.isEmpty,store.attachments.isEmpty else { status = "请先处理群聊草稿和附件。"; return }
        var lines = ["请做宣发复盘，找出值得继续投放的渠道和下一次实验。范围：" + (draft.project == nil ? "所有项目累计" : "当前项目累计"),
                     "平台 | 已发布 | 播放 | 互动 | 登记线索 | 付费客户 | 回款元 | 投入元 | 获客成本元"]
        for outlet in Outlet.allCases {
            let f = figures(outlet)
            guard f.posts > 0 || f.leads > 0 else { continue }
            let row = [outlet.title,String(f.posts),f.views.map(String.init) ?? "未知",f.interactions.map(String.init) ?? "未知",
                       String(f.leads),String(f.paying),number(f.received),number(f.spend),number(f.cac)]
            lines.append(row.joined(separator:" | "))
        }
        guard lines.count > 2 else { status = "请先登记作品或线索。"; return }
        guard saveIfNeeded() else { return }
        lines.append("付费按客户档案净收款大于零计算，非严格首付归因；广告费仅限已登记作品。未录入不等于零。不要自行发布或投放。")
        store.openChat(member)
        if !store.live { store.navigate(to: .desk) }
        store.draft = lines.joined(separator:"\n")
    }
}

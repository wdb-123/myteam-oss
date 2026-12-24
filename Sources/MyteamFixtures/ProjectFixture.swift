import Foundation
import MyteamCore

extension DemoFixtures {
    package static func project(running: Bool, in workspace: inout Workspace) throws
        -> (project: Initiative, leads: [Customer], squads: [Role: [String]]) {
        var squads: [Role: [String]] = [:]
        var leads: [Customer] = []
        for duty in ["产品","销售","财务"] {
            var form = newMember(duty)
            form.directory = "/Projects/Example"
            form.avatar = ["产品":3,"销售":8,"财务":9][duty]!
            try workspace.upsert(form)
        }
        var item = try Initiative(goal: "给小电商团队做自动对账工具，先验证他们愿不愿意每月付费")
        var buyer = Customer()
        buyer.name = "示例客户"
        item.record(try Initiative.Commitment(customer: buyer, level: .committed, amount: 199, decider: "店主",
                                              due: Date(timeIntervalSince1970: 0), proof: "演示数据"))
        let words: [Initiative.Work: String] = [
            .research: "【竞品】示例甲 | https://a.example.org | 批量导入缺逐行记录\n【竞品】示例乙 | https://b.example.org | 单行核对耗时\n【现有用户】无 | 已查客户和工单记录 | 先在采购社群找试点\n【现有产品】无 | 已查产品记录 | 新产品\n【用户证据】合成访谈，付费待验证\n【差异】用同批数据核对异常留痕\n【需求来源】访谈/甲.md | 采购每周手工核价三次\n【需求来源】反馈/乙.md | 报价员逐项查找原表\n【投入】已承诺试点 | 访谈/试点.md | 采购负责人约定周二提供脱敏清单\n演示数据，3 家已经在为对账付钱，5 家只是抱怨。", .plan: "先做一个平台的订单对账，按月收费。",
            .tech: "两个工作包，先接一个平台。\n\n【评审】工期：18 天；成本：6000 元；结论：支持",
            .market: "先写 3 篇教程征集试用。\n\n【评审】工期：5 天；成本：800 元；结论：有条件支持",
            .sales: "每月 199 元需要先验证。\n\n【评审】工期：未知；成本：0 元；结论：有条件支持",
            .cost: "演示假设，固定投入 6,800 元，每月实收 199 元，变动成本 99 元，收满 68 笔月费回本。\n\n【评审】工期：18 天；成本：6800 元；结论：有条件支持",
            .proposal: "演示数据，先小范围验证。\n【判断】开发 | 现有模板无法回溯，先验证试点\n【市场】采购主管审批 | 访谈两家，市场规模未知 | 现有表格缺来源追溯\n【定价】按批99元或按月199元 | 试点报价假设 | 每月贡献100元，68份回本 | 两家拒绝就停\n【宣发】采购社群 | 漏项和耗时引导试用 | 一周零投放 | 三条有效线索无试用则停\n\n- 证据：3 家已经在付钱，样本还小\n- 最小版本：只接一个平台，18 天\n- 分歧：销售认为 199 元的价格没有验证过\n- 最大风险：平台接口权限",
            .content: "已写好采购社群两版草稿。", .leads: "已写好首次回复和第 2、7 天的跟进消息。"]
        func play() {
            while case let ready = item.ready().filter({ !running || $0 != .build }), !ready.isEmpty {
                for work in ready {
                    guard let role = workspace.projectMember(for: work, owner: nil) else { item.absent(work); continue }
                    let run = workspace.begin(work, of: &item, with: role)[0]
                    workspace.finish(run, summary: words[work] ?? "", thread: UUID())
                    var items = [item]
                    _ = workspace.settle(run, in: &items)
                    item = items[0]
                }
            }
        }
        play()
        if running {
            item.approve()
            play()
            if let dev = workspace.projectMember(for: .build, owner: nil) { _ = workspace.begin(.build, of: &item, with: dev); squads[dev] = ["查代码", "写测试"] }
            item.posts = [.init(platform: "知乎", link: "https://example.com/a", views: 1240), .init(platform: "小红书", views: 860)]
        }
        if running {
            for (name, source, stage) in [("示例店铺 A","知乎",Customer.Stage.talking), ("示例店铺 B","小红书",.lead)] {
                var lead = Customer()
                (lead.name, lead.source, lead.stage, lead.project, lead.followUp, lead.next) = (name, source, stage, item.id, Date(), "首次回复")
                try lead.validate()
                leads.append(lead)
            }
        }
        return (item, leads, squads)
    }
}

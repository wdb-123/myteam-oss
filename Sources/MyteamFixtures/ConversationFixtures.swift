import Foundation
import MyteamCore

extension DemoFixtures {
    package static func dispatch(in workspace: inout Workspace) throws {
        for (duty, name, words, avatar) in [("市场", "市场小夏", "推广，定价", 6), ("财务", "财务小禾", "成本，收入", 1)] {
            var form = newMember(duty)
            (form.name, form.words, form.avatar, form.directory) = (name, words, avatar, "/Projects/Example")
            try workspace.upsert(form)
        }
        let stopped = workspace.submit("@市场小夏 先看一下去年的投放记录")[0]
        workspace.stop(stopped, reason: "已停止。")
        let runs = workspace.submit("写一条小红书推广文案，同时分析一下成本")
        for run in runs {
            workspace.finish(run, summary: run.assignment.role.title == "市场小夏"
                ? "新品试用招募文案已整理，主打小团队的对账场景。"
                : "**本月单件成本降了 5 元。**\n\n材料费从 40 元降到 34 元，运费从 10 元升到 11 元。")
        }
        let report = workspace.submit("@财务小禾 这次成本下降的主要原因是什么？")[0]
        workspace.finish(report, summary: """
        **材料采购价下降是主要原因。** 新供应商按批量报价，每件节省 6 元，抵消运费上涨后每件净省 5 元。

        **下一步**
        - 核对新供应商的最低采购量和交货周期。
        - 下批到货后复查退货率，再决定是否扩大采购。
        """)
    }

    package static func agenda(in workspace: inout Workspace, history: Bool) throws -> Role {
        var form = newMember("财务")
        form.name = "财务小禾"
        form.directory = "/Projects/Example"
        let owner = try workspace.upsert(form)
        if history {
            for index in 1...13 {
                let run = workspace.submit("核对第 \(index) 批订单", to: owner)[0]
                workspace.finish(run, summary: "第 \(index) 批订单已核对。")
            }
            for index in 1...2 {
                let run = workspace.submit("日报 \(index)", to: owner, automatic: true)[0]
                workspace.finish(run, summary: "日报已整理。")
            }
        }
        for (scheduled, request, reply) in [
            (false, "核对上月订单", "已核对 120 笔订单，退款已单独列出。"),
            (history, "退货最多的是哪一类？", "传感器配件占退货总量的六成。"),
            (history, "整理本月成本分析，列出主要变化。", """
            # 本月成本分析

            **核心结论** 订单增加，单件成本从 50 元降至 45 元。材料节省了 6 元，运费增加了 1 元。

            | 项目 | 上月 | 本月 |
            | --- | --- | --- |
            | 材料 | 40 | 34 |
            | 运费 | 10 | 11 |
            | 单件合计 | 50 | 45 |
            """)
        ] {
            let run = workspace.submit(request, to: owner, automatic: scheduled)[0]
            workspace.finish(run, summary: reply)
        }
        return owner
    }

    /// A finished reply that ends with a plain go-ahead question.
    package static func question(in workspace: inout Workspace, owner: Role, newer: Int = 0) {
        let run = workspace.submit("低成本标定仪器怎么定指标？", to: owner)[0]
        let fence = "```"
        workspace.finish(run, summary: "指标从客户的工艺公差倒推，先保证重复性，再用标准件校准。\n\n\(fence)myteam-ask\n问题：要把“低成本标定仪器”落成一份方向文档吗？\n\(fence)")
        for index in 0..<newer {
            let run = workspace.submit("核对第 \(index + 1) 批退款", to: owner)[0]
            workspace.finish(run, summary: "第 \(index + 1) 批退款已核对。")
        }
    }

    package static func hire(in workspace: inout Workspace) {
        let run = workspace.submit("@小禾 帮我招聘一个市场总监")[0]
        workspace.finish(run, summary: "团队有人写推广内容，但没有人决定卖给谁、先做哪个渠道。市场总监负责方向和复盘，小夏负责执行。上岗后建议先派：选一个主渠道，写出 30 天获客计划。\n\n```myteam-hire\n姓名：市场总监-喷火龙\n职能：市场\n岗位职责：确定目标客户、定位和主攻渠道，拆成可执行的任务，按付费客户数和获客成本复盘。\n关键词：市场策略、定位\n头像：喷火龙\nAI：Codex\n备用：Claude Code\n权限：只读\n配置文件：\n# 身份\n你是市场总监，直接向 CEO 汇报。\n```", thread: UUID())
    }

    package static func example(_ example: String, in workspace: inout Workspace) -> Artifact? {
        let runs = workspace.submit(example)
        precondition(Set(runs.map { $0.assignment.role }) == [.pi, .xdec], "Demo example must dispatch to two roles")
        if let pi = runs.first(where: { $0.assignment.role == .pi }) {
            workspace.finish(pi, summary: "样例训练指标正常。")
            return workspace.artifacts.first { $0.role == .pi }
        }
        return nil
    }
}

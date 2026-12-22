import Foundation
import MyteamCore

/// Synthetic values only. No application state, storage handles or AI clients.
package enum DemoFixtures {
    package static func operations(summary: String, in workspace: inout Workspace) throws
        -> (month: OperatingMonth, book: Business, customers: [Customer]) {
        var month = OperatingMonth()
        month.target = 30000
        month.revenue = 88000
        month.costs = 64000
        month.source = "示例"
        for (i,unit) in [Department.hr,.engineering,.marketing].enumerated() {
            var form = EmployeeForm()
            form.name = ["小禾","阿墨","小夏"][i]
            form.unit = unit
            form.avatar = [1,12,6][i]
            form.job = unit.goals
            form.directory = "/Projects/Example"
            try workspace.upsert(form)
        }
        let run = workspace.submit("@阿墨 现在支持截图了吗？")[0]
        workspace.finish(run,summary:summary + "\n\n```myteam-memory\n决策：附件统一存入本机数据库，不依赖原路径\n约定：图片只发给支持图片的工具\n待办：补充 Excel 附件支持\n```\n```myteam-ask\n问题：截图功能已通过测试，是否现在对外发布？\n选项：现在发布给全部客户\n选项：先给 5 位老客户试用\n```",
                         thread:UUID())
        workspace.recordSearch("之前报价怎么定的？帮我找一下基础版和进阶版分别包含哪些服务、价格差多少，再看一下客户最关心的交付时间。",answer:"找到 2 条，最相关的在前。已查 Myteam 的记录，以及本机 348 段 Codex、Claude Code 和 Cursor 对话。",hits:[
            SearchHit(source:"Codex",title:"AI · 报表工具",text:"报价分两档：基础版 ¥3,000，含报表自动生成；进阶版 ¥6,000，另加数据对接和一个月支持。",date:Date()),
            SearchHit(source:"客户",title:"示例客户 B",text:"报价 3 天没有回复，对方在意交付时间。",date:Date())])
        month.costItems = [CostItem("广告投放",18000),CostItem("物料采购",31000),CostItem("AI 工具",15000)]
        var book = Business()
        let day = { (n: Int) in Calendar.current.date(byAdding:.day,value:n,to:Date())! }
        var tool = Product(), sensor = Product()
        (tool.name,tool.stage,tool.launched,tool.revenue,tool.spent) = ("报表工具",.selling,day(-60),52000,28000)
        (sensor.name,sensor.stage,sensor.launched,sensor.price,sensor.revenue,sensor.spent) = ("温度传感器",.selling,day(-500),199,36000,30000)
        for (name,count,price,supplier) in [("主控芯片",1,18,"示例供应商甲"),("外壳",1,9,"示例供应商乙"),("电池",2,11,"示例供应商甲")] as [(String,Decimal,Decimal,String)] {
            var part = Product.Part()
            (part.name,part.quantity,part.price,part.supplier) = (name,count,price,supplier)
            sensor.parts.append(part)
        }
        book.products = [tool,sensor]
        for (name,supplier,amount,budget,due,arrived) in [("主控芯片 500 片","示例供应商甲",9000,9500,-12,-13),("外壳 500 件","示例供应商乙",4500,4200,-9,-5),("电池 1000 颗","示例供应商甲",11000,11500,6,nil)] as [(String,String,Decimal,Decimal,Int,Int?)] {
            var order = Purchase(due:day(due))
            (order.item,order.supplier,order.amount,order.budget,order.arrived) = (name,supplier,amount,budget,arrived.map(day))
            book.purchases.append(order)
        }
        var batch = Batch(due:day(-2))
        (batch.name,batch.product,batch.planned,batch.made,batch.good,batch.finished) = ("12 月第一批",sensor.id,300,300,291,day(-3))
        book.batches = [batch]
        for (text,kind) in [("导出的报表打不开",.service),("断网后数据没有补传",.bug),("希望报表能自动发到邮箱",.demand)] as [(String,Issue.Kind)] {
            var issue = Issue()
            (issue.text,issue.kind,issue.customer,issue.product) = (text,kind,"示例客户 A",kind == .bug ? sensor.id : tool.id)
            book.issues.append(issue)
        }
        let samples: [(String, Customer.Stage, String, String)] = [
            ("示例客户 A",.won,"朋友介绍","每周手工整理销售报表要花半天，希望自动生成。"), ("示例客户 B",.quoted,"社群","报价 3 天没有回复"),
            ("示例客户 C",.talking,"文章","想先看演示"), ("示例客户 D",.lead,"社群","")]
        var customers: [Customer] = []
        for (name,stage,source,need) in samples {
            var item = Customer()
            item.name = name
            item.stage = stage
            item.source = source
            item.need = need
            if stage == .won {
                (item.received,item.acquisition,item.delivery) = (3000,200,350)
                item.next = "请客户验收报表功能"
                item.record("确认需求和预算")
                item.record("签单 ¥3,000，需求交给阿墨")
            }
            try item.validate()
            customers.append(item)
        }
        try month.validate()
        try book.validate()
        return (month, book, customers)
    }

    package static func routine(owner: Role?) -> Routine {
        var item = Routine()
        (item.title, item.task, item.member, item.folder, item.web) = ("行业财报简报", "检查名单里的公司有没有新财报。", owner?.id, "/Projects/Reports", true)
        item.day = Routine.day(Date())
        item.file = "/Projects/Reports/a.md"
        return item
    }

    package static func todos() -> [Todo] {
        var finished = Todo("核对上月账目")
        finished.done = Date()
        return ["给 5 位老客户发试用邀请", "定下对账工具的月费，先问 3 家电商的看法再决定", "补一位产品成员"].map { Todo($0) } + [finished]
    }
}

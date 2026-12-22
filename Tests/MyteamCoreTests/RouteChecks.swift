import Foundation
import MyteamCore

/// Who gets a message that names nobody. The cases are real ones that went to the wrong member or to nobody.
@MainActor func checkRouting() throws {
    let modules = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/MyteamApp/Resources/Capabilities").standardizedFileURL
    let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path
    var team = Workspace(live: true)
    team.capabilities = try Capability.load(from: modules)
    func join(_ name: String, _ job: String, _ words: String = "", lead: Role? = nil) throws -> Role {
        var form = EmployeeForm()
        (form.name, form.job, form.words, form.directory, form.lead) = (name, job, words, folder, lead?.id)
        return try team.upsert(form)
    }
    let hr = try join("HR-大黄", "帮我招人", "招人，找到好用的skill")
    let chief = try join("韦大黑", "整个项目的架构师，负责软件的架构设计、技术选型和实现", "软件功能，设计，开发，数据库")
    let money = try join("财务可达鸭", "帮我做财务和会计", "成本，收入")
    let seller = try join("销售总监-喵猫", "帮我找到销售线索，为业务和成交负责", "销售任务")
    let market = try join("市场总监-水箭龟", "负责品牌和推广", "推广，定价")
    let supply = try join("采购-可达鸭", "负责供应商询价、采购和交期", "供应商，询价，采购")
    let data = try join("数据工程-阿数", "负责数据从采集到可用", "数据处理，数据清洗", lead: chief)
    _ = try join("算法研究-阿研", "负责模型和算法", "模型训练，微调", lead: chief)
    func who(_ text: String) -> [Role] { if case .dispatch(let tasks) = team.plan(text) { tasks.map(\.role) } else { [] } }
    for text in ["准备视频脚本和样片", "多平台发布", "宣发复盘"] {
        precondition(who(text) == [market], "市场分派：\(text)")
    }
    func talk(_ text: String, to role: Role, _ reply: String) {
        let run = team.submit(text, to: role)[0]
        team.finish(run, summary: reply, thread: UUID())
    }
    let library = "做部门共享会话库吧， 里面有很多我的模型训练、数据处理 、算力资源、设备、网络的信息 ， 最好都提取出来 ，变成团队资源skill"
    precondition(who("开权限了").isEmpty, "nobody to continue with yet")
    precondition(who(library) == [chief], "the people's special fields point to their lead, the word skill alone to nobody")

    // The screenshot: a member asks, the user answers without naming anyone.
    talk("找一下好用的 skill", to: hr, "找到了 skill，已整理。")
    let question = "```myteam-ask\n问题：最近10个对话窗口如何绑定？\n选项A：建部门共享会话库\n选项B：不绑定\n```"
    talk("把最近的对话绑定到你的团队", to: chief, "建议新增「部门共享会话库」。\n\n" + question)
    let asked = team.openDecisions[0]
    precondition(who(library) == [chief] && team.questionAnswered(by: library) == asked)
    for text in ["第一个", "可以", "就按共享会话库做；数据先别动", "不绑定", "我看不绑定，先分析成本", "共享会话库里的成本信息也放进去"] {
        precondition(who(text) == [chief] && team.questionAnswered(by: text) == asked, text)
    }
    precondition(who("修复登录报错") == [chief] && team.questionAnswered(by: "修复登录报错") == nil, "a new task for the same member answers nothing")
    for text in ["现在公司的产品有哪些 ？", "你今天完成了多少？", "今天天气怎么样？"] { precondition(team.questionAnswered(by: text) == nil, "a new question is not a decision: " + text) }
    // Clearly something else: the question stays open.
    for (text, role) in [("帮我分析这个月的成本", money), ("帮我找几个销售线索", seller), ("喵猫，帮我跟进客户", seller), ("帮我招聘一个市场总监", hr), ("@财务可达鸭 可以", money)] {
        precondition(who(text) == [role] && team.questionAnswered(by: text) == nil, text)
    }
    _ = try team.answer(asked, with: library)
    precondition(team.openDecisions.isEmpty && team.questionAnswered(by: "可以") == nil, "answered once")
    team.finish(team.roles[chief]!.current!, summary: "已开始。", thread: UUID())

    // Nothing points to somebody else: the conversation goes on, also after a question nobody took.
    for text in ["执行啊", "开权限了", "给你开权限了", "你需要录入这个系统数据啊", "我觉得不行 需要变成一只大黄狗", "当前版本 能用图片了 文件输入了吗？", "那你分析一下成本"] {
        precondition(who(text) == [chief], text)
    }
    // Names, departments and jobs.
    precondition(who("大黑，把群聊做一个筛选") == [chief] && who("让水箭龟写个文案") == [market] && who("给阿数派个活：检查日志") == [data])
    precondition(who("@韦大黑 左臂： ssh -p 31032 dev@10.0.0.15\n右臂： ssh -p 31511 dev@10.0.0.15") == [chief], "selected @ mention with multiline full-width punctuation must send")
    precondition(who("@韦大黑 @财务可达鸭 都看看") == [chief, money])
    var pair = team
    let jobs = pair.submit("@韦大黑 修复登录问题，@市场总监-水箭龟 准备宣传文案")
    precondition(jobs.map(\.assignment.role) == [chief, market])
    precondition(jobs.map(\.assignment.instruction) == ["修复登录问题", "准备宣传文案"])
    precondition(who("@秘书 请分工：@韦大黑 检查登录，@水箭龟 查竞品") == [chief, market])
    precondition(who("@秘书 ＠韦大黑：检查 dev@host；＠水箭龟 准备文案") == [chief, market])
    precondition(who("@韦大黑 查错误，@不存在 做文案").isEmpty)
    precondition(who("@韦大黑 查错误，@水箭龟").isEmpty)
    precondition(who("@韦大黑 查错误\n@韦大黑 修复") == [chief])
    precondition(who("@秘书 请分工：研发评估技术方案，采购询价供应商，财务核算成本") == [chief, supply, money])
    print("PASS: secretary and multi-mention dispatch, full-width aliases, shared and separate jobs, atomic rejection")
    precondition(who("@韦大黑\u{200B}检查当前项目") == [chief], "zero-width separator after selected @ mention must send")
    precondition(who("没看到软件上的变化，没生效啊") == [chief] && who("把客户聊天整理一下") == [seller])
    precondition(who("给韦大黑配下属，做仿真") == [hr] && who("新增一个员工负责客服") == [hr] && who("设计新增员工的头像") == [chief])
    // One task stays one task, word for word. Two clear jobs are still two.
    let paste = "把这段客户聊天整理一下：3 个人的团队；预算和成本每月 200 以内；担心数据上传"
    precondition(team.plan(paste) == .dispatch([Assignment(role: seller, instruction: paste)]), "pasted material is not split")
    precondition(who("写一条小红书推广文案，同时分析一下成本") == [market, money])
    precondition(who("先修复这个 bug；弄完发给我看看") == [chief])
    let complex = "研发评估技术方案，采购询价供应商，财务核算成本"
    precondition(who(complex) == [chief, supply, money], "comma-separated specialist work splits into three assignments: \(who(complex).map(\.title))")
    let collaborative = "请研发、采购和财务分别评估这个方案"
    let combined = "帮我统筹一下：研发评估技术方案，采购询价供应商，同时财务核算成本；让市场整理推广文案"
    precondition(who(combined) == [chief, supply, money, market], "mixed separators route four jobs in order")
    precondition(who("让市场分析销售数据，财务核算成本") == [market, money], "the job owner takes precedence over subject matter")
    precondition(who("@韦大黑 研发评估方案，采购询价供应商，同时财务核算成本") == [chief])
    precondition(Set(who(collaborative)) == Set([chief, supply, money]), "explicitly collaborative owners share one task: \(who(collaborative).map(\.title))")
    let started = team.submit(complex)
    precondition(started.count == 3 && started.allSatisfy { $0.assignment.context?.contains("这是一组协作任务") == true }, "parallel assignments carry a shared collaboration brief")
    print("PASS: answers go back to who asked, the conversation goes on, clear jobs change the recipient")
}

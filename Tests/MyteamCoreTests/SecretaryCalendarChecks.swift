import Foundation
import MyteamCore

func checkSecretaryCalendar() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/New_York")!
    let friday = calendar.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 23))!
    let tomorrow = calendar.date(from: DateComponents(year: 2026, month: 12, day: 19))!
    func read(_ text: String, only: Bool = false) -> SecretaryRequest? {
        SecretaryRequest.read(text, personalOnly: only, now: friday, calendar: calendar)
    }
    guard case .record(let meeting, nil) = read("＠秘书 帮我记一下明天下午三点半和客户开会"),
          case .record(let trip, nil) = read("下周一上午10点去上海出差"),
          case .record(let early, nil) = read("明早8点接孩子", only: true),
          case .record(let late, nil) = read("明晚8点和朋友吃饭", only: true),
          case .record(let scheduled, nil) = read("12月19日 09:15 产品周会"),
          case .record(let noTime, nil) = read("记一下2027-01-05去北京出差")
    else { fatalError("relative and absolute dates, Chinese time and 24h time") }
    precondition(meeting.text == "和客户开会" && meeting.personalKind == .meeting && meeting.due == tomorrow && meeting.timeLabel == "15:30")
    precondition(trip.personalKind == .trip && trip.minute == 600 && calendar.component(.day, from: trip.due!) == 21)
    precondition(early.minute == 480 && late.minute == 1200 && scheduled.minute == 555 && noTime.minute == nil)
    precondition(read("明天有什么安排？") == .show(tomorrow))
    for text in ["明天下午三点见客户，帮我准备报价谈判提纲", "明天下午三点见客户；请准备会议议程", "明天下午三点见客户并准备问题清单"] {
        guard case .record(let item, nil) = read(text) else { fatalError(text) }
        precondition(item.text == "见客户" && item.minute == 900 && item.preparationRequest != nil, text)
    }
    for text in ["帮我整理明天会议纪要", "让销售准备明天的会议材料", "每天上午8点让财务写日报", "每天早上9点让市场整理会议记录", "@小林 明天和客户开会", "/find 会议记录", "帮我分析成本"] {
        precondition(read(text) == nil, text)
    }
    for text in ["帮我记一下开会", "明天 25:18 开会", "记一下2月30日出差", "明天开会；后天出差", "明天会议改到后天", "明天 9:00 到 10:00 开会", "明天和客户开会；地点在大楼二层"] {
        guard case .clarify = read(text) else { fatalError(text) }
    }
    guard case .record(let privateItem, let tasks) = read("让市场调研竞品，财务核算成本；帮我记一下明天下午两点和供应商开会") else { fatalError("split") }
    precondition(tasks == "让市场调研竞品；财务核算成本" && privateItem.text == "和供应商开会")
    guard case .clarify = read("明天开会；让研发做评估", only: true) else { fatalError("private mode cannot delegate") }
    let turn = SecretaryTurn("自由输入", model: ModelChoice(engine: .codex))
    let reply = try turn.answering(#"{"reply":"可以","appointment":{"title":"面试","date":"2026-12-19","start":"13:00","end":"14:00","timeZone":"Asia/Shanghai","kind":"会议"}}"#, calendar: calendar)
    precondition(reply.proposal?.due == tomorrow && reply.proposal?.timeLabel == "00:00–01:00")
    let invalid = try turn.answering(#"{"reply":"可以","appointment":{"title":"面试","date":"2026-02-30","start":"15:00"}}"#, calendar: calendar)
    precondition(invalid.proposal == nil)
    let normal = try turn.answering("普通回复")
    precondition(normal.response.result == "普通回复" && normal.proposal == nil)
    let route = #"{"reply":"可以交给项目负责人。","delegate":{"index":1,"instruction":"整理验证报告"}}"#
    let routed = try turn.answering(route, candidates: [.xdec])
    let missing = try turn.answering(route)
    precondition(routed.handoff?.employeeID == Role.xdec.id && missing.handoff == nil)
    var book = Business()
    book.todos = [meeting, noTime, late, early, scheduled]
    let agenda = DailyAgenda(day: tomorrow, business: book, workspace: Workspace(), now: friday, calendar: calendar)
    precondition(agenda.todos == [early, scheduled, meeting, late] && agenda.tasks.isEmpty && agenda.routines.isEmpty)
    let old = Todo("旧待办")
    let restored = try JSONDecoder().decode([Todo].self, from: JSONEncoder().encode([meeting, old]))
    precondition(restored == [meeting, old])
    print("PASS: local secretary calendar dates, time ordering, ambiguous requests, team isolation and legacy todos")
}

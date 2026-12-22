import Foundation
import MyteamCore

@MainActor func checkProductDiscovery() throws {
    let root = try makeDatabaseTestFolder()
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appendingPathComponent("index.sqlite3")
    let db = try TeamDatabase(url: url)
    var archive = try db.load()
    for engine in Engine.allCases {
        let session = try JSONDecoder().decode(ToolSession.self, from: JSONSerialization.data(withJSONObject: [
            "engine":engine.rawValue, "session":"same", "title":"产品名：无关标题", "folder":"/tmp/parent",
            "remote":false, "changed":1, "exchanges":4, "topics":[], "secret":true, "glimpse":[], "stamp":"r5 test"
        ]))
        let questions = ["完成回归测试", "立项：OrbitNote", "先不做，立项：Wrong", "开发「私密软件」 密码 abc12345",
                         "看看竞品如何开发一款笔记", "开发「钥匙」 glpat-" + String(repeating: "a", count: 24)]
        try db.keep(session, questions.enumerated().map { i, text in
            SavedTurn(key: String(i), user: text, reply: "立项：凭空编造", date: Date(timeIntervalSince1970: Double(i)))
        })
        try db.assign(session.id, project: "Main-Desk")
    }
    _ = archive.projects.submit("蓝鲸日历 这个算一个项目！")
    _ = archive.projects.submit("开发「OrbitNote」导出功能")
    let result = try ProductDiscovery(database: db, catalog: db.catalog(), events: archive.projects.events, business: Business())
    expect(result.turns == 18 && result.sessions == 3 && result.messages == 2, "user requests from three engines and team chat")
    expect(Set(result.findings.map(\.id)) == ["orbitnote","蓝鲸日历","maindesk"], "skip credentials, hypothetical examples, replies and titles")
    expect(result.evidence(for: ["orbitnote"]).count == 4, "preserve cross-engine evidence with identical session and turn keys")
    expect(result.evidence(for: ["maindesk"]).allSatisfy { $0.action == "验证" }, "explicit nested product takes priority over folder")
    var book = Business()
    let id = try book.collectProject("Orbit Note", summary: "笔记导出", keys: ["orbitnote"])
    let same = try book.collectProject("orbit-note", summary: "", keys: ["orbitnote"])
    expect(id == same && book.projectFiles?.first?.summary == "笔记导出", "repeat collection is idempotent")
    expect(book.initiatives == nil && book.products.isEmpty, "discovery does not authorize jobs or change accounts")
    book.ignoredProjects = ["maindesk"]
    expect(result.pending(in: book).map(\.name) == ["蓝鲸日历"], "hide ignored and collected projects")
    book.ignoredProjects = []
    expect(result.pending(in: book).count == 2, "ignored candidates can be restored")
    let existing = try Initiative(goal: "蓝鲸日历\n团队日历")
    book.initiatives = [existing]
    try book.collectProject("蓝鲸日历", summary: "", keys: ["蓝鲸日历"])
    expect(book.projectFiles?.last?.initiative == existing.id && book.initiatives == [existing], "existing team project keeps its workflow")
    let extra = [
        "一个简称叫A-Robot- Station\n一个简称叫A-Robot-Center",
        "修复 arobot_station 报错", "a robot station 打不开", "测试 Fix A Station now", "修复 A-Robot-StationPlus",
        "先不开发 A-Robot-Station", "部署 A-Robot-Station 密码 abc12345"
    ]
    for text in extra { _ = archive.projects.submit(text) }
    let discovered = try ProductDiscovery(database: db, catalog: db.catalog(), events: archive.projects.events, business: book)
    expect(discovered.evidence(for: ["arobotstation"]).count == 3, "discover separated product names without merging suffixes or secrets")
    expect(discovered.evidence(for: ["arobotcenter"]).count == 1, "multiple abbreviations remain distinct")
    try book.collectProject("A-Robot Station", summary: "", keys: ["arobotstation", "astation"])
    let again = try ProductDiscovery(database: db, catalog: db.catalog(), events: archive.projects.events, business: book)
    expect(again.evidence(for: ["astation", "arobotstation"]).count == 4, "saved shorthand yields evidence without another product")
    expect(!again.pending(in: book).contains { $0.id == "astation" || $0.id == "arobotstation" }, "alias not offered again")
    let file = book.projectFiles!.first { $0.initiative == existing.id }!
    var product = Product()
    product.fileID = file.id
    product.name = "原有交付套装"
    product.materialSource = "技术附录"
    var line = Product.Part()
    line.name = "主机"
    line.quantity = 3
    line.unit = "台"
    line.specification = "配套终端"
    product.parts = [line]
    book.products.append(product)
    book.registerProduct(for: existing)
    expect(book.products.count == 1 && book.product(for: file)?.parts == [line], "retain BOM when a collected project enters production")
    expect(book.product(for: file)?.unitCost == nil && book.purchases.isEmpty, "unknown prices and no purchase on intake")
    archive.business = book
    try db.save(archive)
    let reopened = try TeamDatabase(url: url).load()
    expect(reopened.business?.products == book.products, "retain BOM units, source and specifications on disk")
    expect(reopened.business?.projectFiles == book.projectFiles, "project files survive restart")
}

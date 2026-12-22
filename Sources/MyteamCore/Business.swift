import Foundation

/// Something the company sells or is building. Amounts are cumulative for this product
/// and are never added to the monthly accounts.
public struct Product: Identifiable, Equatable, Codable, Sendable {
    public enum Stage: String, Codable, CaseIterable, Sendable { case idea = "构想", building = "研发中", selling = "在售", retired = "停售" }
    /// One line of the bill of materials.
    public struct Part: Identifiable, Equatable, Codable, Sendable {
        public let id: UUID
        public var name = ""
        public var quantity: Decimal?
        public var price: Decimal?
        public var supplier = ""
        public var specification: String?
        public var unit: String?
        public init() { id = UUID() }
        public var cost: Decimal? { if let quantity, let price { quantity * price } else { nil } }
    }
    public let id: UUID
    public var name = ""
    public var stage = Stage.idea
    public var launched: Date?
    public var price: Decimal?
    public var revenue: Decimal?
    public var spent: Decimal?
    public var parts: [Part] = []
    /// A project kit is one delivery set. Lines describe its components, not individual receipts.
    public var fileID: UUID?
    public var materialSource: String?
    public init() { id = UUID() }

    /// Nil until every part has a quantity and a price: a partial sum would look like a cheap product.
    public var unitCost: Decimal? {
        let costs = parts.compactMap(\.cost)
        return parts.isEmpty || costs.count != parts.count ? nil : costs.reduce(0, +)
    }
    public var unitMargin: Decimal? {
        guard let price, price > 0, let unitCost else { return nil }
        return (price - unitCost) / price * 100
    }
    /// What each yuan put into this product has brought back so far.
    public var returnRate: Decimal? {
        guard let revenue, let spent, spent > 0 else { return nil }
        return (revenue - spent) / spent * 100
    }
}

/// What a customer ran into. The same record can become a reply, a bug or a product demand.
public struct Issue: Identifiable, Equatable, Codable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable { case service = "售后问题", bug = "Bug", demand = "产品需求" }
    public let id: UUID
    public let created: Date
    public var text = ""
    public var customer = ""
    public var product: UUID?
    public var kind = Kind.service
    /// Approved wording for customers with the same question.
    public var reply = ""
    public var closed: Date?
    public init(created: Date = Date()) { id = UUID(); self.created = created }
}

public struct Purchase: Identifiable, Equatable, Codable, Sendable {
    public let id: UUID
    public var item = ""
    public var supplier = ""
    public var amount: Decimal?
    public var budget: Decimal?
    public var due: Date
    public var arrived: Date?
    public init(due: Date = Date()) { id = UUID(); self.due = due }

    /// Nil while the delivery is still in time and open.
    public func onTime(now: Date = Date(), calendar: Calendar = .current) -> Bool? {
        let limit = calendar.startOfDay(for: due)
        if let arrived { return calendar.startOfDay(for: arrived) <= limit }
        return calendar.startOfDay(for: now) > limit ? false : nil
    }
}

public struct Batch: Identifiable, Equatable, Codable, Sendable {
    public let id: UUID
    public var product: UUID?
    public var name = ""
    public var planned: Decimal?
    public var made: Decimal?
    public var good: Decimal?
    public var due: Date
    public var finished: Date?
    public init(due: Date = Date()) { id = UUID(); self.due = due }
    public func late(now: Date = Date(), calendar: Calendar = .current) -> Bool {
        calendar.startOfDay(for: finished ?? now) > calendar.startOfDay(for: due)
    }
}

/// Something the user wants to remember to do. Members neither see nor change it.
public struct Todo: Identifiable, Equatable, Codable, Sendable {
    public let id: UUID
    public let created: Date
    public var text: String
    public var done: Date?
    /// The planned calendar day. Nil keeps the item in the unscheduled list.
    public var due: Date?
    public enum PersonalKind: String, Codable, Sendable { case meeting = "会议", trip = "行程", task = "待办" }
    public var personalKind: PersonalKind?
    public struct Preparation: Codable, Equatable, Sendable {
        public var model: ModelChoice
        public var result: String?
        public var failure: String?
        public init(model: ModelChoice) { self.model = model }
    }
    public var preparationRequest: String?
    public var preparation: Preparation?
    public var durationMinutes: Int?
    /// Local wall time, independent of the day so rescheduling preserves it.
    public var minute: Int?
    public var timeLabel: String {
        guard let minute else { return "未定时间" }
        func format(_ m: Int) -> String { String(format: "%02d:%02d", m / 60, m % 60) }
        guard let durationMinutes else { return format(minute) }
        let end = minute + durationMinutes
        return format(minute) + "–" + (end >= 1440 ? "次日 " : "") + format(end % 1440)
    }
    public static func earlier(_ a: Todo, _ b: Todo) -> Bool {
        if a.due != b.due { return (a.due ?? .distantFuture) < (b.due ?? .distantFuture) }
        return (a.minute ?? 1440) < (b.minute ?? 1440)
    }
    /// Left by a daily task, with the file it wrote.
    public var routine: UUID?
    public var file: String?
    public init(_ text: String, created: Date = Date(), due: Date? = nil) {
        id = UUID(); self.created = created; self.text = text
        self.due = due.map { Calendar.current.startOfDay(for: $0) }
    }

    public func isDue(on date: Date, calendar: Calendar = .current) -> Bool {
        guard let due else { return false }
        return calendar.isDate(due, inSameDayAs: date)
    }
}

/// A failed scheduled task that needs the user's attention.
public struct RoutineNotice: Identifiable, Equatable, Codable, Sendable {
    public let id: UUID
    public let routine: UUID
    public var title: String
    public let created: Date
    public var problem: String
    public var tries: Int
    public var handled: Bool
    public init(routine: UUID, title: String, problem: String, tries: Int, created: Date = Date()) {
        id = UUID(); self.routine = routine; self.title = title; self.created = created
        self.problem = problem; self.tries = tries; handled = false
    }
}

/// Records behind the dashboard, entered by the user.
public struct Business: Equatable, Codable, Sendable {
    public var products: [Product] = []
    public var issues: [Issue] = []
    public var purchases: [Purchase] = []
    public var batches: [Batch] = []
    /// Optional, so records written before projects existed still open.
    public var initiatives: [Initiative]?
    public var projectFiles: [ProductFile]?
    public var ignoredProjects: [String]?
    /// Campaigns and receipts only. Platform credentials live in the Mac keychain.
    public var campaigns: [Campaign]?
    /// Optional for the same reason.
    public var todos: [Todo]?
    /// Private messages are not workspace events or shared knowledge.
    public var secretaryTurns: [SecretaryTurn]?
    public var routines: [Routine]?
    package var memoryRuns: [MemoryRun]?
    public internal(set) var skillRuns: [SkillRun]?
    public internal(set) var resultFeedback: [ResultFeedback]?
    public var routineNotices: [RoutineNotice]?
    public var resources: [TeamResource]?
    public internal(set) var conversationGuides: [String: String]?
    public var excludedSessions: Set<String>?
    public var knowledge: [Knowledge]?
    /// Only what the user changed: system, job, level. Everything else follows the standard.
    var access: [String: [String: DataSet.Level]]?
    public init() {}

    public func product(for file: ProductFile) -> Product? {
        products.first { $0.fileID == file.id } ?? products.first { product in
            ProductFinding.key(product.name) == ProductFinding.key(file.name) &&
                projectFiles?.contains(where: { $0.id == product.fileID }) != true
        }
    }

    /// Approval must retain any BOM already collected during project discovery.
    public mutating func registerProduct(for item: Initiative) {
        if let file = projectFiles?.first(where: { $0.initiative == item.id }),
           let linked = product(for: file), let index = products.firstIndex(where: { $0.id == linked.id }) {
            products[index].fileID = file.id
            if products[index].stage == .idea { products[index].stage = .building }
            return
        }
        var product = Product()
        product.name = item.title
        product.stage = .building
        product.fileID = projectFiles?.first { $0.initiative == item.id }?.id
        products.append(product)
    }

    public func validate() throws {
        for campaign in campaigns ?? [] {
            for release in campaign.releases {
                for day in release.daily?.values ?? [:].values { try day.validate() }
            }
        }
        func named(_ text: String, _ what: String) throws {
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw ClientError("请填写\(what)。") }
        }
        guard (resources ?? []).allSatisfy(\.shareable) else { throw ClientError("共享资源包含无效或敏感内容。") }
        for item in products {
            try named(item.name, "产品名称")
            for part in item.parts { try named(part.name, "物料名称") }
        }
        for item in knowledge ?? [] { try named(item.text, "公共知识内容") }
        guard knowledgeSize <= Knowledge.limit else { throw ClientError("公共知识合计最多 \(Knowledge.limit) 字，每位成员每次都会读。请先精简或删除旧内容。") }
        for item in routines ?? [] { try item.validate() }
        for item in todos ?? [] {
            try named(item.text, "待办内容")
            if let minute = item.minute, !(0..<1440).contains(minute) { throw ClientError("日程时间无效。") }
            if let span = item.durationMinutes, item.minute == nil || !(1..<1440).contains(span) { throw ClientError("日程时段无效。") }
        }
        for item in issues { try named(item.text, "问题内容") }
        for item in purchases { try named(item.item, "采购物料"); try named(item.supplier, "供应商") }
        for item in batches {
            try named(item.name, "生产批次")
            if let good = item.good {
                guard let made = item.made, good <= made else { throw ClientError("良品数不能超过完成数。") }
            }
        }
        let amounts = products.flatMap { [$0.price, $0.revenue, $0.spent] + $0.parts.flatMap { [$0.quantity, $0.price] } }
            + purchases.flatMap { [$0.amount, $0.budget] } + batches.flatMap { [$0.planned, $0.made, $0.good] }
        guard amounts.allSatisfy({ ($0 ?? 0) >= 0 }) else { throw ClientError("金额和数量请填非负数字，最多两位小数，不带单位。") }
    }

    /// Old versions stored scheduled-task reminders as user todos. They are no longer shown there.
    public var userTodos: [Todo] { (todos ?? []).filter { $0.routine == nil } }

    public mutating func removeRoutineTodos() {
        todos?.removeAll { $0.routine != nil }
    }

    /// Migrates reminders written by versions before routine notices existed.
    public mutating func migrateRoutineTodos(now: Date = Date()) {
        let old = (todos ?? []).filter { $0.routine != nil }
        guard !old.isEmpty else { return }
        var notices = routineNotices ?? []
        for todo in old {
            guard let id = todo.routine, let routine = routines?.first(where: { $0.id == id }),
                  let problem = routine.problem,
                  !notices.contains(where: { $0.routine == id && !$0.handled }) else { continue }
            notices.insert(RoutineNotice(routine: id, title: routine.title, problem: problem,
                                         tries: max(routine.tries ?? 0, 1), created: todo.created), at: 0)
        }
        todos?.removeAll { $0.routine != nil }
        routineNotices = notices
    }
}

/// Figures the records can prove. Nil means not enough is recorded, never zero.
public struct BusinessFigures: Sendable {
    public struct Channel: Identifiable, Sendable {
        public let id: String
        public let customers: Int
        public let paying: Int
        public let received: Decimal
        /// Nil when any customer of the channel has no recorded cost.
        public let cost: Decimal?
        public var returnRate: Decimal? { cost.flatMap { $0 > 0 ? (received - $0) / $0 * 100 : nil } }
    }
    public struct Supplier: Identifiable, Sendable {
        public let id: String
        public let orders: Int
        public let amount: Decimal
        public let onTime: Decimal?
    }

    public let channels: [Channel]
    public let suppliers: [Supplier]
    public let onTime: Decimal?
    public let overdue: Int
    /// Negative means under budget. Only orders with both numbers count.
    public let overBudget: Decimal?
    public let yield: Decimal?
    /// Share of product revenue that comes from products launched in the last year.
    public let newProductShare: Decimal?
    public let demandsDelivered: Int
    public let openService: Int
    public let openBugs: Int
    public let openDemands: Int

    public init(_ business: Business, customers: [Customer], now: Date = Date(), calendar: Calendar = .current) {
        func share(_ part: Int, _ whole: Int) -> Decimal? { whole == 0 ? nil : Decimal(part) / Decimal(whole) * 100 }
        func onTimeShare(_ orders: [Purchase]) -> Decimal? {
            let known = orders.compactMap { $0.onTime(now: now, calendar: calendar) }
            return share(known.filter { $0 }.count, known.count)
        }
        channels = Dictionary(grouping: customers) { item in
            let name = item.source.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? "未记录来源" : name
        }.map { name, group in
            let costs = group.compactMap(\.acquisition)
            return Channel(id: name, customers: group.count, paying: group.filter(\.paid).count,
                           received: group.compactMap(\.received).reduce(0, +), cost: costs.count == group.count ? costs.reduce(0, +) : nil)
        }.sorted { ($1.received, Decimal($1.customers), $0.id) < ($0.received, Decimal($0.customers), $1.id) }
        suppliers = Dictionary(grouping: business.purchases) { $0.supplier.trimmingCharacters(in: .whitespacesAndNewlines) }.map { name, orders in
            Supplier(id: name, orders: orders.count, amount: orders.compactMap(\.amount).reduce(0, +), onTime: onTimeShare(orders))
        }.sorted { ($1.amount, $0.id) < ($0.amount, $1.id) }
        onTime = onTimeShare(business.purchases)
        overdue = business.purchases.filter { $0.arrived == nil && $0.onTime(now: now, calendar: calendar) == false }.count
        let budgeted = business.purchases.compactMap { item in item.amount.flatMap { amount in item.budget.map { amount - $0 } } }
        overBudget = budgeted.isEmpty ? nil : budgeted.reduce(0, +)
        let checked = business.batches.filter { ($0.made ?? 0) > 0 && $0.good != nil }
        let made = checked.compactMap(\.made).reduce(0, +)
        yield = made > 0 ? checked.compactMap(\.good).reduce(0, +) / made * 100 : nil
        let total = business.products.compactMap(\.revenue).reduce(0, +)
        let recent = calendar.date(byAdding: .year, value: -1, to: now) ?? now
        newProductShare = total > 0 ? business.products.filter { $0.launched.map { $0 >= recent && $0 <= now } ?? false }
            .compactMap(\.revenue).reduce(0, +) / total * 100 : nil
        func open(_ kind: Issue.Kind) -> Int { business.issues.filter { $0.kind == kind && $0.closed == nil }.count }
        demandsDelivered = business.issues.filter { $0.kind == .demand && $0.closed != nil }.count
        openService = open(.service)
        openBugs = open(.bug)
        openDemands = open(.demand)
    }
}

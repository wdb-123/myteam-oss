import Foundation
import MyteamCore

/// Channel-level CRM attribution, never multiplied by the number of posts.
package struct CampaignFigures {
    package let posts: Int
    package let views: Int?
    package let interactions: Int?
    package let spend: Decimal?
    package let leads: Int
    package let paying: Int
    package let received: Decimal?
    package var cac: Decimal? { paying == 0 ? nil : spend.map { $0 / Decimal(paying) } }
    package init(outlet: Outlet, project: UUID?, campaigns: [Campaign], customers: [Customer]) {
        let records = campaigns.filter { project == nil || $0.project == project }.flatMap(\.releases)
            .filter { $0.outlet == outlet && $0.state == .published }
        posts = records.count
        func total<T: AdditiveArithmetic>(_ numbers: [T?]) -> T? {
            let values = numbers.compactMap { $0 }
            return values.isEmpty || values.count != numbers.count ? nil : values.reduce(.zero, +)
        }
        views = total(records.map(\.reach.views))
        interactions = total(records.map(\.reach.interactions))
        spend = total(records.map(\.reach.spent))
        var seen = Set<UUID>()
        let people = customers.filter {
            (project == nil || $0.project == project) && $0.source.caseInsensitiveCompare(outlet.title) == .orderedSame && seen.insert($0.id).inserted
        }
        leads = people.count
        paying = people.filter(\.paid).count
        received = total(people.filter(\.paid).map(\.received))
    }
}

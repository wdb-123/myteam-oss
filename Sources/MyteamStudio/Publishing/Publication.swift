import Foundation
import MyteamCore

/// Ties approval to the reviewed materials. Any change invalidates the selection.
package struct ApprovedCopy: Equatable {
    let project: UUID
    let review: UUID
    let film: UUID
    let title: String
    let copy: String

    package static func candidate(for draft: Campaign, projects: [Initiative]) -> Self? {
        guard let project = draft.project, let film = draft.selectedFilm,
              let item = projects.first(where: { $0.id == project && $0.materialsApproved && $0.stage != .dropped }),
              let review = item.reviewID else { return nil }
        return ApprovedCopy(project: project, review: review, film: film, title: draft.title, copy: draft.copy)
    }
}

package struct PublicationSelection {
    package var chosen: Set<Outlet> = []
    package var reviewedCopy: ApprovedCopy?
    package var manual = Outlet.rednote
    package init() {}

    package func allows(_ draft: Campaign, candidate: ApprovedCopy?) -> Bool {
        draft.project == nil || (candidate != nil && reviewedCopy == candidate)
    }

    package mutating func reset(_ provider: Publisher) {
        chosen = chosen.filter { $0.provider != provider }
    }

    package mutating func reconcile(_ old: OverseasProfile?, _ new: OverseasProfile?) {
        chosen = chosen.filter { $0.provider != .overseas || (new?.channels[$0] != nil && old?.channels[$0] == new?.channels[$0]) }
    }

    package func targets(in destinations: [Outlet:String]) throws -> [Outlet:String] {
        let targets = destinations.filter { chosen.contains($0.key) }
        guard !chosen.isEmpty, targets.count == chosen.count else { throw ClientError("账号状态已变化，请重新选择。") }
        return targets
    }
}

package extension Campaign {
    func recording(_ record: ReleaseRecord, among campaigns: [Campaign]) throws -> Campaign {
        var copy = self
        if !record.link.isEmpty, campaigns.flatMap(\.releases).contains(where:{ $0.id != record.id && $0.link == record.link }) {
            throw ClientError("该作品链接已登记。")
        }
        if let i = copy.releases.firstIndex(where: { $0.id == record.id }) { copy.releases[i] = record }
        else { copy.releases.append(record) }
        return copy
    }
}

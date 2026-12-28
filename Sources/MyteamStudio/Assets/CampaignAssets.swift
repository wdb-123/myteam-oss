import Foundation
import MyteamCore

/// Pure changes to campaign references. Asset files are owned by StudioLibrary.
package struct CampaignAssets {
    private let draft: Campaign
    package init(_ draft: Campaign) { self.draft = draft }

    package var assets: [StudioAsset] { draft.assets ?? [] }
    package func catalog(in campaigns: [Campaign]) -> [StudioAsset] {
        var seen = Set<UUID>()
        return (assets + campaigns.flatMap { $0.assets ?? [] })
            .filter { seen.insert($0.id).inserted }.sorted { $0.created > $1.created }
    }
    package var inputs:[StudioAsset] {
        (draft.sourceIDs ?? []).compactMap { id in assets.first { $0.id == id } }
    }
    package var reference:StudioAsset? { assets.first { $0.id == draft.referenceID } }
    package var film:StudioAsset? { assets.first { $0.id == draft.selectedFilm } }
    package var voice:StudioAsset? { assets.first { $0.id == draft.voiceID } }

    package func filtered(_ filter: String, in catalog: [StudioAsset]) -> [StudioAsset] {
        catalog.filter { item in
            filter == "全部" || filter == item.kind.rawValue || (filter == "原素材" && [.video,.image,.voice].contains(item.kind))
        }
    }

    package func attaching(_ items: [StudioAsset]) throws -> Campaign {
        let titled = !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let brief = (draft.brief ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var next = draft
        for item in items {
            if next.assets?.contains(where:{ $0.id == item.id }) != true { next.assets = (next.assets ?? []) + [item] }
            switch item.kind {
            case .film:
                next.selectedFilm = item.id
                if !titled { next.title = (item.name as NSString).deletingPathExtension }
            case .reference: next.referenceID = item.id
            case .voice: next.voiceID = item.id
            default:
                var ids = next.sourceIDs ?? []
                if !ids.contains(item.id) { ids.append(item.id) }
                guard ids.count <= 12 else { throw ClientError("一次最多剪 12 份素材。") }
                next.sourceIDs = ids
            }
        }
        if next.title.isEmpty { next.title = brief.isEmpty ? "草稿 " + String(next.id.uuidString.prefix(5)) : String(brief.prefix(25)) }
        return next
    }

    package func removing(_ item: StudioAsset) -> Campaign {
        var draft = draft
        switch item.kind {
        case .reference: draft.referenceID = nil
        case .voice: draft.voiceID = nil; draft.narrationSRT = nil
        default: draft.sourceIDs?.removeAll { $0 == item.id }
        }
        return draft
    }
}

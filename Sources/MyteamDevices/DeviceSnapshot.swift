import Foundation
import MyteamCore

/// Metadata only. Never read a secret to populate the grid.
struct DeviceSnapshot: Sendable {
    let items: [Credential]
    let started: Bool
    let cards: [DeviceCard]
    let placed: [String: [Credential]]
    let loose: [Credential]
    let missingKey: Bool
    let usage: [String: Int]

    init(_ database: TeamDatabase?, folder: URL?, checkKey: Bool) throws {
        items = try database?.credentials().filter { $0.state != .ignored } ?? []
        usage = items.reduce(into: [:]) { counts, item in
            if item.state != .old { counts[item.mark, default: 0] += 1 }
        }
        started = try database?.hasVault ?? false
        missingKey = checkKey && started && !VaultKeys.exists
        let loaded = folder.map(DeviceCard.load) ?? []
        var matched: [String: [Credential]] = [:], other: [Credential] = []
        for item in items.sorted(by: { ($0.state == .old ? 1 : 0, -($0.seen ?? .distantPast).timeIntervalSince1970) < ($1.state == .old ? 1 : 0, -($1.seen ?? .distantPast).timeIntervalSince1970) }) {
            let found = DeviceCard.matches(item, in: loaded)
            if found.isEmpty { other.append(item) }
            for card in found { matched[card.id, default: []].append(item) }
        }
        func first(_ card: DeviceCard) -> Bool { matched[card.id]?.contains { $0.kind == .password } == true }
        cards = loaded.filter(first) + loaded.filter { !first($0) }
        placed = matched
        loose = other
    }
}

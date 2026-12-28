import Observation
import Foundation
import MyteamCore

/// Stores display state only. Authorization data is re-read at submission.
@MainActor @Observable
package final class PlatformAccounts {
    package let overseas: OverseasSession
    private let keys: StudioKeys
    private let api: DistributionAPI
    private var domestic: [Outlet:String] = [:]
    package private(set) var storedDomestic: Set<Publisher> = []
    package private(set) var hasOfficialAccount = false
    @ObservationIgnored private var inventoryRevision = 0

    package init(keys: StudioKeys = .shared, api: DistributionAPI = DistributionAPI()) {
        self.keys = keys
        self.api = api
        overseas = OverseasSession(keys: keys, api: api)
    }

    package var destinations: [Outlet:String] {
        domestic.merging(overseas.current?.channels ?? [:]) { _,name in name }
    }

    // Render only a snapshot. A SwiftUI body can be evaluated many times per frame.
    package func refreshInventory() async {
        inventoryRevision += 1
        let ticket = inventoryRevision
        var found = Set<Publisher>()
        for provider in Publisher.allCases where provider != .overseas {
            if await keys.has(provider) { found.insert(provider) }
        }
        let official = await Task.detached { !WeChatOfficial.aliases.isEmpty }.value
        guard ticket == inventoryRevision, !Task.isCancelled else { return }
        storedDomestic = found
        hasOfficialAccount = official
    }

    package func invalidate() {
        inventoryRevision += 1
        overseas.invalidate()
    }

    package func reset(_ p: Publisher) {
        if p == .overseas { overseas.invalidate() }
        domestic = domestic.filter { $0.key.provider != p }
    }

    package func remove(_ provider: Publisher) async throws {
        try await keys.remove(provider)
        inventoryRevision += 1
        storedDomestic.remove(provider)
        reset(provider)
    }

    package func credential(_ provider: Publisher) async throws -> PublishingAccount {
        try await keys.load(provider)
    }

    package func read(_ p: Publisher,_ entry: PublishingAccount) async throws -> [Outlet:String] {
        if p == .overseas { return try await api.channels(entry) }
        if p == .kuaishou { return [.kuaishou:try await api.kuaishouName(entry)] }
        return [.douyin:"open_id …" + entry.profile.suffix(8) + "（未验权）"]
    }

    @discardableResult
    package func connect(_ provider: Publisher, new entry: PublishingAccount? = nil) async throws -> Int {
        let account: PublishingAccount
        if let entry { account = entry } else { account = try await credential(provider) }
        let channels = try await read(provider, account)
        if let entry {
            try await keys.save(provider, entry)
            inventoryRevision += 1
            storedDomestic.insert(provider)
        }
        reset(provider)
        domestic.merge(channels) { _, value in value }
        return channels.count
    }

    package func reloadDomestic() async -> [String] {
        var unavailable: [String] = []
        for provider in Publisher.allCases where provider != .overseas {
            reset(provider)
            guard await keys.has(provider) else { continue }
            do { try await connect(provider) }
            catch { unavailable.append(provider.rawValue) }
        }
        return unavailable
    }
}

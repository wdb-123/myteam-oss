import Observation
import Foundation
import MyteamCore

@MainActor @Observable
package final class SkillSources {
    private let useKeychain: Bool
    package init(useKeychain: Bool) {
        self.useKeychain = useKeychain
        refreshSources()
    }

    package func save(_ key: String, for source: CollectRequest.Source) throws {
        guard useKeychain else { throw ClientError("临时工作台不能修改密钥。") }
        try SourceKeys.save(key, for: source)
        refreshSources()
    }

    package func remove(_ source: CollectRequest.Source) {
        guard useKeychain else { return }
        SourceKeys.remove(source)
        refreshSources()
    }

    package func cancelAll() {
        for task in collections.values { task.cancel() }
    }

    package private(set) var collecting: Set<UUID> = []
    package private(set) var keyedSources: Set<CollectRequest.Source> = []
    /// Only the real team reads the keychain; checks and previews use none.
    private func refreshSources() {
        guard useKeychain else { return }
        keyedSources = Set(CollectRequest.Source.allCases.filter { $0.acceptsKey && SourceKeys.has($0) })
    }
    @ObservationIgnored package var publicFetch: PublicSearch.Fetch = PublicSearch.live
    @ObservationIgnored private var collections: [UUID: Task<Void, Never>] = [:]

    /// Sources the radar can use: the ones that work without a key, and the ones that have one.
    package var radarSources: [CollectRequest.Source] {
        CollectRequest.Source.allCases.filter { $0 != .youtube && (!$0.needsKey || keyedSources.contains($0)) }
    }

    /// The customer radar's batch search: every request in turn, links that came twice kept once.
    package private(set) var radarSearching = false
    package func search(_ requests: [CollectRequest], since: Date) async -> PublicSearch.Result? {
        guard !radarSearching else { return nil }
        radarSearching = true
        defer { radarSearching = false }
        let fetch = publicFetch
        var hits: [SearchHit] = [], problems: [String] = [], links = Set<String>()
        for request in requests {
            let keys = Dictionary(uniqueKeysWithValues: request.sources.filter(keyedSources.contains).compactMap { source in SourceKeys.read(source).map { (source, $0) } })
            guard let result = try? await PublicSearch.run(request, since: since, count: 20, keys: keys, fetch: fetch) else { break }
            hits += result.hits.filter { links.insert($0.link ?? "").inserted }
            problems += result.problems
        }
        return PublicSearch.Result(hits: hits, problems: problems)
    }

    /// Runs once per approval. If nothing came back the question stays open, so the user can decide again.
    package func collect(_ request: CollectRequest, for decision: Decision,
                         completion: @escaping @MainActor (String, [SearchHit]) -> Void) {
        guard collecting.insert(decision.id).inserted else { return }
        let fetch = publicFetch
        let keys = Dictionary(uniqueKeysWithValues: request.sources.filter(keyedSources.contains).compactMap { source in SourceKeys.read(source).map { (source, $0) } })
        collections[decision.id] = Task { @MainActor in
            defer { collecting.remove(decision.id); collections[decision.id] = nil }
            guard let result = try? await PublicSearch.run(request, keys: keys, fetch: fetch), !Task.isCancelled else { return }
            let problems = result.problems.joined(separator: "；")
            guard !result.hits.isEmpty else {
                completion(problems.isEmpty ? "没有查到相关内容，可以让成员换关键词再申请。" : "没有查到内容。\(problems)", [])
                return
            }
            completion("已批准并查完，共 \(result.hits.count) 条，附在【公开资料】里。" + (problems.isEmpty ? "" : "未查全：\(problems)"), result.hits)
        }
    }
}

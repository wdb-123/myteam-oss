import Foundation
import Observation
import MyteamCore

@MainActor @Observable final class ModelDirectory {
    private(set) var rows: [Engine: [AgentModel]] = [:]
    private(set) var errors: [Engine: String] = [:]
    private(set) var loading: Set<Engine> = []
    @ObservationIgnored private var refreshed: [Engine: Date] = [:]

    func refresh(force: Bool = false, locate: (Engine) -> URL? = { $0.installed }) async {
        // Keep the request and its destination together across suspension. Each task
        // publishes to its own key as soon as that CLI finishes.
        await withTaskGroup(of: Void.self) { group in
            for engine in Engine.allCases where !loading.contains(engine) {
                if engine == .claude, !force, rows[engine] != nil { continue }
                if !force, let stamp = refreshed[engine], Date().timeIntervalSince(stamp) < 300 { continue }
                guard let cli = locate(engine) else {
                    errors[engine] = "未安装"
                    rows[engine] = nil
                    refreshed[engine] = nil
                    continue
                }
                loading.insert(engine)
                errors[engine] = nil
                group.addTask { [engine, cli] in
                    await self.fetch(engine, from: cli, force: force)
                }
            }
        }
    }

    private func fetch(_ engine: Engine, from cli: URL, force: Bool) async {
        defer { loading.remove(engine) }
        do {
            let results = try await ModelCatalog.load(engine, executable: cli, refreshCage: force)
            try Task.checkCancellation()
            guard results.allSatisfy({ $0.engine == engine }) else {
                throw ClientError("模型来源不匹配，请刷新目录")
            }
            rows[engine] = results
            refreshed[engine] = Date()
        } catch {
            guard !Task.isCancelled else { return }
            errors[engine] = error.localizedDescription
            refreshed[engine] = nil
        }
    }
}

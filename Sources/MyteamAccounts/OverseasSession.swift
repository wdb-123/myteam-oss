import Foundation
import Observation
import MyteamCore

/// Only the selected profile and display labels survive a check in memory.
/// Access to a restored profile always starts with a fresh read from the provider.
@MainActor @Observable
package final class OverseasSession {
    private let keys: StudioKeys
    private let api: DistributionAPI
    package private(set) var current: OverseasProfile?
    package private(set) var saved = false
    package private(set) var loading = false
    package private(set) var message = ""
    package private(set) var choices: [String] = []
    private var generation = 0

    package init(keys: StudioKeys = .shared, api: DistributionAPI = DistributionAPI()) {
        self.keys = keys
        self.api = api
    }

    package func invalidate() {
        generation += 1
        loading = false
        current = nil
        choices = []
        message = ""
    }

    package func restore(interactive: Bool = false) async {
        guard !loading else { return }
        generation += 1
        message = ""
        choices = []
        let ticket = generation
        loading = true
        defer { if ticket == generation { loading = false } }
        do {
            let exists = await keys.has(.overseas)
            guard ticket == generation, !Task.isCancelled else { return }
            saved = exists
            guard exists else { current = nil; return }
            let entry = try await keys.load(.overseas, interactive: interactive)
            guard ticket == generation, !Task.isCancelled else { return }
            let profile = try await api.overseasProfile(entry)
            guard ticket == generation, !Task.isCancelled else { return }
            let confirmed = try await keys.load(.overseas, interactive: interactive)
            guard ticket == generation, !Task.isCancelled else { return }
            guard confirmed == entry else { throw ClientError("授权已更换，请刷新账号。") }
            current = profile
        } catch {
            if ticket == generation, !Task.isCancelled {
                current = nil
                message = explanation(error)
            }
        }
    }

    package func connect(secret: String, selection: String?, replacing: Bool) async {
        guard !loading else { return }
        invalidate()
        let ticket = generation
        loading = true
        defer { if ticket == generation { loading = false } }
        do {
            let profiles = try await api.profileNames(secret:secret)
            guard ticket == generation, !Task.isCancelled else { return }
            guard let selected = profiles.first(where:{ $0 == selection || (selection == nil && profiles.count == 1) }) else {
                choices = profiles.sorted()
                message = "请选择一个 Profile，再确认连接。"
                return
            }
            let entry = try PublishingAccount(profile:selected,secret:secret)
            let detail = try await api.overseasProfile(entry)
            guard ticket == generation, !Task.isCancelled else { return }
            try await keys.save(.overseas,entry,replace:replacing)
            guard ticket == generation, !Task.isCancelled else { return }
            saved = true
            current = detail
        } catch {
            if ticket == generation, !Task.isCancelled { message = explanation(error) }
        }
    }

    package func authorize(_ outlet: Outlet, open: (URL) -> Bool) async {
        guard !loading, let current else { return }
        let ticket = generation
        loading = true
        defer { if ticket == generation { loading = false } }
        do {
            let entry = try await keys.load(.overseas)
            guard ticket == generation, !Task.isCancelled else { return }
            guard entry.profile == current.name else { throw ClientError("Profile 已变化，请刷新账号。") }
            let url = try await api.connectionURL(entry,outlet:outlet)
            guard ticket == generation, !Task.isCancelled else { return }
            let confirmed = try await keys.load(.overseas)
            guard ticket == generation, !Task.isCancelled else { return }
            guard confirmed == entry, open(url) else {
                throw ClientError("无法打开授权页，请刷新或前往「管理绑定」。")
            }
            message = "请在浏览器完成 \(outlet.title) 授权，返回后会自动核对。"
        } catch {
            if ticket == generation, !Task.isCancelled { message = explanation(error) + " 可前往「管理绑定」。" }
        }
    }

    package func clearSelection() {
        choices = []
        message = ""
    }

    package func forget() async {
        invalidate()
        let ticket = generation
        loading = true
        defer { if ticket == generation { loading = false } }
        do {
            try await keys.remove(.overseas)
            guard ticket == generation else { return }
            saved = false
        } catch {
            if ticket == generation { message = explanation(error) }
        }
    }

    private func explanation(_ error: Error) -> String {
        if error is ClientError { return error.localizedDescription }
        return "无法核对海外账号，请检查网络或授权后重试。"
    }
}

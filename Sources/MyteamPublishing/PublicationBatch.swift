import Foundation
import MyteamCore

/// No dependency on the UI, a concrete Keychain or an upload transport.
@MainActor
package protocol PublicationHost: AnyObject {
    func credential(for provider: Publisher) async throws -> PublishingAccount
    func bindings(for provider: Publisher, account: PublishingAccount) async throws -> [Outlet:String]
    func reset(_ provider: Publisher)
    func stillApproved(_ draft: Campaign, review: ApprovedCopy?) -> Bool
    func stagePublication(_ staged: Campaign) async throws
    func submit(_ record: ReleaseRecord, draft: Campaign, video: URL, account: PublishingAccount) async -> ReleaseRecord
    func recordResult(_ record: ReleaseRecord) async throws
}

package struct PublicationBatch {
    let draft: Campaign
    let video: URL
    let targets: [Outlet:String]
    let review: ApprovedCopy?

    package init(draft: Campaign, video: URL, targets: [Outlet:String], review: ApprovedCopy?) {
        self.draft = draft
        self.video = video
        self.targets = targets
        self.review = review
    }

    /// Verify all accounts before staging. No retries after an uncertain submission.
    @MainActor package func execute(on host: any PublicationHost) async throws -> Int {
        var credentials: [Publisher:PublishingAccount] = [:]
        for p in Set(targets.keys.compactMap(\.provider)) {
            let account = try await host.credential(for: p)
            let current = try await host.bindings(for: p, account: account)
            for outlet in targets.keys where outlet.provider == p {
                guard let value = current[outlet], value == targets[outlet] else {
                    host.reset(p)
                    throw ClientError("绑定已变化，请重新载入账号并确认。")
                }
            }
            credentials[p] = account
        }
        guard host.stillApproved(draft, review: review) else { throw ClientError("发布材料已变化，请重新审核。") }
        var staged = draft
        let records = try staged.stage(targets)
        let ids = Set(records.map(\.id))
        for i in staged.releases.indices where ids.contains(staged.releases[i].id) {
            staged.releases[i].movie = draft.selectedFilm
        }
        try await host.stagePublication(staged)
        for record in records {
            guard let provider = record.outlet.provider, let account = credentials[provider] else {
                throw ClientError("账号状态已变化，请重新选择。")
            }
            guard host.stillApproved(draft, review: review) else { throw ClientError("项目审核已变化，暂停后续发布。") }
            var result = await host.submit(record, draft: staged, video: video, account: account)
            result.movie = draft.selectedFilm
            try await host.recordResult(result)
        }
        return records.count
    }
}

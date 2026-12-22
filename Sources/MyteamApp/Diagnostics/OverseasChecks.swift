import MyteamAccounts
import Foundation
import os
import MyteamCore

/// Simulate a blocked securityd call without touching any real credential.
private struct TestStudioStorage: StudioKeyStorage {
    let read: @Sendable (Bool) throws -> PublishingAccount
    func has(_ provider: Publisher) -> Bool {
        precondition(!Thread.isMainThread && provider == .overseas)
        return true
    }
    func load(_ provider: Publisher, interactive: Bool) throws -> PublishingAccount {
        precondition(!Thread.isMainThread && provider == .overseas)
        return try read(interactive)
    }
    func save(_ provider: Publisher, _ entry: PublishingAccount, replace: Bool) throws { fatalError("Unexpected write") }
    func remove(_ provider: Publisher) throws { fatalError("Unexpected removal") }
}

/// Counts keychain reads. The change date can be moved to stand for another window replacing the item.
private final class CountingStudioStorage: StudioKeyStorage, @unchecked Sendable {
    private let state = OSAllocatedUnfairLock(initialState: (reads: 0, stamp: Date(timeIntervalSince1970: 1), entry: try! PublishingAccount(profile: "demo", secret: "synthetic-first")))
    var reads: Int { state.withLock { $0.reads } }
    func replace(_ entry: PublishingAccount) { state.withLock { $0.entry = entry; $0.stamp += 1 } }
    func has(_ provider: Publisher) -> Bool { true }
    func load(_ provider: Publisher, interactive: Bool) throws -> PublishingAccount { state.withLock { $0.reads += 1; return $0.entry } }
    func save(_ provider: Publisher, _ entry: PublishingAccount, replace: Bool) throws { self.replace(entry) }
    func remove(_ provider: Publisher) throws {}
    func stamp(_ provider: Publisher) -> Date? { state.withLock { $0.stamp } }
}

extension LaunchMyteam {
    /// One refresh reads the keychain once. Each extra read can mean another password prompt.
    static func verifyKeychainReuse() async throws {
        let storage = CountingStudioStorage(), keys = StudioKeys(storage: storage)
        let first = try await keys.load(.overseas, interactive: false)
        let again = try await keys.load(.overseas)
        precondition(again == first && storage.reads == 1, "unchanged item is read once")
        let other = try PublishingAccount(profile: "demo", secret: "synthetic-other-window")
        storage.replace(other)
        let fresh = try await keys.load(.overseas)
        precondition(fresh == other && storage.reads == 2, "a replaced item is read again")
        let saved = try PublishingAccount(profile: "demo", secret: "synthetic-saved")
        try await keys.save(.overseas, saved)
        let kept = try await keys.load(.overseas)
        precondition(kept == saved && storage.reads == 2, "a save refreshes the kept copy")
        try await keys.remove(.overseas)
        _ = try await keys.load(.overseas)
        precondition(storage.reads == 3, "removal drops the kept copy")
        print("PASS: keychain reads reused until the item changes")
    }

    @MainActor static func verifyResponsiveRestore() async {
        let account = try! PublishingAccount(profile: "demo", secret: "synthetic-test")
        let noNetwork = DistributionAPI { _, _ in fatalError("Invalidated restore reached the provider") }
        let (entered, signal) = AsyncStream<Void>.makeStream()
        let release = DispatchSemaphore(value: 0)
        let blocked = TestStudioStorage { interactive in
            precondition(!interactive)
            signal.yield()
            signal.finish()
            precondition(release.wait(timeout: .now() + 5) == .success, "Main actor blocked on Keychain")
            return account
        }
        let session = OverseasSession(keys: StudioKeys(storage: blocked), api: noNetwork)
        let pending = Task { await session.restore() }
        // Only the main actor can release the simulated Keychain request.
        for await _ in entered {
            precondition(session.loading && session.saved)
            await session.restore() // Coalesce concurrent refreshes.
            session.invalidate()
            release.signal()
        }
        await pending.value
        precondition(!session.loading && session.current == nil && session.message.isEmpty)

        let gated = TestStudioStorage { interactive in
            guard interactive else { throw ClientError("请手动刷新") }
            return account
        }
        let api = DistributionAPI { request, file in
            precondition(request.httpMethod == "GET" && file == nil)
            return (Data(#"{"profile":{"username":"demo","social_accounts":{}}}"#.utf8), 200)
        }
        let retry = OverseasSession(keys: StudioKeys(storage: gated), api: api)
        await retry.restore()
        precondition(retry.saved && retry.message == "请手动刷新" && retry.current == nil)
        await retry.restore(interactive: true)
        precondition(retry.current?.name == "demo" && retry.message.isEmpty)

        let firstRead = OSAllocatedUnfairLock(initialState: true)
        let replaced = TestStudioStorage { _ in
            let original = firstRead.withLock { pending in
                defer { pending = false }
                return pending
            }
            if original { return account }
            return try PublishingAccount(profile: "demo", secret: "replacement")
        }
        let stale = OverseasSession(keys: StudioKeys(storage: replaced), api: api)
        await stale.restore()
        precondition(stale.current == nil && stale.message.contains("授权已更换"))
        print("PASS: responsive Keychain wait, stale restore, manual retry and credential replacement")
    }

    /// Random Keychain namespace and scripted transport. Never uses production keys or uploads.
    @MainActor static func verifyOverseas(_ args: [String]) async throws {
        let child = args.count == 3
        guard args.count == 2 || (child && UUID(uuidString:args[2]) != nil) else { throw ClientError("测试参数无效") }
        if !child {
            try await verifyKeychainReuse()
            await verifyResponsiveRestore()
        }
        let id = child ? UUID(uuidString:args[2])! : UUID()
        let keys = StudioKeys(testID:id)
        let api = DistributionAPI { request,file in
            guard request.httpMethod == "GET", file == nil,
                  request.value(forHTTPHeaderField:"Authorization") == "Apikey synthetic-test" else { return (Data(),401) }
            switch request.url?.path {
            case "/api/uploadposts/users":
                return (Data(#"{"profiles":[{"username":"first","social_accounts":{}},{"username":"demo","social_accounts":{"youtube":{"handle":"@test"}}}]}"#.utf8),200)
            case "/api/uploadposts/users/demo":
                return (Data(#"{"profile":{"username":"demo","social_accounts":{"youtube":{"username":"channel1","handle":"@test"},"x":{"reauth_required":true,"username":"old"}}}}"#.utf8),200)
            default: return (Data(),404)
            }
        }
        let session = OverseasSession(keys:keys,api:api)
        if child {
            await session.restore()
            guard session.current?.name == "demo", session.current?.channels == [.youtube:"demo · @test [channel1]"],
                  session.current?.expired == [.x] else { throw ClientError("跨进程恢复失败") }
            return
        }
        guard !(await keys.has(.overseas)) else { throw ClientError("测试代号已占用") }
        do {
            await session.connect(secret:"synthetic-test",selection:nil,replacing:false)
            guard !(await keys.has(.overseas)), session.choices.count == 2 else { throw ClientError("多账号需选择") }
            await session.connect(secret:"synthetic-test",selection:"demo",replacing:false)
            guard session.current?.name == "demo", session.current?.channels[.youtube] == "demo · @test [channel1]", session.saved else { throw ClientError("合成授权保存失败") }
            await session.connect(secret:"invalid-key",selection:"demo",replacing:true)
            guard session.current == nil, session.message.contains("失效") else { throw ClientError("拒绝无效密钥失败") }
            let process = Process()
            process.executableURL = Bundle.main.executableURL
            process.arguments = ["--verify-overseas",id.uuidString]
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw ClientError("新进程未能恢复绑定") }
            let offline = OverseasSession(keys:keys,api:DistributionAPI { _,_ in throw URLError(.notConnectedToInternet) })
            await offline.restore()
            guard offline.saved, offline.current == nil, !offline.message.isEmpty else { throw ClientError("断网处理失败") }
            await session.forget()
            guard !(await keys.has(.overseas)) else { throw ClientError("测试凭证未移除") }
        } catch {
            try? await keys.remove(.overseas)
            throw error
        }
        print("PASS: isolated Keychain, profile selection, invalid update, fresh process restore, expired account, offline, removal")
    }
}

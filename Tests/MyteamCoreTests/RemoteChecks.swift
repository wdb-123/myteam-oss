import CryptoKit
import Foundation
import MyteamCore

/// 手机遥控的加密和转发客户端。用假的传输层，不连网络、不碰钥匙串。
@MainActor func checkRemoteRelay() async throws {
    // 这组数据由浏览器的 WebCrypto（Node 里同一套接口）生成：手机网页就是这样加密的，Mac 必须解得开。
    let macPrivate = "YQCv+KhwL9DwZUPzWbRRsj6Hgsud1wFPxp1qnY/L+1o="
    let macPublic = "BJuQt3unGXWk9Wvy2tuoerZWU9PuBCcpA5U+XzmwQko7yosEC/a7hPFneqQyBqX1lsexL6ApilNUf8vSfAMedjs="
    let phonePublic = "BFZwo7qzjSGJI1SCWkpbvdMtRWsmPLHcHZbUgOa3G1SkaGCUNwIxbweSSs3LM2Bs1ORMBo+rbuLM5gu1a13+Sk8="
    let body = "MqyhNAcxJetdJEfWl/wDrqPcaYfDLGm1DI0xGBacYKJ0szkhtqtOXtXSNUW4nPEG9wnwYq7cG1z+NQqjrpQf56KWVLV/0NHoeEqy4NrjcFNBSHrqEQxTDBLpToy+Ft5dCNtjagBDjZgOdOFToluiGOdJc7lGRVRGpCxclecBc0FT0VvrdyhoNNLcbRk0"
    let (macID, phoneID) = ("mac-device-0001", "phone-device-001")

    let mac = try P256.KeyAgreement.PrivateKey(rawRepresentation: Data(base64Encoded: macPrivate)!)
    expect(RemoteCrypto.publicKey(of: mac) == macPublic, "public key uses the browser's raw format")
    let key = try RemoteCrypto.sharedKey(mac, peer: phonePublic, macID: macID, phoneID: phoneID)
    let packet = try RemoteCrypto.open(body, key: key, from: phoneID, to: macID)
    expect(packet.t == "task" && packet.id == "task-1" && packet.member == "xdec" && packet.text == "帮我看一下今天的回归结果" && packet.ts == 1798000000000,
           "a packet sealed by WebCrypto opens on the Mac")
    expect(RemoteCrypto.confirmationCode(macKey: macPublic, phoneKey: phonePublic) == "610109", "both ends compute the same confirmation code")
    expect(RemoteCrypto.confirmationCode(macKey: phonePublic, phoneKey: macPublic) != "610109", "the code depends on which key is the Mac's")

    // 方向、对象、密钥任何一样不对都解不开
    expect((try? RemoteCrypto.open(body, key: key, from: macID, to: phoneID)) == nil, "a packet cannot be replayed in the other direction")
    expect((try? RemoteCrypto.open(body, key: key, from: "phone-device-002", to: macID)) == nil, "a packet is bound to its sender")
    let other = try RemoteCrypto.sharedKey(mac, peer: phonePublic, macID: macID, phoneID: "phone-device-002")
    expect((try? RemoteCrypto.open(body, key: other, from: phoneID, to: macID)) == nil, "the key is bound to the pair of devices")
    var tampered = Data(base64Encoded: body)!
    tampered[20] ^= 1
    expect((try? RemoteCrypto.open(tampered.base64EncodedString(), key: key, from: phoneID, to: macID)) == nil, "a changed packet is rejected")
    expect((try? RemoteCrypto.sharedKey(mac, peer: "not-a-key", macID: macID, phoneID: phoneID)) == nil, "a malformed peer key is rejected")

    // Mac 发出的回复，另一端用自己的私钥能解开
    let phone = P256.KeyAgreement.PrivateKey()
    let phoneKey = RemoteCrypto.publicKey(of: phone)
    let out = try RemoteCrypto.sharedKey(mac, peer: phoneKey, macID: macID, phoneID: phoneID)
    let back = try RemoteCrypto.sharedKey(phone, peer: macPublic, macID: macID, phoneID: phoneID)
    let reply = RemotePacket("reply", id: "task-1", member: "xdec", text: "回归全部通过。")
    let sealed = try RemoteCrypto.seal(reply, key: out, from: macID, to: phoneID)
    let opened = try RemoteCrypto.open(sealed, key: back, from: macID, to: phoneID)
    expect(opened == reply, "a reply round-trips between the two keys")
    let again = try RemoteCrypto.seal(reply, key: out, from: macID, to: phoneID)
    expect(again != sealed, "every packet uses a fresh nonce")
    var chunk = RemotePacket("chunk", id: UUID().uuidString, n: 0)
    chunk.bytes = Data(repeating: 255, count: RemotePacket.chunkSize)
    chunk.attachments = Array(repeating: String(repeating: "报", count: 100), count: 16)
    chunk.total = chunk.bytes?.count
    let envelope = try RemoteCrypto.seal(chunk, key: out, from: macID, to: phoneID)
    let restored = try RemoteCrypto.open(envelope, key: back, from: macID, to: phoneID)
    expect(envelope.count < 64 * 1024 && restored == chunk, "binary documents fit the relay even for slash-heavy base64")
    // 步骤、提问、回答：字段名要和手机页（website/remote.js）一致
    let steps = RemotePacket("steps", id: "task-1", member: "xdec", steps: [.init(k: "run", x: "bash scripts/check.sh")], n: 7)
    let asks = RemotePacket("asks", asks: [.init(id: "q-1", member: "xdec", name: "研发", text: "现在发布吗？", options: ["发布", "先不发"])])
    let stepsOpened = try RemoteCrypto.open(try RemoteCrypto.seal(steps, key: out, from: macID, to: phoneID), key: back, from: macID, to: phoneID)
    let asksOpened = try RemoteCrypto.open(try RemoteCrypto.seal(asks, key: out, from: macID, to: phoneID), key: back, from: macID, to: phoneID)
    expect(stepsOpened == steps && asksOpened == asks, "steps and asks round-trip")
    let wire = String(data: try JSONEncoder().encode(asks), encoding: .utf8) ?? ""
    expect(wire.contains("\"asks\":[{") && wire.contains("\"options\":[\"发布\",\"先不发\"]") && !wire.contains("\"steps\""), "absent fields are left out of the packet")
    let fromPhone = try JSONDecoder().decode(RemotePacket.self, from: Data(#"{"v":1,"t":"answer","id":"a-1","ask":"q-1","text":"发布","ts":1}"#.utf8))
    expect(fromPhone.t == "answer" && fromPhone.ask == "q-1" && fromPhone.text == "发布", "an answer from the phone decodes")
    // 对话记录：手机要一页，Mac 回一页；发到群聊的任务 member 是空串
    let ask = try JSONDecoder().decode(RemotePacket.self, from: Data(#"{"v":1,"t":"history","member":"","before":"e-9","ts":1}"#.utf8))
    expect(ask.t == "history" && ask.member == "" && ask.before == "e-9", "a history request from the phone decodes")
    let page = RemotePacket("page", member: "xdec", items: [
        .init(id: "e-1", r: "u", x: "跑回归", ts: 1_800_000_000_000), .init(id: "e-2", r: "m", m: "xdec", who: "研发", x: "通过。"),
    ], before: "e-9", more: true)
    let pageOpened = try RemoteCrypto.open(try RemoteCrypto.seal(page, key: out, from: macID, to: phoneID), key: back, from: macID, to: phoneID)
    expect(pageOpened == page && pageOpened.items?.last?.who == "研发" && pageOpened.more == true, "a history page round-trips")
    let pageWire = String(data: try JSONEncoder().encode(page), encoding: .utf8) ?? ""
    expect(pageWire.contains("\"r\":\"u\"") && pageWire.contains("\"x\":\"跑回归\"") && pageWire.contains("\"more\":true"), "history items use the field names the phone page reads")
    let accepted = RemotePacket("accepted", id: "t-1", text: "研发、运营", ev: "e-3")
    let acceptedWire = String(data: try JSONEncoder().encode(accepted), encoding: .utf8) ?? ""
    expect(acceptedWire.contains("\"ev\":\"e-3\""), "accepted carries the event id of the user's message")

    // 转发客户端：请求格式、应答解析、错误分类
    final class Seen: @unchecked Sendable {
        var requests: [URLRequest] = []
        var registered = true
        let lock = NSLock()
        func add(_ r: URLRequest) { lock.lock(); requests.append(r); lock.unlock() }
    }
    let seen = Seen()
    let api = RemoteAPI(server: URL(string: "https://myteam.test")!, token: "tok-1") { request in
        seen.add(request)
        guard request.value(forHTTPHeaderField: "Authorization") == "Bearer tok-1" else { return (Data(#"{"error":"unauthorized"}"#.utf8), 401) }
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        switch (request.httpMethod ?? "", request.url!.path) {
        case ("POST", "/api/remote/devices"):
            precondition(body["kind"] as? String == "mac" && body["publicKey"] as? String == macPublic)
            return (Data(#"{"device":{"id":"mac-device-0001","kind":"mac","name":"Mac","publicKey":"\#(macPublic)","online":true,"self":true}}"#.utf8), 200)
        case ("GET", "/api/remote/poll"):
            if !seen.registered { return (Data(#"{"error":"no_device"}"#.utf8), 409) }
            precondition(request.url!.query == "after=7&wait=50" && request.timeoutInterval == 65)
            return (Data(#"{"messages":[{"id":8,"from":"phone-device-001","body":"abc","ts":1}],"devices":[{"id":"mac-device-0001","kind":"mac","name":"Mac","publicKey":"\#(macPublic)","online":true,"self":true},{"id":"phone-device-001","kind":"phone","name":"iPhone","publicKey":"p","online":false,"link":"pending","self":false}]}"#.utf8), 200)
        case ("POST", "/api/remote/links/approve"), ("POST", "/api/remote/links/remove"):
            precondition(body["id"] as? String == "phone-device-001")
            return (Data(#"{"link":"approved"}"#.utf8), 200)
        case ("POST", "/api/remote/messages"):
            if body["body"] as? String == "full" { return (Data(#"{"error":"queue_full","message":"对方积压的消息太多，等它上线后再发"}"#.utf8), 429) }
            precondition(body["to"] as? String == "phone-device-001")
            return (Data(#"{"ok":true,"id":9}"#.utf8), 200)
        default:
            return (Data(), 404)
        }
    }
    let registered = try await api.register(name: "Mac", publicKey: macPublic)
    expect(registered == "mac-device-0001", "register returns the device id")
    let polled = try await api.poll(after: 7, wait: 50)
    expect(polled.messages == [RemoteInbound(id: 8, from: "phone-device-001", body: "abc")], "poll returns messages")
    expect(polled.devices.count == 2 && polled.devices[1].link == .pending && !polled.devices[1].isMac && !polled.devices[1].online && polled.devices[0].isSelf,
           "poll returns devices with their link state")
    let now = Date()
    let invite = RemoteInvite(mac: macID, publicKey: macPublic, now: now)
    let peer = try RemoteInvite.resolve(invite.string, devices: polled.devices)
    expect(peer.id == macID, "scan selects the right Mac")
    for invalid in [RemoteInvite(mac: macID, publicKey: phonePublic), RemoteInvite(mac: phoneID, publicKey: phonePublic),
                    RemoteInvite(mac: macID, publicKey: macPublic, now: now.addingTimeInterval(-121))] {
        expect((try? RemoteInvite.resolve(invalid.string, devices: polled.devices)) == nil, "reject wrong or expired invite")
    }
    let mobile = RemoteAPI(server: api.server, token: "phone") { request in
        let data = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: String]
        if request.url?.path == "/api/remote/devices" {
            precondition(data["kind"] == "phone" && data["publicKey"] == phonePublic)
            return (Data(#"{"device":{"id":"phone-device-001"}}"#.utf8), 200)
        }
        precondition(request.url?.path == "/api/remote/links" && data["id"] == macID)
        return (Data("{}".utf8), 200)
    }
    let me = try await mobile.registerPhone(name: "iPhone", publicKey: phonePublic)
    expect(me == phoneID, "register iPhone")
    try await mobile.requestLink(to: peer.id)
    try await api.approve("phone-device-001")
    try await api.unlink("phone-device-001")
    try await api.send("cipher", to: "phone-device-001")
    do {
        try await api.send("full", to: "phone-device-001")
        expect(false, "a full queue is an error")
    } catch { expect(error.localizedDescription.contains("积压"), "server messages reach the user") }
    seen.registered = false
    do {
        _ = try await api.poll(after: 0, wait: 0)
        expect(false, "a missing registration is an error")
    } catch { expect(error as? RemoteFailure == .notRegistered, "a dropped registration asks for a new one") }
    do {
        _ = try await RemoteAPI(server: api.server, token: "expired") { _ in (Data(#"{"error":"unauthorized"}"#.utf8), 401) }.devices()
        expect(false, "an expired login is an error")
    } catch { expect(error as? RemoteFailure == .signedOut, "an expired login is told apart from a network error") }
}

/// 联调：对真实的转发服务走一遍 Mac 端的登记、确认配对、解密任务、加密回复。
/// 由 scripts/check-remote-e2e.mjs 启动本地服务器并扮演手机，不连线上、不碰钥匙串。
func runRemoteLive(server: String, token: String) async throws {
    guard let url = URL(string: server) else { throw ClientError("bad server") }
    let api = RemoteAPI(server: url, token: token)
    let key = P256.KeyAgreement.PrivateKey()
    let publicKey = RemoteCrypto.publicKey(of: key)
    let me = try await api.register(name: "Mac", publicKey: publicKey)
    print("REGISTERED \(me)"); fflush(stdout)
    var (cursor, wait) = (0, 0)
    let deadline = Date().addingTimeInterval(30)
    while Date() < deadline {
        let result = try await api.poll(after: cursor, wait: wait)
        wait = 5
        if let phone = result.devices.first(where: { !$0.isMac && $0.link == .pending }) {
            print("CODE \(RemoteCrypto.confirmationCode(macKey: publicKey, phoneKey: phone.publicKey) ?? "")"); fflush(stdout)
            try await api.approve(phone.id)
        }
        for message in result.messages {
            cursor = max(cursor, message.id)
            guard let phone = result.devices.first(where: { $0.id == message.from && $0.link == .approved }) else { continue }
            let shared = try RemoteCrypto.sharedKey(key, peer: phone.publicKey, macID: me, phoneID: phone.id)
            let packet = try RemoteCrypto.open(message.body, key: shared, from: phone.id, to: me)
            guard packet.t == "task" else { continue }
            let reply = RemotePacket("reply", id: packet.id, member: packet.member, text: "收到：\(packet.text ?? "")")
            try await api.send(try RemoteCrypto.seal(reply, key: shared, from: me, to: phone.id), to: phone.id)
            _ = try await api.poll(after: cursor, wait: 0)   // 确认收到，服务器删除这条任务
            print("REPLIED"); fflush(stdout)
            return
        }
    }
    throw ClientError("timed out waiting for the phone")
}

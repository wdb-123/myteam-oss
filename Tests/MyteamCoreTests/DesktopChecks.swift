import Foundation
import MyteamCore

func checkDesktop() throws {
    var profile = DesktopProfile()
    profile.host = "workstation.local"
    profile.user = "tester"
    profile.vncPort = 5901
    let args = try profile.sshArguments()
    precondition((try? profile.sshArguments(video: true)) == nil)
    profile.vncPort = 5900
    let videoArgs = try profile.sshArguments(video: true)
    precondition(videoArgs.suffix(3) == ["-W", "127.0.0.1:5901", "workstation.local"])
    precondition(videoArgs.contains("StrictHostKeyChecking=yes") && !videoArgs.contains("-L"))
    precondition(args.contains("StrictHostKeyChecking=yes") && args.contains("127.0.0.1:5901") && !args.contains("-L"))
    for invalid in ["-o", "a/b", "bad host", "other@host", "127.0.0.1:22"] {
        profile.host = invalid
        precondition((try? profile.sshArguments()) == nil)
        precondition((try? profile.sshArguments(video: true)) == nil)
    }
    profile.host = "127.0.0.1"
    profile.sshPort = 65536
    precondition((try? profile.sshArguments()) == nil)
    precondition(RemoteInput.pointer(x: 300, y: 721, mask: 4) == Data([5,4,1,44,2,209]))
    precondition(RemoteInput.key(0xff51, down: true) == Data([4,1,0,0,0,0,255,81]))

    let greeting = Data("RFB 003.008\n".utf8)
    let auth = greeting + Data([2,1,2]) + Data(0...15)
    let server = auth + Data([0,0,0,0, 0,2,0,2]) + Data(count: 20)
    let flv = Data([70,76,86,1,1,0,0,0,9,0,0,0,0])
    let metadata = Data([18,0,0,1, 0,0,0,0, 0,0,0,65, 0,0,0,12])
    let config = Data([9,0,0,6, 0,0,0,0, 0,0,0, 23,0,0,0,0,8, 0,0,0,17])
    let access = Data([9,0,0,7, 0,0,0,0, 0,0,0, 39,1,0,0,0,9,7, 0,0,0,18])
    var wire = server + flv + metadata + config + access + Data([9,255,255,255])
    var packets = [Data]()
    let video = DesktopStream(receive: {
        let part = Data(wire.prefix(7))
        wire.removeFirst(part.count)
        return part
    }, send: { packets.append($0) })
    try video.start(password: "test", video: true)
    precondition(packets.count == 4 && packets.last == Data([1]))
    try video.startVideo()
    let header = try video.videoPacket(), unit = try video.videoPacket()
    precondition(header.configuration && header.data == Data([8]))
    precondition(!unit.configuration && unit.data == Data([9,7]))
    precondition((try? video.videoPacket()) == nil)
    precondition(video.link == nil)
    let slot = DesktopPresentationSlot<Int>()
    precondition(slot.offer(1))
    for index in 2...1000 { precondition(!slot.offer(index)) }
    precondition(slot.take() == 1000 && slot.take() == nil && slot.offer(1001))
    precondition(slot.take() == 1001)
    for (ms, target) in [(10.0, 24), (45, 14), (100, 8)] {
        precondition(DesktopLink(roundTripMS: 12, burstMS: ms, localPointer: false).bitrate == target)
        precondition(DesktopLink(roundTripMS: 12, burstMS: ms, localPointer: true).bitrate == min(target, 14))
    }
    let marker = Data("MyteamVideo/2".utf8)
    var extended = Data(server.dropLast(4))
    extended.append(contentsOf: [0,0,0,UInt8(marker.count)])
    extended.append(marker)
    for local in [true,false] {
        var data = extended + Data("MTV2".utf8) + Data(count: DesktopLink.probeBytes) + flv + config
        var sent = [Data]()
        let enhanced = DesktopStream(receive: {
            let chunk = Data(data.prefix(733))
            data.removeFirst(chunk.count)
            return chunk
        }, send: { sent.append($0) })
        try enhanced.start(password: "test", video: true, localPointer: local)
        precondition(sent.count == 6 && sent[4] == Data([251,2]))
        precondition(enhanced.link?.localPointer == local && sent[5].last == (local ? 1 : 0))
        try enhanced.startVideo()
        let first = try enhanced.videoPacket()
        precondition(first.configuration && first.data == Data([8]))
    }
    var badGreeting = extended + Data("MTV1".utf8)
    let badHost = DesktopStream(receive: { defer { badGreeting.removeAll() }; return badGreeting }, send: { _ in })
    precondition((try? badHost.start(password: "test", video: true)) == nil)
    let rect = Data([0,0,0,1, 0,0,0,0, 0,2,0,2])
    var bytes = server + rect + Data(count: 4) + Data(0...15)
    bytes.append(contentsOf: [2,3,0,0,0,0,0,0,1,65]) // bell and clipboard, ignored
    bytes.append(rect)
    bytes.append(contentsOf: [0,0,0,5, 14, 1,2,3,0, 7,8,9,0, 1,0x11,0])
    bytes.append(rect)
    bytes.append(contentsOf: [0,0,0,5, 10, 0,0,0,0, 1,0x22,0]) // invalid tile extent
    var sent = [Data]()
    let stream = DesktopStream(receive: {
        let chunk = Data(bytes.prefix(3))
        bytes.removeFirst(chunk.count)
        return chunk
    }, send: { sent.append($0) })
    try stream.start(password: "password")
    precondition(sent.last == Data([2,0,0,6, 0,0,0,1, 0,0,0,6, 0,0,0,5, 0,0,0,0, 255,255,255,33, 255,255,255,1]))
    let expected = Data([0xb8,0x66,0x92,0x41,0x25,0xc8,0xee,0xbb,0x9d,0xeb,0xc1,0xdb,0x61,0xc5,0x38,0xe2])
    precondition(sent[0] == greeting && sent[1] == Data([2]) && sent[2] == expected && sent[3] == Data([1]))
    let first = try stream.nextFrame()
    precondition(first.width == 2 && first.height == 2 && first.pixels == Data(0...15))
    precondition(sent.suffix(2) == [Data([3,0,0,0,0,0,0,2,0,2]), Data([3,1,0,0,0,0,0,2,0,2])])
    let second = try stream.nextFrame()
    precondition(second.pixels == Data([1,2,3,0,1,2,3,0,1,2,3,0,7,8,9,0]))
    precondition(first.pixels == Data(0...15) && sent.last?[1] == 1)
    precondition((try? stream.nextFrame()) == nil)

    func decoder(_ updates: Data) throws -> DesktopStream {
        var pending = server + updates
        let result = DesktopStream(receive: {
            let chunk = Data(pending.prefix(5))
            pending.removeFirst(chunk.count)
            return chunk
        }, send: { packet in
            if packet.count == 32 && packet.first == 2 {
                precondition(packet[4..<12] == Data([0,0,0,1,0,0,0,7]))
            }
        })
        try result.start(password: "test", compact: true)
        return result
    }
    let tight = rect + Data([0,0,0,7])
    let compressed = Data([120,1,98,96,100,98,102,97,101,99,231,224,228,226,6,0,0,0,255,255])
    let continuation = Data([98,64,98,3,0,0,0,255,255])
    var updates = tight + Data([1,UInt8(compressed.count)]) + compressed
    updates.append(tight + Data([0,UInt8(continuation.count)]) + continuation)
    updates.append(tight + Data([0x81,1,2,3])) // fill and reset stream zero
    updates.append(tight + Data([0,UInt8(compressed.count)]) + compressed)
    updates.append(tight + Data([0x40,1,1, 1,2,3, 4,5,6, 128,64])) // two-color palette
    updates.append(Data([0,0,0,1, 0,0,0,1, 0,2,0,1, 0,0,0,1, 0,0,0,0])) // copy first row
    updates.append(rect + Data([0,0,0,6,0,0,0,24,120,156,99,96,100,98,102,97,101,99,231,224,228,226,230,225,229,227,7,0,2,184,0,121]))
    let compressedStream = try decoder(updates)
    let gradient = try decoder(Data([0,0,0,0, 0,0,0,1, 0,0,0,0, 0,2,0,1, 0,0,0,7, 0x40,2, 10,20,30,1,2,3]))
    let row = try gradient.nextFrame()
    precondition(row.pixels.prefix(8) == Data([30,20,10,0,33,22,11,0]))
    let rgb = Data([2,1,0,0,5,4,3,0,8,7,6,0,11,10,9,0])
    let solid = Data([3,2,1,0,3,2,1,0,3,2,1,0,3,2,1,0])
    for expected in [rgb, rgb, solid, rgb,
                     Data([6,5,4,0,3,2,1,0,3,2,1,0,6,5,4,0]),
                     Data([6,5,4,0,3,2,1,0,6,5,4,0,3,2,1,0]), Data(0...15)] {
        let frame = try compressedStream.nextFrame()
        precondition(frame.pixels == expected)
    }
    precondition(compressedStream.bytesReceived == server.count + updates.count)
    for invalid in [tight + Data([0,3,1,2,3]), tight + Data([0x90,2,0,0]),
                    tight + Data([0x40,1,2,1,2,3,4,5,6,7,8,9,0,0,0,3]),
                    rect + Data([0,0,0,1,0,1,0,0])] {
        let broken = try decoder(invalid)
        precondition((try? broken.nextFrame()) == nil)
    }

    func rejected(_ input: Data) -> Bool {
        var remaining = input
        let test = DesktopStream(receive: { defer { remaining = Data() }; return remaining }, send: { _ in })
        return (try? test.start(password: "sample")) == nil
    }
    precondition(rejected(greeting + Data([1,1]))) // no anonymous fallback
    precondition(rejected(auth + Data([0,0,0,1])))
    precondition(rejected(auth + Data([0,0,0,0,255,255,255,255])))
    precondition(rejected(greeting.prefix(8)))
    var old = Data("RFB 003.003\n".utf8) + Data([0,0,0,2]) + auth.suffix(16) + server.suffix(28)
    old.append(contentsOf: [0,0,0,1,0,0,0,0,0,3,0,1,255,255,255,33])
    let legacy = DesktopStream(receive: { defer { old = Data() }; return old }, send: { _ in })
    try legacy.start(password: "test")
    let resized = try legacy.nextFrame()
    precondition(resized.width == 3 && resized.height == 1 && resized.pixels.count == 12)
    print("PASS: SSH validation, RFB auth, FLV/AVC framing, pipelining, Tight, zlib, CopyRect, raw, Hextile, resize, bounds, input")
}

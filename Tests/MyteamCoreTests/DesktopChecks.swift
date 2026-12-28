import Foundation
import MyteamCore
import MyteamDesktop

func checkDesktop() throws {
    var profile = DesktopProfile()
    profile.host = "alex"
    profile.user = "10.1.2.3"
    precondition((try? profile.sshOptions()) == nil)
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
    for flag: UInt8 in [0,1] {
        var raw = Data("MTL1".utf8) + Data([7,128,4,56,flag,1]) + flv
        let pipe = DesktopStream(receive: { defer { raw.removeAll() }; return raw }, send: { _ in preconditionFailure() })
        let status = try pipe.startLinux()
        precondition(status.mayControl == (flag == 1) && status.gpu && pipe.desktopSize.width == 1920 && pipe.desktopSize.height == 1080)
        try pipe.startVideo()
    }
    for code in ["DENY", "OFFL", "FAIL", "RFB "] {
        let pipe = DesktopStream(receive: { Data(code.utf8) }, send: { _ in preconditionFailure() })
        precondition((try? pipe.startLinux()) == nil)
    }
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
    try checkDesktopPairing()
}

func checkDesktopPairing() throws {
    let raw = Data([0, 0, 0, 11]) + Data("ssh-ed25519".utf8) + Data([0, 0, 0, 32]) + Data(repeating: 7, count: 32)
    let blob = raw.base64EncodedString()
    let key = try DesktopPairing.key("ssh-ed25519 \(blob) Myteam-Desktop\n")
    precondition(key.blob == blob && key.id.count == 64 && key.id.allSatisfy(\.isHexDigit))
    precondition((try? DesktopPairing.key("ssh-rsa \(blob)")) == nil && (try? DesktopPairing.key("ssh-ed25519 AAAA")) == nil)

    // The code is the start of OpenSSH's SHA256 fingerprint, compared without case or dashes.
    let code = DesktopPairing.code(hostKeyBlob: blob)!
    precondition(code.count == 12 && code == code.uppercased())
    precondition(DesktopPairing.normalize(DesktopPairing.display(code).lowercased()) == code)
    precondition(DesktopPairing.display("ABCDEFGHIJKL") == "ABCD-EFGH-IJKL")
    let scan = "# office:2222 SSH-2.0\n[office]:2222 ssh-rsa AAAA\n[office]:2222 ssh-ed25519 \(blob)\n"
    precondition(DesktopPairing.scanned(scan, host: "office", port: 2222)?.line == "[office]:2222 ssh-ed25519 \(blob)")
    precondition(DesktopPairing.scanned(scan, host: "office", port: 2222)?.code == code)
    precondition(DesktopPairing.scanned(scan, host: "other", port: 2222) == nil)
    precondition(DesktopPairing.scanned("office ssh-ed25519 \(blob)", host: "office", port: 22)?.line == "office ssh-ed25519 \(blob)")

    let jpeg = Data([0xff, 0xd8, 0xff, 0xe0, 1, 2, 3])
    let encoded = jpeg.base64EncodedString()
    precondition(DesktopPairing.thumbnail(Data("MYTEAM-THUMB\n\(encoded.prefix(4))\n\(encoded.dropFirst(4))\n".utf8)) == .image(jpeg))
    precondition(DesktopPairing.thumbnail(Data("MYTEAM-THUMB\r\n\(Data([1, 2, 3, 4]).base64EncodedString())".utf8)) == .invalid)
    precondition(DesktopPairing.thumbnail(Data("MYTEAM-NOSCREEN\n".utf8)) == .noScreen)
    precondition(DesktopPairing.thumbnail(Data("MYTEAM-REVOKED\n".utf8)) == .revoked)
    precondition(DesktopPairing.thumbnail(Data("MYTEAM-WAYLAND\n".utf8)) == .offline)
    precondition(DesktopPairing.thumbnail(Data()) == .invalid)

    // Commands carry only the public key and fixed text, and grant a single loopback desktop port.
    for os in DesktopOS.allCases {
        let command = DesktopPairing.command(for: os, key: key, vncPort: 5900)
        precondition(command.contains(blob) && command.contains("Myteam-Link-\(key.id)"))
        precondition(command.contains(#"permitopen="127.0.0.1:5900""#) && command.contains("restrict,"))
        precondition(!command.contains("PRIVATE KEY") && !command.lowercased().contains("password"))
    }
    let unix = DesktopPairing.command(for: .linux, key: key, vncPort: 5900)
    precondition(unix.hasPrefix("sh <<'MYTEAM'\n") && unix.hasSuffix("\nMYTEAM"))
    precondition(unix.contains("\nLINK\n") && !unix.contains("eval ") && !unix.contains("$SSH_ORIGINAL_COMMAND\n"))
    // Optional: write the commands out so they can be run against a scratch HOME.
    if let dump = ProcessInfo.processInfo.environment["MYTEAM_PAIRING_DUMP"] {
        for os in DesktopOS.allCases {
            try DesktopPairing.command(for: os, key: key, vncPort: 5900)
                .write(toFile: dump + "/pair-" + os.rawValue + ".txt", atomically: true, encoding: .utf8)
        }
    }
    let windows = DesktopPairing.command(for: .windows, key: key, vncPort: 5900)
    precondition(windows.contains("\n'@\n") && windows.contains("administrators_authorized_keys"))
    precondition(windows.contains(#"-File \"' + (Join-Path $d 'link.ps1') + '\" \#(key.id)""#))

    // Password pairing sends the same script on stdin and reads a fixed marker back.
    precondition(DesktopPairing.runner(for: .linux) == "sh -s" && DesktopPairing.runner(for: .mac) == "sh -s")
    let runner = DesktopPairing.runner(for: .windows)
    let decoded = [UInt8](Data(base64Encoded: String(runner.split(separator: " ").last!))!)
    var units: [UInt16] = []
    for index in stride(from: 0, to: decoded.count - 1, by: 2) {
        units.append(UInt16(decoded[index]) | (UInt16(decoded[index + 1]) << 8))
    }
    let bootstrap = String(decoding: units, as: UTF16.self)
    precondition(runner.hasPrefix("powershell.exe ") && bootstrap.contains("[Console]::In.ReadToEnd()") && !runner.contains("\""))
    for os in DesktopOS.allCases {
        precondition(DesktopPairing.command(for: os, key: key, vncPort: 5900).contains("MYTEAM-PAIRED"))
    }
    if case .failure = DesktopPairing.installed("已允许\r\nMYTEAM-PAIRED\r\n") { preconditionFailure("paired marker") }
    if case .failure(let error) = DesktopPairing.installed("MYTEAM-ERROR 请以管理员身份运行\n") {
        precondition(error.localizedDescription == "请以管理员身份运行")
    } else { preconditionFailure("error marker") }
    if case .success = DesktopPairing.installed("") { preconditionFailure("empty output") }

    var profile = DesktopProfile()
    profile.host = "office"
    profile.user = "alex"
    let legacy = try JSONEncoder().encode(profile)
    precondition(!String(decoding: legacy, as: UTF8.self).contains("\"os\""))
    let old = try JSONDecoder().decode(DesktopProfile.self, from: legacy)
    precondition(old.os == nil && old.host == "office")
    profile.os = .windows
    let updated = try JSONDecoder().decode(DesktopProfile.self, from: JSONEncoder().encode(profile))
    precondition(updated.os == .windows)
    print("PASS: desktop pairing key, code, host scan, thumbnail parsing, pairing commands")
}

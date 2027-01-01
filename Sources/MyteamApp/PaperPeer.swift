import Foundation
import WebKit

/// A single ordered, DTLS-protected WebRTC file channel. Signalling, including the
/// SDP certificate fingerprints, only travels inside the paired encrypted session.
@MainActor
final class PaperPeer {
    var answer: String?
    private let web: WKWebView
    init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.inactiveSchedulingPolicy = .none
        web = WKWebView(frame: .zero, configuration: config)
        web.loadHTMLString("<!doctype html><title>Myteam</title>", baseURL: URL(string: "https://local.myteam.invalid/"))
    }

    private func run(_ script: String, _ args: [String: String] = [:]) async throws -> String {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
            web.callAsyncJavaScript(script, arguments: args, in: nil, in: .page) { result in
                continuation.resume(with: result.map { $0 as? String ?? "" })
            }
        }
    }

    func close() {
        web.evaluateJavaScript("window.peer?.close()")
        web.stopLoading()
    }

    func offer(addresses: [String]) async throws -> String {
        let deadline = ContinuousClock.now + .seconds(2)
        while web.isLoading && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(25)) }
        _ = try await run("""
        const p=window.peer=new RTCPeerConnection({iceServers:[{urls:'stun:stun.l.google.com:19302'}]});
        const c=window.pipe=p.createDataChannel('paper-v2',{ordered:true,negotiated:true,id:0});
        c.onmessage=e=>{if(e.data==='saved')window.saved=true};
        p.createOffer().then(o=>p.setLocalDescription(o)).catch(()=>p.close());
        """)
        for i in 0..<20 {
            try await Task.sleep(for: .milliseconds(50))
            let sdp = try await run("""
            const s=peer.localDescription?.sdp||'';
            return (peer.iceGatheringState==='complete'||s.includes(' typ srflx')||late==='1')?s:'';
            """, ["late": i > 12 ? "1":"0"])
            if sdp.contains("a=candidate:"), sdp.utf8.count <= 16384 {
                // Some networks suppress multicast DNS. Include numeric private
                // candidates in the *encrypted* offer to the approved phone only.
                var lines = [String]()
                for line in sdp.components(separatedBy: "\r\n") {
                    let fields = line.components(separatedBy: " ")
                    if line.hasPrefix("a=candidate:"), fields.count >= 8, fields[4].hasSuffix(".local"),
                       fields[7] == "host" {
                        for ip in addresses.prefix(5) {
                            lines.append(line.replacingOccurrences(of: fields[4], with: ip))
                        }
                    }
                    lines.append(line)
                }
                let result = lines.joined(separator: "\r\n")
                return result.utf8.count <= 16384 ? result : sdp
            }
        }
        return ""
    }

    /// Bound the signalling wait and bufferedAmount. Never enqueue a whole PDF
    /// in WebKit, and recheck authorization between batches.
    func transmit(_ data: Data, allowed: () -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(4)
        while answer == nil && ContinuousClock.now < deadline && allowed() {
            try await Task.sleep(for: .milliseconds(40))
        }
        guard let answer, !answer.isEmpty, answer.utf8.count <= 16384 else { return false }
        _ = try await run("peer.setRemoteDescription({type:'answer',sdp}).catch(()=>peer.close());", ["sdp":answer])
        var offset = 0
        var timeout = ContinuousClock.now + .seconds(3)
        while allowed() && ContinuousClock.now < timeout {
            let end = min(data.count, offset + 256 * 1024)
            let status = try await run("""
            if(window.saved)return 'saved';
            if(['failed','closed'].includes(peer.connectionState)||pipe.readyState==='closed')return 'closed';
            return pipe.readyState==='open' && pipe.bufferedAmount<262144?'send':'wait';
            """)
            if status == "saved" { return offset == data.count }
            if status == "closed" { return false }
            if status != "send" || offset == data.count {
                try await Task.sleep(for: .milliseconds(35))
                continue
            }
            try Task.checkCancellation()
            guard allowed() else { return false }
            _ = try await run("""
            const b=atob(batch), bytes=new Uint8Array(b.length);
            for(let i=0;i<b.length;i++)bytes[i]=b.charCodeAt(i);
            for(let i=0;i<bytes.length;i+=16384)pipe.send(bytes.slice(i,i+16384).buffer);
            """, ["batch":data.subdata(in:offset..<end).base64EncodedString()])
            offset = end
            timeout = ContinuousClock.now + .seconds(5)
        }
        return false
    }
}

/// One burst budget across phones and documents. Thereafter two packets/sec
/// leave space for chat even during sustained transfers (<= 180/minute).
@MainActor
final class PaperRelayBudget {
    private var tokens = 60.0
    private var last = ProcessInfo.processInfo.systemUptime
    func acquire() async throws {
        while true {
            try Task.checkCancellation()
            let now = ProcessInfo.processInfo.systemUptime
            tokens = min(60, tokens + 2 * (now - last))
            last = now
            if tokens >= 1 { tokens -= 1; return }
            try await Task.sleep(for: .seconds((1 - tokens) / 2))
        }
    }
}

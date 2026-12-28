import Foundation

/// A member's scoped MCP server stays on the Mac. Two ends of a short-lived
/// guest Unix socket carry only MCP messages, never the database or snapshot.
/// This is independent of the optional project-wide SSH / standalone bridge.
package final class CageMemberBridge {
    private let server = Process()
    private let relay = Process()
    package let config: String

    package init(cli: URL, directory: URL, program: URL, arguments: [String], environment: [String: String], sshConfig: String? = nil) throws {
        let address = "myteam-member-" + UUID().uuidString
        let client = ["command": "/usr/bin/python3", "args": ["-I", "-c", Self.client, address]] as [String: Any]
        var servers = ["myteam_context": client]
        if let sshConfig {
            let parsed = try JSONSerialization.jsonObject(with: Data(sshConfig.utf8)) as? [String: [String: [String: Any]]]
            guard let ssh = parsed?["mcpServers"]?["myteam"] else { throw ClientError("无法加载远程工具。") }
            servers["myteam"] = ssh
        }
        let spec = ["mcpServers": servers]
        config = String(decoding: try JSONSerialization.data(withJSONObject: spec), as: UTF8.self)
        let calls = Pipe(), replies = Pipe()
        server.executableURL = program
        server.arguments = arguments
        server.environment = environment
        server.standardInput = calls
        server.standardOutput = replies
        server.standardError = FileHandle.nullDevice
        relay.executableURL = cli
        relay.arguments = ["run", "--workdir", directory.path, "/usr/bin/python3", "-I", "-c", Self.listener, address]
        relay.currentDirectoryURL = directory
        relay.environment = CageRuntime.environment
        relay.standardInput = replies
        relay.standardOutput = calls
        relay.standardError = FileHandle.nullDevice
        try server.run()
        do { try relay.run() }
        catch { stop(); throw error }
    }

    package func stop() {
        for child in [relay, server] where child.isRunning { child.terminate() }
    }

    // A separate connection per task, with no TCP port, shared file or global registration.
    private static let pump = #"""
    import os, socket, sys, select, time
    address = '\0' + sys.argv[1]
    def pump(sock):
        while True:
            ready, _, _ = select.select([0, sock], [], [], 3600)
            if not ready: return
            for source in ready:
                data = os.read(0, 32768) if source == 0 else sock.recv(32768)
                if not data: return
                if source == 0: sock.sendall(data)
                else:
                    sys.stdout.buffer.write(data)
                    sys.stdout.buffer.flush()

    """#
    private static let listener = pump + #"""
    with socket.socket(socket.AF_UNIX) as s:
        s.bind(address)
        s.listen(1)
        s.settimeout(45)
        conn, _ = s.accept()
        with conn: pump(conn)
    """#
    private static let client = pump + #"""
    with socket.socket(socket.AF_UNIX) as s:
        deadline = time.monotonic() + 8
        while True:
            try:
                s.connect(address)
                break
            except ConnectionRefusedError:
                if time.monotonic() >= deadline: raise
                time.sleep(0.05)
        pump(s)
    """#
}

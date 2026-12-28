import Foundation
import MyteamCore
import MyteamDesktop

/// One fixed read-only command on a previously trusted host. Never relay stderr,
/// banners or arbitrary shell output into an employee's conversation.
enum ApprovedSSH {
    @MainActor static func run(_ request: DeviceRequest, password: String) async throws -> String {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = request.arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        let endpoint = try DesktopAskpass.listen()
        process.environment = [
            "SSH_ASKPASS": Bundle.main.executablePath ?? "",
            "SSH_ASKPASS_REQUIRE": "force", "MYTEAM_DESKTOP_LOGIN": request.user + "@" + request.host,
            DesktopAskpass.variable: endpoint.path, "LC_ALL": "C"
        ]
        do { try process.run() } catch {
            close(endpoint.socket)
            unlink(endpoint.path)
            throw ClientError("未能启动本机 SSH。")
        }
        let source = DesktopAskpass.serve(endpoint, ssh: process.processIdentifier, password: password)
        defer {
            source.cancel()
            if process.isRunning { process.terminate() }
            try? pipe.fileHandleForReading.close()
        }
        // All four replies fit in a pipe. A stalled or noisy peer is cut off.
        let deadline = ContinuousClock.now + .seconds(20)
        while process.isRunning {
            if ContinuousClock.now >= deadline { throw ClientError("设备检查超时。请核对网络和设备状态。") }
            try await Task.sleep(for: .milliseconds(80))
        }
        guard process.terminationStatus == 0 else {
            throw ClientError("检查失败。请核对已信任的 SSH 主机、账号、密码和远端命令。没有尝试其他密码。")
        }
        let bytes = try pipe.fileHandleForReading.read(upToCount: 4097) ?? Data()
        guard let report = report(request, data: bytes, password: password) else {
            throw ClientError("返回内容与检查项不符，未发给员工。")
        }
        return report
    }

    static func report(_ request: DeviceRequest, data: Data, password: String) -> String? {
        guard data.count <= 4096, let raw = String(data: data, encoding: .utf8),
              !raw.contains(password) else { return nil }
        let lines = raw.split(whereSeparator: \.isNewline)
        guard let last = lines.last else { return nil }
        switch request.check {
        case .login:
            guard last.split(separator: "\\").last?.lowercased() == request.user.lowercased() else { return nil }
            return "SSH 登录验证通过。"
        case .disk:
            let fields = last.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 6, fields.last == "/", let usage = fields.first(where: { $0.wholeMatch(of: /[0-9]{1,3}%/) != nil }) else { return nil }
            return "根分区已用 " + usage
        case .load:
            guard let loads = last.firstMatch(of: /load averages?:\s*([0-9.]+)[, ]+([0-9.]+)[, ]+([0-9.]+)\s*$/) else { return nil }
            return "系统负载（1、5、15 分钟） \(loads.1) / \(loads.2) / \(loads.3)"
        case .gpu:
            let rows = lines.compactMap { line -> String? in
                guard let m = line.wholeMatch(of: /([0-9]+), ([A-Za-z0-9 ._-]{1,64}), ([0-9]+) MiB, ([0-9]+) MiB, ([0-9]+) %/) else { return nil }
                return "GPU \(m.1) · \(m.2) · 显存 \(m.3)/\(m.4) MiB · 利用率 \(m.5)%"
            }
            return rows.isEmpty ? nil : rows.joined(separator: "\n")
        }
    }
}

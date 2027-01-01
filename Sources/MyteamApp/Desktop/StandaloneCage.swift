import Foundation
import MyteamCore
import Observation

/// One host for all standalone Claude accounts. The pipe is a lifetime lease:
/// closing Myteam also closes the host, even when the app exits unexpectedly.
@MainActor @Observable
final class StandaloneCage {
    static let shared = StandaloneCage()
    private static let setting = "MyteamManagedCage"
    private(set) var enabled = UserDefaults.standard.bool(forKey: setting)
    private(set) var status = ""
    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var lease: Pipe?

    func setEnabled(_ value: Bool) {
        UserDefaults.standard.set(value, forKey: Self.setting)
        enabled = value
        if value { start() }
        else {
            try? lease?.fileHandleForWriting.write(contentsOf: Data("remove\n".utf8))
            try? lease?.fileHandleForWriting.close()
            status = ""
        }
    }

    func start() {
        guard enabled, process == nil else { return }
        guard let script = Bundle.main.resourceURL?.appendingPathComponent("cage-memory/managed.py"),
              FileManager.default.fileExists(atPath: script.path) else {
            status = "未找到独立桥接，请更新完整应用。"
            return
        }
        let child = Process(), input = Pipe(), output = Pipe()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        child.arguments = ["-I", "-u", script.path]
        child.currentDirectoryURL = script.deletingLastPathComponent()
        child.environment = ProcessInfo.processInfo.environment.filter {
            ["HOME","PATH","LANG","USER","TMPDIR","SSH_AUTH_SOCK"].contains($0.key)
        }
        child.standardInput = input
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        status = "正在检测 Cage…"
        process = child
        lease = input
        do {
            try child.run()
            Task {
                do {
                    for try await line in output.fileHandleForReading.bytes.lines {
                        if enabled { status = line }
                    }
                } catch {}
                process = nil
                lease = nil
                if enabled {
                    status = "桥接已停止，稍后重连。"
                    try? await Task.sleep(for: .seconds(10))
                    start()
                }
            }
        } catch {
            process = nil
            lease = nil
            status = "无法启动桥接，请检查 Mac 的 Python 3。"
        }
    }
}

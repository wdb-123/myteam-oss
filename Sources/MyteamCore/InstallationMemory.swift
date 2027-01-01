import Foundation

/// One local receipt per platform. No device identifiers, paths, app lists or transcripts.
package enum InstallationMemory {
    static let target = "myteam:local"
    static let hint = "查本机 Myteam 或 iPhone 实装版本，用 myteam_ssh(action: inspect, id: myteam:local) 让 Mac 直接核验。不要 SSH localhost、点桌面或拿源码版本推断。"
    static let directory = MemoryInterface.teamFile.deletingLastPathComponent()
    static var phoneURL: URL { directory.appendingPathComponent("iphone-install.json") }
    static var macURL: URL { directory.appendingPathComponent("mac-launch.json") }

    struct Receipt: Codable {
        let version: String
        let build: String
        let checked: Double
        var valid: Bool {
            version.wholeMatch(of: /[0-9]+(?:\.[0-9]+){0,3}/) != nil &&
            build.wholeMatch(of: /[0-9]+(?:\.[0-9]+){0,2}/) != nil &&
            version.count <= 32 && build.count <= 32 && checked > 0 && checked <= Date().timeIntervalSince1970 + 60
        }
        var line: String {
            "\(version)（\(build)） · \(Date(timeIntervalSince1970: checked).formatted(.iso8601))"
        }
        func save(to url: URL) throws {
            guard valid else { throw ClientError("版本号无效") }
            try JSONEncoder().encode(self).write(to: url, options: .atomic)
        }
        static func read(_ file: URL) -> Self? {
            guard let data = try? Data(contentsOf: file), data.count < 1024,
                  let receipt = try? JSONDecoder().decode(Self.self, from: data), receipt.valid else { return nil }
            return receipt
        }
    }

    static func recordMacLaunch() {
        let app = Bundle.main
        guard app.bundleIdentifier == "local.myteam.staff",
              let version = app.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let build = app.object(forInfoDictionaryKey: "CFBundleVersion") as? String else { return }
        try? Receipt(version: version, build: build, checked: Date().timeIntervalSince1970).save(to: macURL)
    }

    static func relevant(_ text: String) -> Bool {
        ["iphone","ios","苹果手机","手机版","实装","安装记录","版本","构建号","查一下mac","查一下 mac"]
            .contains(where: text.localizedCaseInsensitiveContains)
    }

    static func history(_ input: [String: Any]) -> String { history(input, mac: macURL, phone: phoneURL) }

    package static func history(_ input: [String: Any], mac: URL, phone: URL) -> String {
        guard let query = input["query"] as? String, input["kind"] == nil,
              relevant(query)
        else { return "" }
        let rows = [Receipt.read(mac).map { "Mac 上次启动 " + $0.line },
                    Receipt.read(phone).map { "iPhone 上次实测 " + $0.line }].compactMap { $0 }
        return rows.isEmpty ? "" : "Myteam 安装记忆（历史，当前版本需重新核验）\n" + rows.joined(separator: "\n") + "\n"
    }

    private struct Report: Decodable {
        struct Device: Decodable {
            struct Hardware: Decodable { let deviceType: String? }
            struct Connection: Decodable { let pairingState, transportType: String? }
            let identifier: String
            let hardwareProperties: Hardware
            let connectionProperties: Connection
        }
        struct App: Decodable { let name, bundleIdentifier, version, bundleVersion: String? }
        struct Result: Decodable { let devices: [Device]?; let apps: [App]? }
        let result: Result
    }

    static func inspect() -> String { inspect(phone: phoneURL, mac: macURL, fetch: readDevice) }

    package static func inspect(phone: URL, mac: URL, fetch: ([String]) throws -> Data) -> String {
        let prefix = "Mac 本机 · macOS \(ProcessInfo.processInfo.operatingSystemVersionString)\n" +
            (Receipt.read(mac).map { "Myteam Mac 上次启动 " + $0.line + "\n" } ?? "")
        func unknown(_ reason: String) -> String {
            prefix + "iPhone 当前实装未知。\(reason)" +
                (Receipt.read(phone).map { "\n仅供参考，历史核验 " + $0.line + "，不代表当前设备或版本。" } ?? "")
        }
        do {
            let decoder = JSONDecoder()
            let list = try decoder.decode(Report.self, from: fetch(["list", "devices"]))
            let phones = (list.result.devices ?? []).filter {
                $0.hardwareProperties.deviceType == "iPhone" && $0.connectionProperties.pairingState == "paired"
            }
            let wired = phones.filter { $0.connectionProperties.transportType == "wired" }
            let candidates = wired.isEmpty ? phones : wired
            guard candidates.count == 1, let device = candidates.first, UUID(uuidString: device.identifier) != nil else {
                return unknown("请用数据线连接一台已信任且解锁的 iPhone。")
            }
            let report = try decoder.decode(Report.self, from: fetch(["device","info","apps","--device",device.identifier,
                "--filter","bundleIdentifier BEGINSWITH 'sale.myteam.phone'"]))
            let matches = (report.result.apps ?? []).filter {
                guard let id = $0.bundleIdentifier else { return false }
                return $0.name == "Myteam" && (id == "sale.myteam.phone" || id.hasPrefix("sale.myteam.phone."))
            }
            guard matches.count == 1, let app = matches.first, let version = app.version, let build = app.bundleVersion else {
                return unknown("没有唯一匹配的 Myteam 开发安装包。")
            }
            let receipt = Receipt(version: version, build: build, checked: Date().timeIntervalSince1970)
            guard receipt.valid else { return unknown("设备未返回有效版本。") }
            let result = prefix + "iPhone 真机实测 · Xcode devicectl · Myteam " + receipt.line
            do { try receipt.save(to: phone); return result + " · 已更新共享安装记忆" }
            catch { return result + " · 共享安装记忆写入失败" }
        } catch { return unknown("无法通过 Xcode 核验，请检查开发工具、连接和锁屏状态。") }
    }

    private static func readDevice(_ args: [String]) throws -> Data {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: folder) }
        let file = folder.appendingPathComponent("result.json")
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        child.arguments = ["devicectl"] + args + ["--timeout","10","--json-output",file.path]
        child.currentDirectoryURL = folder
        child.environment = ["PATH":"/usr/bin:/bin", "HOME":URL.homeDirectory.path]
        child.standardInput = FileHandle.nullDevice
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        try child.run()
        let deadline = ProcessInfo.processInfo.systemUptime + 13
        while child.isRunning && ProcessInfo.processInfo.systemUptime < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if child.isRunning { ProcessTree.stop(child); throw ClientError("版本核验超时") }
        guard child.terminationStatus == 0 else { throw ClientError("设备查询失败") }
        return try Data(contentsOf: file)
    }
}

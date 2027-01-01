import Foundation
import MyteamCore

/// Installed packages and, separately, what they saved. Uninstalling removes the first and keeps the second.
package struct PluginFolder: Sendable {
    package let root: URL
    private var packages: URL { root.appendingPathComponent("Packages", isDirectory: true) }
    private var saved: URL { root.appendingPathComponent("Data", isDirectory: true) }
    package init(root: URL) { self.root = root }

    /// A private copy waiting for the user's yes. What was reviewed is exactly what gets installed.
    package struct Staged: Sendable, Identifiable {
        package let package: PluginPackage
        package let files: Int
        package let replaces: PluginPackage?
        package var id: String { package.folder.path }
    }

    package static let maxFiles = 5_000, maxBytes = 100_000_000
    private static let skipped: Set<String> = [".git", ".DS_Store", "__pycache__", ".bin"]

    package func stage(_ source: URL, reserved: Set<String> = []) throws -> Staged {
        let fm = FileManager.default
        try fm.createDirectory(at: packages, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let copy = packages.appendingPathComponent(".staged-\(UUID().uuidString)", isDirectory: true)
        do {
            let own = source.standardizedFileURL.lastPathComponent
            _ = try PluginPackage(folder: source, named: own)
            var count = 0, bytes = 0
            try Self.copy(source, to: copy, count: &count, bytes: &bytes)
            var package = try PluginPackage(folder: copy, named: own)
            guard !reserved.contains(package.name.lowercased()) else { throw ClientError("「\(package.name)」是内置插件的标识，请换一个。") }
            let current = try? load(packages.appendingPathComponent(package.name))
            package.permissions = current?.permissions ?? []
            return Staged(package: package, files: count, replaces: current)
        } catch { try? fm.removeItem(at: copy); throw error }
    }

    private static func copy(_ source: URL, to target: URL, count: inout Int, bytes: inout Int) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: target, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for item in try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey]) {
            let name = item.lastPathComponent
            if skipped.contains(name) { continue }
            let values = try item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
            guard values.isSymbolicLink != true else { throw ClientError("插件里有链接文件「\(name)」，无法安装。") }
            let to = target.appendingPathComponent(name)
            if values.isDirectory == true { try copy(item, to: to, count: &count, bytes: &bytes); continue }
            guard values.isRegularFile == true else { throw ClientError("插件里有特殊文件「\(name)」，无法安装。") }
            count += 1
            bytes += values.fileSize ?? 0
            guard count <= maxFiles, bytes <= maxBytes else { throw ClientError("插件太大：最多 \(maxFiles) 个文件、\(maxBytes / 1_000_000) MB。") }
            try fm.copyItem(at: item, to: to)
        }
    }

    package func discard(_ staged: Staged) { try? FileManager.default.removeItem(at: staged.package.folder) }

    /// `permissions` is what the user gave in the review.
    @discardableResult package func install(_ staged: Staged, permissions: [PluginPackage.Permission]) throws -> PluginPackage {
        let fm = FileManager.default
        let target = packages.appendingPathComponent(staged.package.name, isDirectory: true)
        let old = packages.appendingPathComponent(".old-\(UUID().uuidString)", isDirectory: true)
        let had = fm.fileExists(atPath: target.path)
        if had { try fm.moveItem(at: target, to: old) }
        do {
            try fm.moveItem(at: staged.package.folder, to: target)
            _ = try PluginPackage(folder: target)
            try grant(permissions, to: staged.package.name)
            try write([:], "views", of: staged.package.name)
            try? fm.removeItem(at: old)
            return try load(target)
        } catch {
            try? fm.removeItem(at: target)
            if had { try? fm.moveItem(at: old, to: target) }
            throw error
        }
    }

    /// What it was allowed goes with it: a different package could take the same name later.
    package func remove(_ name: String) throws {
        try FileManager.default.removeItem(at: packages.appendingPathComponent(name))
        for file in ["grants", "views"] { try? FileManager.default.removeItem(at: record(name, file)) }
    }

    package func grant(_ permissions: [PluginPackage.Permission], to name: String) throws {
        try write(Dictionary(uniqueKeysWithValues: Set(permissions).map { ($0.rawValue, "true") }), "grants", of: name)
    }

    private func load(_ folder: URL) throws -> PluginPackage {
        var package = try PluginPackage(folder: folder)
        let given = read("grants", of: package.name)
        package.permissions = PluginPackage.Permission.allCases.filter { given[$0.rawValue] == "true" }
        return package
    }

    /// Installed packages by name. A damaged one is reported and not loaded.
    package func installed() -> (packages: [PluginPackage], problems: [String: String]) {
        let fm = FileManager.default
        var found: [PluginPackage] = [], problems: [String: String] = [:]
        for folder in (try? fm.contentsOfDirectory(at: packages, includingPropertiesForKeys: nil)) ?? [] {
            let name = folder.lastPathComponent
            // A review cut off by a crash leaves its copy behind.
            if name.hasPrefix(".staged-") { try? fm.removeItem(at: folder); continue }
            if name.hasPrefix(".") { continue }
            do {
                let package = try load(folder)
                guard package.name == name else { throw ClientError("标识和文件夹名不一致。") }
                found.append(package)
            } catch { problems[name] = error.localizedDescription }
        }
        return (found.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }, problems)
    }

    /// The only folder a package may always write. It is the process's HOME.
    package func home(of name: String) throws -> URL {
        let url = saved.appendingPathComponent(name).appendingPathComponent("files", isDirectory: true)
        try FileManager.default.createDirectory(at: url.appendingPathComponent("tmp"), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return url
    }

    /// Kept outside `home`, so the process cannot change them.
    private func record(_ name: String, _ file: String) -> URL { saved.appendingPathComponent(name).appendingPathComponent(file + ".json") }
    package func read(_ file: String, of name: String) -> [String: String] {
        (try? Data(contentsOf: record(name, file))).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    }
    package func write(_ values: [String: String], _ file: String, of name: String) throws {
        let url = record(name, file)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(values).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

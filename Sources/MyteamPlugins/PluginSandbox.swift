import Foundation
import MyteamCore

/// macOS holds a package's process to the permissions the user gave it. Children inherit the limits.
/// This limits honest mistakes and ordinary overreach; it is no reason to install code from a stranger.
package enum PluginSandbox {
    package static let program = "/usr/bin/sandbox-exec"

    /// The real program behind a command. `/usr/bin/python3` is a launcher that needs a shell, so look for the tool it starts.
    package static func find(_ name: String, in package: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL? {
        // A program named by its full path is shown in the review. Anything else with a slash is in the package.
        if name.hasPrefix("/"), !name.hasPrefix(package.path + "/") {
            return FileManager.default.isExecutableFile(atPath: name) ? URL(fileURLWithPath: name).resolvingSymlinksInPath() : nil
        }
        if name.contains("/") {
            let inside = name.hasPrefix("/") ? String(name.dropFirst(package.path.count + 1)) : name
            return (try? PluginPackage.file(inside, in: package))?.resolvingSymlinksInPath()
        }
        let developer = ["/Library/Developer/CommandLineTools/usr/bin", "/Applications/Xcode.app/Contents/Developer/usr/bin"]
        let folders = [home.path + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"] + developer + ["/usr/bin", "/bin"]
        for folder in folders {
            let file = folder + "/" + name
            guard FileManager.default.isExecutableFile(atPath: file) else { continue }
            if folder == "/usr/bin", ["python3", "pip3", "git", "make", "clang", "swift"].contains(name) { continue }
            return URL(fileURLWithPath: file).resolvingSymlinksInPath()
        }
        return nil
    }

    /// The folder an interpreter needs beside itself: libraries, and the second program Python starts.
    static func support(_ tool: URL, home: URL) -> String? {
        for root in ["/Library/Developer/CommandLineTools", "/Applications/Xcode.app/Contents/Developer"] where tool.path.hasPrefix(root + "/") { return root }
        let prefix = tool.deletingLastPathComponent().deletingLastPathComponent().path
        if ["/", "/usr", "/usr/local", "/opt/homebrew"].contains(prefix) { return nil }
        // ~/.local/bin/tool would open all of ~/.local; a version of its own two levels down does not.
        if prefix == home.path || home.path.hasPrefix(prefix + "/") { return nil }
        if prefix.hasPrefix(home.path + "/") { return prefix.dropFirst(home.path.count + 1).split(separator: "/").count >= 2 ? prefix : nil }
        return prefix
    }

    package static func profile(package: URL, data: URL, tool: URL, permissions: [PluginPackage.Permission],
                                chosen: [URL] = [], home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        func real(_ url: URL) -> String { quote(realPath(url)) }
        let house = realPath(home)
        let hidden = "(regex #\"^" + NSRegularExpression.escapedPattern(for: house).replacingOccurrences(of: "\"", with: "") + "/(\\.|Library(/|$))\")"
        let has = Set(permissions)
        var rules = ["(version 1)", "(allow default)", "(deny signal (target others))",
                     // Whatever these start runs outside the sandbox, so no permission includes them.
                     "(deny lsopen)", "(deny appleevent-send)", "(deny job-creation)",
                     "(deny mach-lookup (global-name \"com.apple.coreservices.appleevents\"))",
                     "(deny file-write*)", "(allow file-write* (literal \"/dev/null\") (literal \"/dev/dtracehelper\") (literal \"/dev/tty\"))",
                     "(deny file-read* (subpath \(quote(house))) (subpath \"/Volumes\") (subpath \"/private/tmp\") (subpath \"/private/var/folders\"))",
                     // Passwords and keys are never part of a permission.
                     "(deny mach-lookup (global-name \"com.apple.SecurityServer\") (global-name \"com.apple.securityd.xpc\"))"]
        if has.contains(.files) {
            // Ordinary files only: no dot files, no Library (Myteam's own records are there).
            rules += ["(allow file-read* file-write* (subpath \(quote(house))) (subpath \"/Volumes\"))",
                      "(deny file-read* file-write* \(hidden))"]
        }
        // Files and folders the user picked in the plugin's settings.
        rules += chosen.map { "(allow file-read* file-write* (subpath \(real($0))))" }
        rules.append("(allow file-read-metadata)")
        // Local sockets reach other programs (ssh-agent, Docker), not the network. Name lookup is the exception.
        rules += has.contains(.network)
            ? ["(deny network-outbound (remote unix-socket))", "(allow network-outbound (literal \"/private/var/run/mDNSResponder\"))"]
            : ["(deny network*)"]
        if !has.contains(.screen), !has.contains(.input) {
            rules.append("(deny mach-lookup (global-name \"com.apple.windowserver.active\") (global-name \"com.apple.windowserver\") (global-name \"com.apple.replayd\") (global-name \"com.apple.pasteboard.1\"))")
        }
        let support = support(tool, home: home).map { "(subpath \(quote($0)))" } ?? ""
        rules.append("(allow file-read* (subpath \(real(package))) (subpath \(real(data))) (literal \(real(tool))) \(support))")
        rules.append("(allow file-write* (subpath \(real(data))))")
        if !has.contains(.commands) {
            rules += ["(deny process-exec*)",
                      "(allow process-exec* (literal \(real(tool))) \(support))"]
        }
        return rules.joined(separator: "\n")
    }

    /// A picked folder must not open what no permission includes: Library, dot folders, or everything at once.
    package static func allows(_ path: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        let real = realPath(URL(fileURLWithPath: path)), house = realPath(home)
        if real == "/" || house == real || house.hasPrefix(real + "/") { return false }
        if real.hasPrefix(house + "/") {
            let first = real.dropFirst(house.count + 1).split(separator: "/").first ?? ""
            return !first.hasPrefix(".") && first.lowercased() != "library"
        }
        return real.hasPrefix("/Volumes/") || real.hasPrefix("/Users/Shared/")
    }

    static func realPath(_ url: URL) -> String {
        guard let found = realpath(url.path, nil) else { return url.path }
        defer { free(found) }
        return String(cString: found)
    }
    static func quote(_ path: String) -> String {
        "\"" + path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}

import Foundation

/// Cursor keeps a chat in Ask mode for good once one turn ran there with `--mode ask`,
/// and `--mode` has no way back to Agent. So a read-only turn reads a copy of the chat,
/// and a writing turn only resumes a chat that Myteam last ran in Agent mode.
package enum CursorChats {
    static let key = "myteam.cursor.agentChats"
    /// Where cursor-agent keeps its chats, one folder per project hash. Tests point both elsewhere.
    @TaskLocal package static var root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cursor/chats")
    @TaskLocal package static var suite: String?
    static var store: UserDefaults { suite.flatMap(UserDefaults.init(suiteName:)) ?? .standard }

    package static func isAgent(_ id: UUID) -> Bool {
        (store.stringArray(forKey: key) ?? []).contains(id.uuidString.lowercased())
    }

    package static func markAgent(_ id: UUID) {
        let defaults = store
        let value = id.uuidString.lowercased()
        var list = (defaults.stringArray(forKey: key) ?? []).filter { $0 != value }
        list.append(value)
        defaults.set(Array(list.suffix(500)), forKey: key)
    }

    /// A throwaway copy of the chat: same memory, its own ID. Removed after the turn.
    package struct Copy: Sendable {
        package let id: UUID
        let folder: URL
        package func remove() { try? FileManager.default.removeItem(at: folder) }
    }

    package static func copy(_ id: UUID, root: URL = root) -> Copy? {
        let fm = FileManager.default
        let name = id.uuidString.lowercased()
        guard let projects = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil),
              let source = projects.lazy.map({ $0.appendingPathComponent(name) }).first(where: { fm.fileExists(atPath: $0.path) }) else { return nil }
        let copy = UUID()
        let target = source.deletingLastPathComponent().appendingPathComponent(copy.uuidString.lowercased())
        do { try fm.copyItem(at: source, to: target) } catch { return nil }
        return Copy(id: copy, folder: target)
    }
}

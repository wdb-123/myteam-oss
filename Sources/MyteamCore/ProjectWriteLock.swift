import CryptoKit
import Darwin
import Foundation

/// An advisory lock shared by Myteam processes that write to the same project.
///
/// The lock lives in Application Support rather than the project directory, so it
/// never becomes an untracked project file. It is held for the complete lifetime
/// of one workspace-write CLI invocation and is released automatically if Myteam
/// exits.
public final class ProjectWriteLock: @unchecked Sendable {
    private let descriptor: Int32
    private var released = false

    private init(descriptor: Int32) {
        self.descriptor = descriptor
    }

    public static func acquire(directory: String, timeout: Duration = .seconds(5), root: URL? = nil) async throws -> ProjectWriteLock {
        let key = Data(SHA256.hash(data: Data(directory.utf8))).map { String(format: "%02x", $0) }.joined()
        let base = root ?? URL.applicationSupportDirectory
        let folder = base.appendingPathComponent("Myteam/Locks", isDirectory: true)
        let lockFolder: URL
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            lockFolder = folder
        } catch where root == nil {
            let fallback = FileManager.default.temporaryDirectory.appendingPathComponent("Myteam/Locks", isDirectory: true)
            try FileManager.default.createDirectory(at: fallback, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            lockFolder = fallback
        }
        let path = lockFolder.appendingPathComponent("project-\(key).lock")
        let fd = open(path.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw ClientError("无法建立项目写入锁。") }

        let deadline = ContinuousClock.now.advanced(by: timeout)
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            if Task.isCancelled {
                close(fd)
                throw CancellationError()
            }
            if ContinuousClock.now >= deadline {
                close(fd)
                throw ClientError("项目正在被另一位成员写入，请稍后再试。")
            }
            try await Task.sleep(for: .milliseconds(100))
        }

        return ProjectWriteLock(descriptor: fd)
    }

    public func release() {
        guard !released else { return }
        released = true
        _ = flock(descriptor, LOCK_UN)
        close(descriptor)
    }

    deinit { release() }
}

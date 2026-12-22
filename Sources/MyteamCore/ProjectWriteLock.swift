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

    /// Waits in line until the current writer finishes, up to `timeout`.
    ///
    /// Members dispatched from one message start together, so a short wait would turn
    /// every second writer into a failure. `owner` names this writer to whoever queues
    /// behind it; `waiting` is told once who holds the lock when this call has to queue.
    public static func acquire(directory: String, owner: String = "", timeout: Duration = .seconds(1_800), root: URL? = nil,
                               waiting: (@Sendable (String?) -> Void)? = nil) async throws -> ProjectWriteLock {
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

        let started = ContinuousClock.now
        let deadline = started.advanced(by: timeout)
        var announced = false
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            if Task.isCancelled {
                close(fd)
                throw CancellationError()
            }
            if !announced {
                announced = true
                waiting?(holder(fd))
            }
            if ContinuousClock.now >= deadline {
                let name = holder(fd)
                close(fd)
                throw ClientError(busyMessage(holder: name, waited: ContinuousClock.now - started))
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        // Record who writes now, so a member queued behind can say whom it waits for.
        _ = ftruncate(fd, 0)
        let label = Data(owner.utf8.prefix(200))
        _ = label.withUnsafeBytes { pwrite(fd, $0.baseAddress, label.count, 0) }

        return ProjectWriteLock(descriptor: fd)
    }

    private static func holder(_ fd: Int32) -> String? {
        var buffer = [UInt8](repeating: 0, count: 256)
        let count = pread(fd, &buffer, buffer.count, 0)
        guard count > 0 else { return nil }
        let name = String(decoding: buffer[..<count], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    package static func busyMessage(holder: String?, waited: Duration) -> String {
        let minutes = max(1, Int(waited.components.seconds / 60))
        let who = holder.map { "「\($0)」" } ?? "另一位成员（可能是另一个 Myteam 窗口）"
        return "\(who)正在写入这个项目，已排队等了约 \(minutes) 分钟仍未结束，所以这次没有执行。" +
            "可以等它完成后点重试；不需要改文件的事，可以把这位员工改为只读，或给两人分配不同的项目目录。"
    }

    public func release() {
        guard !released else { return }
        released = true
        _ = flock(descriptor, LOCK_UN)
        close(descriptor)
    }

    deinit { release() }
}

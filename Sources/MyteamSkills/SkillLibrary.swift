import Observation
import Foundation
import MyteamCore

@MainActor @Observable
package final class SkillLibrary {
    private let builtin: [Capability]
    package private(set) var capabilityError: String?
    package var importing: CapabilityRequest?
    package var showCapabilities = false

    package init(folder: URL) {
        do { builtin = try Capability.load(from: folder) }
        catch { builtin = []; capabilityError = error.localizedDescription }
    }

    package func install(in archive: inout Archive) {
        archive.projects.capabilities = archive.shelf?.over(builtin) ?? builtin
    }

    package func recordCapabilityError(_ error: Error) { capabilityError = error.localizedDescription }
    package func isBuiltin(_ module: String) -> Bool { builtin.contains { $0.id == module } }

    /// Reading the file only prepares a preview. Adoption requires explicit approval.
    package func preview(_ url: URL, team: Workspace) throws {
        guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 20_000 else { throw ClientError("文件太大，不是能力文件。") }
        let request = try CapabilityRequest.reading(try String(contentsOf: url, encoding: .utf8))
        try team.check(request)
        importing = request
    }

    package enum Action {
        case approve(Decision)
        case adopt(CapabilityRequest)
        case use(Int?, module: String)
    }

    package func apply(_ action: Action, to archive: inout Archive) throws {
        switch action {
        case let .approve(decision): try archive.approve(decision, among: builtin)
        case let .adopt(request): try archive.adopt(request, among: builtin)
        case let .use(number, module): try archive.use(number, of: module, among: builtin)
        }
    }
}

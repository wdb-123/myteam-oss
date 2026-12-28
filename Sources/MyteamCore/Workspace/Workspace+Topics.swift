import Foundation

extension Workspace {
    mutating func remember(_ artifact: Artifact) {
        guard live, let directory = roles[artifact.role]?.directory else { return }
        let header = artifact.body.prefix(4096)
        guard let marker = header.range(of:"\n\n任务："),
              header[..<marker.lowerBound].hasSuffix(" · " + directory) else { return }
        let rest = header[marker.upperBound...]
        let instruction = rest[..<(rest.range(of:"\n\n")?.lowerBound ?? rest.endIndex)]
        remember(artifact.role, topics: SecretaryRouter.terms(String(instruction.prefix(512))))
    }

    mutating func remember(_ role: Role, topics: Set<String>) {
        guard !topics.isEmpty else { return }
        completed[role,default:[]].append(topics)
        if completed[role]!.count > 40 { completed[role]!.removeFirst() }
    }

    mutating func restoreTopics(for filter: Role? = nil) {
        guard live else { return }
        for item in artifacts where filter == nil || item.role == filter { remember(item) }
        var known = Set(artifacts.map(\.id))
        for event in events {
            guard case .report(let role, _, let file) = event.kind,
                  filter == nil || role == filter else { continue }
            if let routing = event.routing {
                if roles[role]?.directory == routing.directory { remember(role, topics: routing.topics) }
            } else if let file, file.role == role, file.isLegacyRunReport, known.insert(file.id).inserted {
                remember(file)
            }
        }
    }

    mutating func refreshTopics(for role: Role) {
        completed[role] = nil
        restoreTopics(for: role)
    }
}

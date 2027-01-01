import MyteamSkills
import Foundation
import MyteamCore

extension AppStore {
    /// Same modules for every tool and every project.
    static var capabilityFolder: URL { Portrait.resources.bundleURL.appendingPathComponent("Capabilities", isDirectory: true) }
    static var pluginFolder: URL { Portrait.resources.bundleURL.appendingPathComponent("Plugins", isDirectory: true) }
    var capabilityError: String? { skills.capabilityError }
    var importing: CapabilityRequest? {
        get { skills.importing }
        set { skills.importing = newValue }
    }
    var showCapabilities: Bool {
        get { skills.showCapabilities }
        set { skills.showCapabilities = newValue }
    }

    var keyedSources: Set<CollectRequest.Source> { sources.keyedSources }
    var collecting: Set<UUID> { sources.collecting }
    var publicFetch: PublicSearch.Fetch {
        get { sources.publicFetch }
        set { sources.publicFetch = newValue }
    }

    func recordCapabilityError(_ error: Error) { skills.recordCapabilityError(error) }
    func isBuiltin(_ module: String) -> Bool { skills.isBuiltin(module) }

    private func teach(_ action: SkillLibrary.Action) -> Bool {
        guard canEditTeam else { return false }
        do {
            try commit { try skills.apply(action, to: &$0) }
            return true
        } catch {
            warning = error.localizedDescription
            return false
        }
    }

    @discardableResult func approveSkill(_ decision: Decision) -> Bool { teach(.approve(decision)) }
    @discardableResult func adoptSkill(_ request: CapabilityRequest) -> Bool { teach(.adopt(request)) }
    @discardableResult func useSkill(_ number: Int?, of module: String) -> Bool { teach(.use(number, module: module)) }

    func collect(_ request: CollectRequest, for decision: Decision) {
        sources.collect(request, for: decision) { [weak self] text, hits in
            guard let self else { return }
            guard !hits.isEmpty else { warning = text; return }
            guard workspace.openDecisions.contains(where: { $0.id == decision.id }) else { return }
            answer(decision, with: text, material: hits)
        }
    }

    func pluginSkills(for task: Assignment) throws -> [Capability] {
        try pluginHost.skills(calledIn: task.instruction, among: skillPackages).map { Capability(skill: $0.name, text: $0.text) }
    }

    /// What the working methods may refer to.
    var guideFacts: [String: String] {
        let ready = Engine.allCases.filter { status[$0] == "已登录" }
        return ["来源": CollectRequest.Source.allCases.filter { !$0.needsKey || keyedSources.contains($0) }.map(\.rawValue).joined(separator: "、"),
                "成员": workspace.rosterText, "AI": (ready.isEmpty ? Engine.allCases : ready).map(\.rawValue).joined(separator: "、"),
                "头像": HireRequest.avatarNames.joined(separator: "、")]
    }
}

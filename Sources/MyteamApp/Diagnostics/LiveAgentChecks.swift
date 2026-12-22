import SwiftUI
import MyteamCore

extension LaunchMyteam {
    @MainActor static func checkRealSkill(_ database: URL, folder: String, wish: String, task: String) async -> Bool {
        let store = DemoStore(storage: database)
        for member in store.active {
            var form = store.form(for: member)
            form.directory = URL(fileURLWithPath: folder).resolvingSymlinksInPath().path
            do { try store.saveEmployee(form) } catch { print(error.localizedDescription); return true }
        }
        for engine in Engine.allCases { store.status[engine] = await engine.status() }
        func tell(_ text: String) async {
            let start = store.workspace.events.count
            store.filterGroup(nil)
            store.draft = text
            store.send()
            if let plan = store.plan { store.confirm(plan) }
            while store.running { try? await Task.sleep(for: .milliseconds(500)) }
            for event in store.workspace.events[start...] {
                switch event.kind {
                case .dispatch(let tasks): for item in tasks { print("\n→ \(item.role.title)：\(item.instruction)  [\(store.workspace.capabilities(for: item).map(\.name).joined(separator: "、"))]") }
                case .report(let role, let text, _): print("\n[\(role.title)]\n\(text)")
                case .clarify(let text): print("\n[秘书] \(text)")
                default: break
                }
            }
        }
        await tell(wish)
        guard let offer = store.workspace.openDecisions.last, CapabilityRequest(question: offer.question) != nil else { print("no draft", store.warning ?? ""); return true }
        print("\n===== 卡片\n\(offer.question)")
        guard store.approveSkill(offer) else { print("refused", store.warning ?? ""); return true }
        await tell(task)
        await store.shutdown()
        return false
    }

    @MainActor static func checkRealTeam(_ database: URL, folder: String, task: String) async -> Bool {
        let store = DemoStore(storage: database)
        guard let lead = store.active.first(where: { !store.workspace.team(of: $0).isEmpty }) else { print("no lead"); return true }
        do {
            for member in [lead] + store.workspace.team(of: lead) {
                var form = store.form(for: member)
                form.directory = URL(fileURLWithPath: folder).resolvingSymlinksInPath().path
                try store.saveEmployee(form)
            }
        } catch { print(error.localizedDescription); return true }
        for engine in Engine.allCases { store.status[engine] = await engine.status() }
        let start = store.workspace.events.count
        store.draft = "@\(lead.title) \(task)"
        store.send()
        guard store.running else { print("not sent", store.warning ?? ""); return true }
        var shown = start
        while true {
            while shown < store.workspace.events.count {
                let event = store.workspace.events[shown]
                switch event.kind {
                case .dispatch(let tasks): for item in tasks { print("\n→ \(event.by == nil ? "用户" : "负责人") 派给 \(item.role.title)：\(item.instruction)") }
                case .report(let role, let text, _): print("\n[\(role.title)]\n\(text)")
                default: break
                }
                shown += 1
            }
            if !store.running { break }
            try? await Task.sleep(for: .milliseconds(500))
        }
        await store.shutdown()
        return false
    }
}

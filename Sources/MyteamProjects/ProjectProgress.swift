import Foundation
import MyteamCore

extension Archive {
    /// Approval registers the product once. The same candidate also records
    /// newly ready steps, before the application starts any process.
    package mutating func decideProject(_ id: UUID, change: (inout Initiative) -> Void) -> [Run]? {
        guard live, let index = business?.initiatives?.firstIndex(where: { $0.id == id }),
              var item = business?.initiatives?[index] else { return nil }
        let wasApproved = item.approved != nil
        change(&item)
        business?.initiatives?[index] = item
        if !wasApproved, item.approved != nil { business?.registerProduct(for: item) }
        return advanceProject(id) ?? []
    }

    /// nil means there was no change. An empty array may still represent
    /// queued work or an absent member and must be saved.
    package mutating func advanceProject(_ id: UUID) -> [Run]? {
        guard live, let index = business?.initiatives?.firstIndex(where: { $0.id == id }),
              var item = business?.initiatives?[index] else { return nil }
        let runs = projects.beginReadyWork(in: &item)
        guard item != business?.initiatives?[index] else { return nil }
        business?.initiatives?[index] = item
        return runs
    }

    package mutating func answerDecision(_ decision: Decision, text: String, material: [SearchHit], choice: ModelChoice?) throws -> [Run] {
        let index = business?.initiatives?.firstIndex { $0.steps.contains { $0.question == decision.id } }
        let item = index.flatMap { business?.initiatives?[$0] }
        let context = item.flatMap { project in
            project.steps.first { $0.question == decision.id }.map {
                project.background(for: $0.work) + "\n\n你正在完成的步骤：" + project.instruction(for: $0.work)
            }
        }
        let runs = try projects.answer(decision, with: text, material: material, context: context, choice: choice)
        if let index, let run = projects.latestRun(of: decision.employeeID) {
            business?.initiatives?[index].answered(decision.id, run: run)
        }
        return runs
    }
}

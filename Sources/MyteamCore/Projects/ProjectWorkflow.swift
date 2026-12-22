import Foundation

/// Business rules shared by chat, the project panel and product discovery.
/// Changes are applied to the caller's draft Business before validation and save.
extension Business {
    package mutating func addInitiative(_ item: Initiative, fileID: UUID?) throws {
        guard !(initiatives ?? []).contains(where: {
            ($0.stage != .dropped && $0.goal == item.goal) ||
            (item.sourceRun != nil && $0.sourceRun == item.sourceRun)
        }) else { throw ClientError("该项目已存在，请从项目列表查看。") }
        let titleKey = ProductFinding.key(item.title)
        if let index = projectFiles?.firstIndex(where: { file in
            fileID.map { $0 == file.id } ?? (ProductFinding.key(file.name) == titleKey)
        }) {
            guard projectFiles?[index].initiative == nil else { throw ClientError("该产品已关联团队项目。") }
            projectFiles?[index].initiative = item.id
        }
        initiatives = [item] + (initiatives ?? [])
    }

    package mutating func removeInitiative(_ id: UUID) {
        initiatives?.removeAll { $0.id == id }
        if let index = projectFiles?.firstIndex(where: { $0.initiative == id }) {
            projectFiles?[index].initiative = nil
        }
    }

    private func occupied(_ directory: String, excluding id: UUID) -> Bool {
        initiatives?.contains {
            $0.id != id && $0.stage == .running && $0.trial?.directory == directory && !$0.canRepeat
        } == true
    }

    package func trialGrant(for id: UUID, directory: String, objective: String, team: Workspace) throws -> ProjectTrial {
        guard let item = initiatives?.first(where: { $0.id == id }),
              (item.canRepeat && (item.trial == nil || item.canComplete)) || item.stage == .deciding else {
            throw ClientError("请先完成本轮验收，缺少材料时仅提交新增证据。")
        }
        guard item.stage != .deciding || item.strategy.allowsBuild else { throw ClientError("先补充需求与商业依据，暂不启动开发。") }
        let grant = try team.trial(for: item, directory: directory, objective: objective)
        guard !occupied(directory, excluding: id) else { throw ClientError("另一个项目正在这个目录中执行。") }
        return grant
    }

    package mutating func reviewEvidence(_ item: Initiative, note: String, team: Workspace) throws {
        guard let trial = item.trial, let review = item.reviewID,
              let owner = team.projectMember(for: .acceptance, in: item),
              owner.id == item.ownerID, team.roles[owner]?.directory == trial.workspace,
              !occupied(trial.directory, excluding: item.id) else {
            throw ClientError("请检查验收人在岗状态和项目目录是否空闲。")
        }
        try trial.validate()
        guard let i = initiatives?.firstIndex(where: { $0.id == item.id }),
              initiatives?[i].reviewID == review, initiatives?[i].requestReview(note) == true else {
            throw ClientError("请提供与上次不同的新增证据，并确认本轮尚待核验。")
        }
    }

    package mutating func approvePhase(_ plan: PhasePlan, urgentOnly: Bool, team: Workspace) throws {
        guard let i = initiatives?.firstIndex(where: { $0.id == plan.project }),
              let item = initiatives?[i], !occupied(plan.directory, excluding: plan.project) else {
            throw ClientError("项目不可用或目录正在执行其他任务。")
        }
        let next = try team.approvedPhase(plan, in: item, urgentOnly: urgentOnly)
        initiatives?[i] = next
    }
}

extension Workspace {
    /// Advance only the affected initiative. The caller persists the queue
    /// and project together before launching any returned runs.
    package mutating func beginReadyWork(in item: inout Initiative) -> [Run] {
        var runs: [Run] = []
        while case let ready = item.ready(), !ready.isEmpty {
            for work in ready {
                if let member = projectMember(for: work, in: item) {
                    runs += begin(work, of: &item, with: member)
                } else {
                    item.absent(work)
                }
            }
        }
        return runs
    }
}

extension Archive {
    /// Reconcile interrupted work on launch, withdrawal and execution failure.
    package mutating func refreshInitiatives() {
        guard var items = business?.initiatives else { return }
        projects.refresh(&items)
        if items != business?.initiatives { business?.initiatives = items }
    }
}

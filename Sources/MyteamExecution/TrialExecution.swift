import Foundation
import MyteamCore

extension MemberExecution {
    /// Use the real dispatch relation, never a path or an employee name in a generated answer.
    func trialContext(_ run: Run) throws -> (Initiative, ProjectTrial, Initiative.Work, Bool)? {
        let dispatch = workspace.events.last { $0.runs?.contains(run.id) == true }
        for item in projects {
            guard let trial = item.trial else { continue }
            if let step = item.steps.first(where: { $0.run == run.id }) {
                guard item.stage == .running, step.status == .running, step.member == run.assignment.role.id else {
                    throw ClientError("项目已停止。")
                }
                return (item, trial, step.work, false)
            }
            guard let build = item.steps.first(where: { $0.work == .build }) else { continue }
            if let parent = dispatch?.parent, build.run == parent, dispatch?.by == trial.lead {
                guard item.stage == .running, build.status == .running,
                      workspace.lead(of: run.assignment.role)?.id == trial.lead else {
                    throw ClientError("原研发派单已失效。")
                }
                return (item, trial, .build, true)
            }
        }
        return nil
    }

    /// Scoped work starts a fresh CLI session and never changes the member's regular
    /// directory, thread, memory cursor or write grant.
    func executeTrial(_ run: Run, item: Initiative, trial: ProjectTrial, work: Initiative.Work,
                              delegated: Bool, engine: Engine, tool: URL) async throws -> AgentAnswer {
        let task = run.assignment
        let role = task.role
        guard let root = workspace.roles[role]?.directory, task.web != true, task.references?.isEmpty != false else {
            throw ClientError("离线协作仅允许本项目资料。")
        }
        let context = try ProjectContext(trial: trial)
        let access = try trial.access(member: role.id, engine: engine, workspace: root, work: work, delegated: delegated)
        if engine == .cursor && !host.isTrusted(context.directory) { throw ClientError("该子目录尚未授权给 Cursor。") }
        let client = AgentClient(engine: engine, executable: tool, trusted: host.isTrusted(context.directory))
        let team = work == .build && !delegated ? workspace.hands(of: role).filter {
            $0 != workspace.projectMember(for: .operations, in: item) && workspace.roles[$0]?.directory == root
        } : []
        let methods = workspace.capabilities(for: task, projectWork: work, canWrite: access == .workspaceWrite)
        var multipleCalls = false
        var guide = trial.instructions + "\n" + work.riskCheck + "\n本次只使用以上目录。已批准的内部工作直接执行。工作区内已有成品时直接验证，禁止覆盖原始样本和旧输出，验证请新建临时输出目录。简明交付路径、实测命令和结果，缺口标明。"
        if work == .acceptance {
            guide += "\n" + (item.phase == nil ? ProjectTrial.verdict :
                "逐项给出结论。末行单独写【验收】通过或【验收】待核验。可修复缺陷用【返工】task编号 具体缺陷，例如【返工】task1 缺少测试。")
            guide += "\n先给阶段结论，列出本轮交付版本、试用入口、实测依据、上线风险与回退办法。验收只针对本轮目标。不得把未来升级、待取得的材料或可选优化变成派单。缺前置条件时明确缺什么、何时可复验。只对当前授权内可立即修复的缺陷使用返工。默认到此收尾，不要生成下一轮分工表。"
            if item.evidence != nil { guide += "\n本次只读复验。禁止返工，只允许通过或待核验。" }
        }
        if !team.isEmpty { guide += "\n先用 myteam-delegate 向在岗下属派发独立、可验证的工作包，每人提交实际结果。不要自己代写下属回执。" }
        let before = access == .workspaceWrite ? await FileSnapshot.capture(context.directory) : nil
        var reply = try await client.run(task.adding(guide), directory: context.directory, thread: nil, access: access,
                                         capabilities: methods, team: team, timeout: .seconds(1800), model: workspace.modelID(for: task, on: engine), progress: coordinator.watch(run, host: host))
        if !team.isEmpty, let plan = Delegation(reply: reply.text, team: team) {
            multipleCalls = true
            reply = try await manage(plan, for: run, team: team, reply: reply, engine: engine, tool: tool, context: context, access: access)
        }
        if ProjectTrial.needsReview(reply.text) {
            multipleCalls = true
            try Task.checkCancellation()
            reply = try await client.run(Assignment(role: role, instruction: guide + "\n" + ProjectTrial.resolve),
                                         directory: context.directory, thread: reply.thread, access: access,
                                         timeout: .seconds(900), model: workspace.modelID(for: task, on: engine), progress: coordinator.watch(run, host: host))
        }
        var files: [String]?
        if let before, let after = await FileSnapshot.capture(context.directory) { files = before.changes(to: after) }
        let record = SkillRun(run: run, methods: methods, engine: engine, modelID: workspace.modelID(for: task, on: engine), usage: multipleCalls ? nil : reply.usage,
                              projectID: item.id, work: work)
        return AgentAnswer(isolated: true, engine: engine, reply: reply, sync: nil, origin: nil, memory: nil, files: files, skillRun: record)
    }
}

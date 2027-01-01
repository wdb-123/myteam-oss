import AppKit
import SwiftUI
import MyteamCore

struct PhaseDecision: View {
    let store: AppStore
    let plan: PhasePlan
    @State private var problem = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("可选分工", systemImage: "person.3").scaledFont(.headline)
                Spacer()
                Text("统一验收 · " + plan.reviewerName).fontWeight(.medium)
            }
            Text(plan.recommendation).fontWeight(.medium)
            if plan.hasUpdate {
                Text("计划后有新回报。已有成果先复核，以下任务尚未由工作台派发。").foregroundStyle(alertOrange)
            }
            Divider()
            ForEach(plan.jobs.indices, id: \.self) { index in
                let job = plan.jobs[index]
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(job.priority).scaledFont(.caption.bold()).foregroundStyle(job.priority == "P0" ? alertOrange : Palette.fine)
                    Text(job.person).frame(width: 110, alignment: .leading)
                    Text(verbatim: job.task).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Text(job.writes ? "读写" : "只读").scaledFont(.caption).foregroundStyle(Palette.fine)
                }
            }
            Divider()
            Text("本轮仅限离线验证 · " + plan.directory).textSelection(.enabled)
            Text("按优先级派发，全部交回后统一验收。仅授权标记为读写的成员在此目录内修改文件，不外联、不发布。")
                .scaledFont(.callout).foregroundStyle(Palette.fine)
            if !problem.isEmpty { Text(problem).foregroundStyle(alertOrange) }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { actions }
                VStack(alignment: .leading, spacing: 8) { actions }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).card()
    }

    @ViewBuilder private var actions: some View {
        let partial = !plan.urgent.isEmpty && plan.urgent.count < plan.jobs.count
        if partial {
            Button("通过并派发 P0（\(plan.urgent.count)）") { approve(true) }.buttonStyle(SoftButton(strong: true))
        }
        Button("通过并全部派发（\(plan.jobs.count)）") { approve(false) }.buttonStyle(SoftButton(strong: !partial))
        Button("不采用") {
            guard let item = store.projects.first(where: { $0.id == plan.project }), store.projectSession.phasePlan(item) == plan else { return }
            store.projectSession.decide(plan.project) { $0.dismissPhase(plan.source) }
        }.buttonStyle(.link)
    }

    private func approve(_ urgentOnly: Bool) {
        do {
            try store.projectSession.approvePhase(plan, urgentOnly: urgentOnly)
            store.showProject(plan.project)
        } catch { problem = error.localizedDescription }
    }
}

struct StageReview: View {
    let store: AppStore
    let item: Initiative
    @State private var evidence = ""
    @State private var issue = ""
    @State private var version = ""
    @State private var target = ""
    @State private var rollback = ""
    @State private var receipt = ""

    var body: some View {
        if let review = item.reviewID {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("第 \((item.previousRounds?.count ?? 0) + 1) 轮 · " + item.reviewStatus,
                          systemImage: "flag").scaledFont(.headline)
                    Spacer()
                    if let owner = store.workspace.employees.first(where: { $0.id == item.ownerID }) {
                        Text("统一验收 · " + owner.title).foregroundStyle(Palette.fine)
                    }
                }
                if let past = item.previousRounds,
                   let i = past.lastIndex(where: { round in
                       round.contains { $0.work == .acceptance && $0.status == .done &&
                           $0.result.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines).last == "【验收】通过" }
                   }), let review = past[i].first(where: { $0.work == .acceptance }) {
                    DisclosureGroup("上次通过 · 第 \(i + 1) 轮离线验收") {
                        MarkdownReply(review.result, directory: nil).equatable()
                    }
                }
                let report = item.step(.acceptance).result
                if let line = report.split(whereSeparator: \.isNewline).first(where: {
                    !$0.hasPrefix("#") && !$0.hasPrefix("|") && !$0.hasPrefix("【验收】")
                }) {
                    Text(verbatim: String(line).replacingOccurrences(of: "**", with: ""))
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
                DisclosureGroup("查看完整验收报告") {
                    MarkdownReply(report, directory: nil).equatable()
                }
                if let trial = item.trial {
                    Button("打开交付目录") {
                        do {
                            try trial.validate()
                            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: trial.directory)
                        } catch { issue = error.localizedDescription }
                    }.buttonStyle(.link)
                }
                if !issue.isEmpty { Text(issue).foregroundStyle(alertOrange) }
                Divider()
                if let saved = item.release {
                    Text(saved.version + " · " + saved.target).fontWeight(.medium)
                    Text("上线回执 · " + saved.receipt).textSelection(.enabled)
                    Text("回退办法 · " + saved.rollback).textSelection(.enabled)
                } else if item.stage == .done {
                    Text("离线交付已结束，未登记生产上线。")
                } else if item.stage == .parked {
                    Text("本轮结论和未决项已保留。恢复评审后再决定下一步。")
                    back(review)
                } else if item.stage == .release {
                    releaseForm(review)
                } else if item.canComplete {
                    accepted(review)
                } else {
                    blocked(review)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).card()
        }
    }

    @ViewBuilder private func blocked(_ review: UUID) -> some View {
        Text("建议先收尾，保留待核验项。补齐材料后，只交给原验收人复核。")
        Text("本轮验收尚未通过，暂不进入上线评审。").foregroundStyle(Palette.fine)
        Button("收尾本阶段") {
            store.projectSession.decide(item.id) { $0.parkRound(review) }
        }.buttonStyle(SoftButton(strong: true))
        DisclosureGroup("已有新证据，申请复验") {
            VStack(alignment: .leading, spacing: 8) {
                TextField("新增证据、项目内文件路径和变化说明", text: $evidence, axis: .vertical).lineLimit(2...5)
                Button("只交给验收人复核") {
                    do { try store.projectSession.reviewEvidence(item, note: evidence) }
                    catch { issue = error.localizedDescription }
                }.buttonStyle(SoftButton()).disabled(evidence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    @ViewBuilder private func accepted(_ review: UUID) -> some View {
        if item.remainingPhase != nil {
            Text("本轮离线验收通过。还有未决定的分工，先收尾或展开查看。")
        } else {
            Text("本轮已交付。可结束离线项目，或单独评审上线条件。")
            HStack {
                Button("完成离线项目") {
                    store.projectSession.decide(item.id) { if $0.reviewID == review { $0.complete() } }
                }.buttonStyle(SoftButton(strong: true))
                if item.ownerID != nil && item.step(.acceptance).member == item.ownerID {
                    Button("进入上线评审") {
                        store.projectSession.decide(item.id) { $0.enterReleaseReview(review) }
                    }.buttonStyle(SoftButton()).disabled(!item.materialsApproved)
                        .help("先完成本轮产品与宣发审核")
                }
            }
        }
        Button("收尾本阶段") { store.projectSession.decide(item.id) { $0.parkRound(review) } }.buttonStyle(.link)
        if let plan = store.projectSession.phasePlan(item) {
            DisclosureGroup("后续建议 · \(plan.jobs.count) 项未派发") {
                PhaseDecision(store: store, plan: plan).id(plan.source)
            }
        }
    }

    private func back(_ review: UUID) -> some View {
        Button("返回阶段评审") { store.projectSession.decide(item.id) { $0.resumeReview(review) } }.buttonStyle(.link)
    }

    @ViewBuilder private func releaseForm(_ review: UUID) -> some View {
        if !item.materialsApproved {
            Text("请返回阶段评审，补齐本轮材料并确认。").foregroundStyle(alertOrange)
        }
        Text("尚未上线。请核对发布授权、目标环境和回退方案。实际部署并验证后再登记回执。")
        TextField("发布版本或构建号", text: $version)
        TextField("实际部署环境及访问入口", text: $target)
        TextField("回退版本和恢复办法", text: $rollback)
        TextField("上线回执及部署后验证结果", text: $receipt, axis: .vertical).lineLimit(2...5)
        HStack {
            Button("登记已验证的上线回执") {
                store.projectSession.decide(item.id) { $0.recordRelease(review, version: version, target: target, rollback: rollback, receipt: receipt) }
            }.buttonStyle(SoftButton(strong: true))
                .disabled(!item.materialsApproved || [version,target,rollback,receipt].contains { !(1...1000).contains($0.trimmingCharacters(in: .whitespacesAndNewlines).count) })
            back(review)
        }
        Text("这里只记录外部部署结果，不会执行部署或更改销售状态。").scaledFont(.caption).foregroundStyle(Palette.fine)
    }
}

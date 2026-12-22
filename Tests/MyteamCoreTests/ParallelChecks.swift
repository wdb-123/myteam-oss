import Foundation
import MyteamCore

@MainActor func checkParallelWork() throws {
    expect(ParallelWorkConfiguration.normalized(nil) == 4, "parallel work defaults to four")
    expect(ParallelWorkConfiguration.normalized(3) == 3 && ParallelWorkConfiguration.normalized(0) == 4 && ParallelWorkConfiguration.normalized(9) == 4,
           "parallel work configuration stays within its allowed range")

    let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path
    var team = Workspace(live: true)
    func add(_ name: String, _ job: String, _ words: String) throws {
        var form = EmployeeForm()
        (form.name, form.job, form.words, form.directory) = (name, job, words, folder)
        _ = try team.upsert(form)
    }
    try add("研发负责人", "负责技术评估", "研发，技术")
    try add("采购负责人", "负责供应商询价", "采购，供应商，询价")
    try add("财务负责人", "负责成本核算", "财务，成本")
    try add("市场负责人", "负责推广计划", "市场，推广")
    let text = "研发评估技术方案，采购询价供应商，财务核算成本，市场制定推广计划"
    guard case .dispatch(let assignments) = team.plan(text) else { fatalError("four-member task did not dispatch: \(team.plan(text)) roster=\(team.employees.map(\.title))") }
    let started = team.submit(text)
    expect(assignments.count == 4 && started.count == 4, "four-member task fan-out starts four assignments")
    expect(started.allSatisfy { $0.assignment.context?.contains("这是一组协作任务") == true }, "four-member task carries collaboration context")
    print("PASS: four-member parallel work")
}

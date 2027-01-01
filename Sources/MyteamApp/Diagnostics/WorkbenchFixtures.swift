import MyteamDevices
import MyteamFixtures
import MyteamOperations
import Foundation
import MyteamCore

extension AppStore {
    /// Rendering and benchmark callers build synthetic scenarios in memory.
    /// The device preview has a separate path for a disposable database.
    private func fixture<T>(_ change: (inout Archive) throws -> T) -> T {
        precondition(!hasStorage && !locked, "Preview data requires an in-memory store")
        do { return try commit(change) }
        catch { preconditionFailure("Invalid preview fixture: \(error)") }
    }

    /// Only for picture checks on a copy.
    func snapshotDevices(_ folder: URL) {
        guard let devicePreview else { preconditionFailure("Device preview requires a test database") }
        devicePreview.populate(devices, in: folder)
    }

    func snapshotOperations(summary: String) {
        precondition(!hasStorage)
        switchMode(true)
        fixture { state in
            let sample = try DemoFixtures.operations(summary: summary, in: &state.projects)
            try state.saveMonth(sample.month, key: Self.period())
            state.business = sample.book
            state.customers = sample.customers
        }
        fileRole = active.first ?? fileRole
    }

    func snapshotDispatch() {
        precondition(!hasStorage)
        switchMode(true)
        fixture { try DemoFixtures.dispatch(in: &$0.projects) }
        fileRole = active.first ?? fileRole
    }

    func snapshotAgenda(history: Bool = false) {
        precondition(!hasStorage)
        switchMode(true)
        let owner = fixture { try DemoFixtures.agenda(in: &$0.projects, history: history) }
        fileRole = owner
        if history { filterGroup(owner) }
        for focus in brief.focuses { skip(focus) }
        for proposal in proposals { decline(proposal) }
    }

    func snapshotQuestion(buried: Bool) {
        guard let owner = active.first else { return }
        fixture { DemoFixtures.question(in: &$0.projects, owner: owner, newer: buried ? 20 : 0) }
    }

    func snapshotRoutine() {
        let item = DemoFixtures.routine(owner: active.first)
        fixture { try $0.updateBusiness { $0.routines = [item]; $0.remind(item) } }
    }

    func snapshotTodos() {
        fixture { try $0.updateBusiness { $0.todos = DemoFixtures.todos() } }
    }

    func snapshotProject(running: Bool) {
        let squads = fixture { state in
            let sample = try DemoFixtures.project(running: running, in: &state.projects)
            try state.updateBusiness { $0.initiatives = [sample.project] }
            for lead in sample.leads { try state.saveCustomer(lead) }
            return sample.squads
        }
        runCoordinator.squads.merge(squads) { _, new in new }
    }

    func snapshotHire() { fixture { DemoFixtures.hire(in: &$0.projects) } }

    func snapshotExample() {
        if let report = fixture({ DemoFixtures.example(example, in: &$0.demo) }) {
            show(report)
            precondition(selectedFile?.id == report.id && fileRole == .pi, "Report link must select the correct preview")
            precondition(workspace.roles[.xdec]?.current != nil, "Opening a report must not stop another role")
            selectFiles(.xdec)
            fileID = "regression"
        }
    }
}

@MainActor struct DevicePreview {
    private let database: TeamDatabase

    init(database: TeamDatabase) {
        self.database = database
    }

    func populate(_ devices: DeviceStore, in folder: URL) {
        let source = Credential.Source(talk: nil, title: "示例会话", date: Date(timeIntervalSince1970: 1_796_000_000))
        let hosts = KnownHost.read("Host 训练机-5090\nHostName 10.0.0.2\nUser ops\nIdentityFile ~/.ssh/id_sample\nHost a100-1\nHostName 10.0.0.3\nPort 2222\nUser root\nHost 工控机-右臂\nHostName 10.0.0.8\nUser robot\nHost 数据盘\nHostName 10.0.0.12\nUser data\n")
        try! devices.example(database, project: folder, hosts: hosts, findings: [
            Finding(.key, "sample", host: "~/.ssh/id_sample", source: source), Finding(.password, "sample-Pw1!", host: "10.0.0.2", port: "22", user: "ops", source: source),
            Finding(.password, "123456", host: "10.0.0.3", port: "2222", user: "root", source: source), Finding(.password, "123456", host: "10.0.0.8", user: "robot", source: source),
            Finding(.token, "sk-sample-0123456789abcdef", source: source)])
        let card = devices.cards.first { $0.name == "训练机-5090" }!
        devices.save(card, [("用途", "左右臂模型训练"), ("状态", "在用"), ("配置", "2 × 5090，内存 256 GB")])
    }
}

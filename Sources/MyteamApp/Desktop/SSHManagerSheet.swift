import SwiftUI
import MyteamCore

struct SSHManagerSheet: View {
    let projects: [String]
    @Environment(\.dismiss) private var dismiss
    private let standalone = StandaloneCage.shared
    @State private var shareMac = MacSSH.shared
    @State private var hosts: [ProjectSSH] = []
    @State private var draft = ProjectSSH()
    @State private var editing = false
    @State private var notice = ""
    @State private var busy = false
    @State private var port = ""
    @State private var removing: ProjectSSH?
    @State private var monitoring: ProjectSSH?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(editing ? "授权项目使用 SSH" : "SSH 主机", systemImage: "terminal").scaledFont(.title3.bold())
                Spacer()
                if !editing {
                    Button("添加主机…") {
                        draft = ProjectSSH()
                        draft.project = projects.first ?? ""
                        port = ""
                        editing = true
                        notice = ""
                    }.disabled(busy || projects.isEmpty)
                }
                Button(editing ? "取消" : "关闭") {
                    if editing { editing = false; notice = "" } else { dismiss() }
                }.keyboardShortcut(.cancelAction)
            }
            if !editing {
                Toggle("全员共用 Mac SSH（含秘书和新项目）", isOn: Binding(get: { shareMac }, set: { enabled in
                    do {
                        try MacSSH.setShared(enabled)
                        shareMac = MacSSH.shared
                        notice = shareMac ? "新任务可直接使用 Mac SSH。" : "已关闭共用，已启动的远端任务继续运行。"
                    } catch { notice = error.localizedDescription }
                }))
                Text(shareMac ? "新任务自动接入，切换工具无需重新授权。即使本机项目只读，员工也能按远端账号的权限读写和执行命令，包括工程外的文件。下方配置仅用于固定工程，移除配置不会阻止直接连接。" :
                     "Codex、Claude · Cage 和 Cursor 可通过 Myteam 连接下方配置的项目主机。")
                    .scaledFont(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Toggle("自动接入独立 Cage Claude", isOn: Binding(get: { standalone.enabled }, set: { standalone.setEnabled($0) }))
                Text(standalone.enabled ? standalone.status : "为 Cage 当前和后续账号接入共享项目记忆。开启全员 Mac SSH 后，独立窗口也可执行远程命令。")
                    .scaledFont(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            if editing {
                Form {
                    Picker("员工所在项目", selection: $draft.project) {
                        ForEach(projects, id: \.self) { Text($0).tag($0) }
                    }
                    TextField("名称", text: $draft.name, prompt: Text("例如 研发工作站"))
                    TextField("SSH 地址", text: $draft.endpoint, prompt: Text("user@host 或 user@host:22"))
                    TextField("预期主机名", text: $draft.expectedHost, prompt: Text("目标执行 hostname 的结果"))
                    TextField("跳板机别名", text: $draft.jump, prompt: Text("可选，来自 Mac 的 ~/.ssh/config"))
                    TextField("远端工程", text: $draft.folder, prompt: Text("可选，绝对路径"))
                    Picker("工程权限", selection: Binding(get: {
                        draft.terminalEnabled ? 3 : draft.directMode ? 2 : draft.projectMode ? 1 : 0
                    }, set: { value in
                        draft.developmentProject = value > 0 ? true : nil
                        draft.directWrite = value >= 2 ? true : nil
                        draft.shellAccess = value == 3 ? true : nil
                        if value > 0 { draft.developmentFile = nil }
                    })) {
                        Text("检查连接 / 单文件副本").tag(0)
                        Text("工程副本").tag(1)
                        Text("真实工程读写").tag(2)
                        Text("真实工程读写 + SSH 终端").tag(3)
                    }
                    if draft.projectMode {
                        Text(draft.terminalEnabled ? "直接修改真实文件，命令按 SSH 账号权限执行，也可访问工程目录之外的内容。" :
                             draft.directMode ? "直接修改远端 Git 工作树，保留旧副本供对照。" :
                             "在独立副本中修改 Python 和 C++ 源码，原工程保持不变。")
                            .scaledFont(.caption).fixedSize(horizontal: false, vertical: true)
                    } else {
                        TextField("单文件授权", text: Binding(get: { draft.developmentFile ?? "" },
                            set: { draft.developmentFile = $0.isEmpty ? nil : $0 }), prompt: Text("选填 Python 相对路径，留空仅检查"))
                    }
                    TextField("检查 TCP 端口", text: $port, prompt: Text("可选，1–65535"))
                }
                Text(shareMac ? "项目配置只固定工程和检查项，不限制共用 Mac SSH 的访问。" : "请先在 Mac 终端核对主机指纹并配置密钥登录。移除后可停止后续访问。").scaledFont(.callout)
                HStack {
                    Spacer()
                    Button("保存并授权") { authorize() }.buttonStyle(.borderedProminent)
                }
            } else if hosts.isEmpty {
                Text(shareMac ? "直接告诉员工主机别名或地址即可。" : projects.isEmpty ? "请先为员工绑定项目目录。" : "还没有授权主机。添加后，可请员工核对远程工程。")
                    .frame(maxWidth: .infinity, minHeight: 100)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(hosts) { host in
                            entry(host)
                            Divider()
                        }
                    }
                }.frame(height: 265)
            }
            if !notice.isEmpty { Text(notice).scaledFont(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(22).frame(width: 610)
        .onAppear { do { hosts = try ProjectSSH.load() } catch { notice = error.localizedDescription } }
        .sheet(item: $monitoring) { SSHJobsSheet(host: $0) }
        .alert(shareMac ? "移除固定工程？Mac SSH 仍可直连。" : "撤销该项目的主机授权？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("取消", role: .cancel) {}
            Button(shareMac ? "移除" : "撤销", role: .destructive) {
                guard let host = removing else { return }
                do {
                    let next = try ProjectSSH.load().filter { $0.id != host.id }
                    try ProjectSSH.save(next)
                    try? FileManager.default.removeItem(at: host.receipt)
                    hosts = next
                    notice = shareMac ? "已移除固定工程，Mac SSH 仍可直连。" : "已撤销。Mac 的 SSH 配置保持不变。"
                } catch { notice = error.localizedDescription }
            }
        }
    }

    private func entry(_ host: ProjectSSH) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(host.name).scaledFont(.headline)
                Text(host.expectedHost).foregroundStyle(.secondary)
                Spacer()
                if host.terminalEnabled { Button("任务与日志") { monitoring = host } }
                Button("编辑") {
                    draft = host
                    port = host.port.map(String.init) ?? ""
                    editing = true
                    notice = ""
                }.disabled(busy)
                Button("检查连接") {
                    busy = true
                    notice = "正在核对 \(host.name)…"
                    Task {
                        defer { busy = false }
                        do { notice = try await Task.detached { try host.inspect() }.value }
                        catch { notice = error.localizedDescription }
                    }
                }.disabled(busy)
                Button(shareMac ? "移除" : "撤销", role: .destructive) { removing = host }.disabled(busy)
            }
            Text(host.endpoint + (host.jump.isEmpty ? " · 直连" : " · 经 " + host.jump))
            Text(host.project).lineLimit(1).truncationMode(.middle).help(host.project)
            if !host.folder.isEmpty || host.port != nil {
                Text(host.folder + (host.port.map { " · TCP \($0)" } ?? ""))
            }
            if host.projectMode {
                Label(host.modeLabel, systemImage: "folder.badge.gearshape")
            } else if let file = host.developmentFile {
                Label("远程开发 · 独立副本 " + file, systemImage: "chevron.left.forwardslash.chevron.right")
            }
            if let last = try? String(contentsOf: host.receipt, encoding: .utf8) {
                Text("最近操作 · \(last)").foregroundStyle(.secondary)
            }
        }.scaledFont(.callout)
    }

    private func authorize() {
        do {
            guard projects.contains(draft.project), port.isEmpty || Int(port) != nil else { throw ClientError("项目或端口无效。") }
            draft.port = Int(port)
            try draft.validate()
            var next = try ProjectSSH.load()
            var updated = draft
            if let old = hosts.first(where: { $0.id == draft.id }) {
                guard next.contains(old) else { throw ClientError("此授权已变更，请重新打开设置。") }
                next.removeAll { $0.id == old.id }
                if old.endpoint != draft.endpoint || old.project != draft.project || old.folder != draft.folder ||
                    old.expectedHost != draft.expectedHost || old.projectMode != draft.projectMode || old.developmentFile != draft.developmentFile {
                    // Do not reuse another project’s remote workspace.
                    updated.id = UUID()
                }
            }
            guard !next.contains(where: { $0.project == draft.project && ($0.name == draft.name || $0.endpoint == draft.endpoint) })
            else { throw ClientError("该项目已有同名主机或相同地址。") }
            next.append(updated)
            try ProjectSSH.save(next)
            hosts = next
            notice = "已授权。新任务可用，独立窗口请重新连接 Myteam 工具。"
            editing = false
        } catch { notice = error.localizedDescription }
    }
}

private struct SSHJobsSheet: View {
    let host: ProjectSSH
    @Environment(\.dismiss) private var dismiss
    @State private var jobs: [ProjectSSH.Job] = []
    @State private var selected: String?
    @State private var detail: ProjectSSH.Job?
    @State private var log = ""
    @State private var notice = ""
    @State private var listError = ""
    @State private var stopping: ProjectSSH.Job?
    @State private var stopError = ""
    @State private var follow = true
    @State private var loaded = false

    private func status(_ job: ProjectSSH.Job) -> String {
        switch job.status {
        case "starting": return "启动中"
        case "running": return "运行中"
        case "stopping": return "停止中"
        case "stopped": return "已停止"
        case "finished": return job.exit == 0 ? "已完成" : "退出码 \(job.exit ?? -1)"
        default: return "监控中断，请核实进程"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(host.name + " · 远程任务", systemImage: "terminal").scaledFont(.headline)
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack(spacing: 14) {
                List(jobs, selection: $selected) { job in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(job.label.isEmpty ? job.job : job.label).lineLimit(1).truncationMode(.middle)
                        Text(status(job) + " · " + job.owner).scaledFont(.caption)
                        Text(Date(timeIntervalSince1970: Double(job.started)), format: .dateTime.month().day().hour().minute().second())
                            .scaledFont(.caption).foregroundStyle(.secondary)
                    }.tag(job.job)
                }.frame(width: 210)
                VStack(alignment: .leading) {
                    if let detail, detail.id == selected {
                        HStack {
                            Text(status(detail) + " · " + detail.owner).scaledFont(.headline)
                            Spacer()
                            Toggle("跟随输出", isOn: $follow)
                            if detail.active && detail.status != "stopping" {
                                Button("停止任务", role: .destructive) { stopping = detail }
                            }
                        }
                        Text(detail.id).scaledFont(.caption.monospaced()).textSelection(.enabled)
                    }
                    ScrollViewReader { proxy in
                        ScrollView {
                            Text(verbatim: log.isEmpty ? (selected == nil ? (loaded ? "请选择任务" : "正在连接…") : "等待输出…") : log)
                                .scaledFont(.system(.callout, design: .monospaced)).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Color.clear.frame(height: 1).id("tail")
                        }
                        .onChange(of: log) { _ in if follow { proxy.scrollTo("tail") } }
                        .onChange(of: follow) { on in if on { proxy.scrollTo("tail") } }
                    }.padding(10).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                }
            }
            if !listError.isEmpty || !notice.isEmpty || !stopError.isEmpty {
                Text([stopError, notice, listError].first { !$0.isEmpty } ?? "").foregroundStyle(.orange)
            }
            Text(loaded && jobs.isEmpty ? "暂无任务" : "显示运行中和最近的 60 项。关闭窗口后，远端任务继续运行。").scaledFont(.caption)
        }
        .padding(20).frame(width: 830, height: 510)
        .task { await refreshList() }
        .task(id: selected) { await stream(selected) }
        .alert("停止选中的远端任务？", isPresented: Binding(get: { stopping != nil }, set: { if !$0 { stopping = nil } }), presenting: stopping) { job in
            Button("取消", role: .cancel) {}
            Button("停止", role: .destructive) {
                Task {
                    do {
                        _ = try await Task.detached { [host] in try host.terminalJobs(job: job.id, stop: true) }.value
                        stopError = ""
                    } catch { stopError = error.localizedDescription }
                }
            }
        } message: { job in Text(job.job) }
    }

    private func refreshList() async {
        while !Task.isCancelled {
            do {
                let rows = try await Task.detached { [host] in try host.terminalJobs() }.value
                guard !Task.isCancelled else { return }
                jobs = rows
                loaded = true
                if selected == nil { selected = rows.first?.id }
                listError = ""
            } catch { listError = "列表重连中 · " + error.localizedDescription }
            try? await Task.sleep(for: .seconds(6))
        }
    }

    private func stream(_ key: String?) async {
        log = ""
        detail = nil
        notice = ""
        stopError = ""
        guard let key else { return }
        var offset: Int?
        while !Task.isCancelled {
            let cursor = offset
            do {
                let page = try await Task.detached { [host] in try host.terminalJobs(job: key, offset: cursor) }.value
                guard !Task.isCancelled, selected == key, let job = page.first else { return }
                detail = job
                notice = ""
                if job.truncated == true { log += "… 仅显示最近的输出 …\n" }
                if let output = job.output, !output.isEmpty { log = String((log + output).suffix(65536)) }
                offset = job.nextOffset
                if offset != job.endOffset && cursor != offset { continue }
                if !job.active { return }
                try await Task.sleep(for: .seconds(1))
            } catch {
                guard !Task.isCancelled, selected == key else { return }
                notice = "日志重连中 · " + error.localizedDescription
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }
}

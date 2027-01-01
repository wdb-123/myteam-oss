import SwiftUI
import PhotosUI
import QuickLook
import AVFoundation
import UniformTypeIdentifiers

extension UIApplication {
    func endTyping() {
        sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

private enum Destination: String, CaseIterable {
    case chat = "对话", library = "资料", devices = "设备"
    var icon: String {
        switch self {
        case .chat: "bubble.left.and.bubble.right"
        case .library: "folder"
        case .devices: "laptopcomputer.and.iphone"
        }
    }
}

struct Chat: View {
    @Environment(PhoneModel.self) private var model
    @State private var tab = Destination(rawValue: ProcessInfo.processInfo.environment["MYTEAM_DEMO_TAB"] ?? "") ?? .chat
    @State private var models = ProcessInfo.processInfo.environment["MYTEAM_DEMO_MODELS"] == "1"
    @State private var switching = false
    @State private var answering: RemotePacket.Ask?
    @State private var answer = ""
    @State private var picks: [PhotosPickerItem] = []
    @State private var preparing = 0
    @FocusState private var typing: Bool
    @Environment(\.scenePhase) private var scene
    private var name: String { model.members.first { $0.id == model.recipient }?.name ?? "团队群聊" }

    var body: some View {
        VStack(spacing: 0) {
            header
            rule
            ZStack {
                // Keep the current document and its reading position when leaving the chat.
                Transcript(model: model, active: tab == .chat && scene == .active)
                    .opacity(tab == .chat ? 1 : 0).allowsHitTesting(tab == .chat)
                    .accessibilityHidden(tab != .chat)
                switch tab {
                case .chat: EmptyView()
                case .library: LibraryView()
                case .devices: Devices()
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            if tab == .chat {
                if !typing { ChatTray(answer: { ask in answering = ask; answer = ""; typing = true }) }
                composer
            }
            if !typing {
                rule
                navigation
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .background(Color.paper.ignoresSafeArea())
        .quickLookPreview(Binding(get: { model.quickLook }, set: { model.quickLook = $0 }))
        .sheet(isPresented: $models) {
            VStack(spacing: 0) {
                HStack {
                    Text("全员模型").font(.title3.bold())
                    Spacer()
                    Button("完成") { models = false }.frame(minHeight: 44)
                }.padding(.horizontal).padding(.top, 12)
                ModelList()
            }.foregroundStyle(Color.ink).background(Color.paper.ignoresSafeArea()).presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $switching) {
            VStack(spacing: 0) {
                HStack {
                    Text("切换对话").font(.title3.bold())
                    Spacer()
                    Button("完成") { switching = false }.frame(minHeight: 44)
                }.padding(.horizontal).padding(.top, 12)
                People(open: open)
            }.foregroundStyle(Color.ink).background(Color.paper.ignoresSafeArea())
                .presentationDragIndicator(.visible)
        }
        .sheet(item: Binding(get: { model.preview }, set: { model.preview = $0 })) { target in
            if target.id.hasPrefix("paper-") { PaperSheet(target: target).id(target.id) }
            else { DocumentView(target: target) }
        }
        .onChange(of: model.recipient) { dismissKeyboard() }
        .onChange(of: model.questions.map(\.id)) {
            if let ask = answering, !model.questions.contains(where: { $0.id == ask.id }) { answering = nil }
        }
    }

    private var rule: some View { Color.rule.opacity(0.35).frame(height: 0.6) }

    private var header: some View {
        HStack(spacing: 10) {
            if tab == .chat {
                Button {
                    dismissKeyboard()
                    switching = true
                } label: {
                    HStack(spacing: 9) {
                        Avatar(id: model.recipient, edge: 32)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(name).font(.headline).lineLimit(1)
                            if let status = memberStatus {
                                Text(status).font(.caption).foregroundStyle(Color.fine).lineLimit(1)
                            }
                        }
                        Image(systemName: "chevron.down").font(.caption.bold()).foregroundStyle(Color.fine)
                    }.frame(minHeight: 44, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("切换对话，当前\(name)")
                Spacer()
                if typing {
                    Button { dismissKeyboard() } label: {
                        Image(systemName: "keyboard.chevron.compact.down").frame(width: 44, height: 44)
                    }.accessibilityLabel("收起键盘")
                } else {
                    modelButton
                }
            } else {
                Text(tab.rawValue).font(.title3.bold())
                Spacer()
                if tab == .devices { AccountMenu() }
                else if !model.online {
                    Button("重新连接") { model.restart() }.font(.subheadline)
                }
            }
        }.frame(height: 50).padding(.horizontal, 16)
    }

    private var memberStatus: String? {
        guard let member = model.members.first(where: { $0.id == model.recipient }) else { return nil }
        return member.busy ? "工作中 · " + member.job : member.job
    }

    private var modelButton: some View {
        let label = model.teamModel?.label.components(separatedBy: " · ").first
        return Button { dismissKeyboard(); models = true } label: {
            HStack(spacing: 5) {
                if model.switchingTeam { ProgressView().controlSize(.mini) }
                else if let logo = ToolBrand.logo(model.teamModel?.engine) {
                    Image(logo).resizable().interpolation(.high).frame(width: 17, height: 17)
                        .clipShape(RoundedRectangle(cornerRadius: 4)).accessibilityHidden(true)
                } else { Image(systemName: "cpu").font(.subheadline) }
                Text(label.map { $0.isEmpty ? "模型" : $0 } ?? "模型").font(.subheadline.weight(.medium)).lineLimit(1)
            }
            .padding(.horizontal, 11).frame(minHeight: 32)
            .background(Color.tan.opacity(0.45), in: Capsule())
            .frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(Color.ink)
            .accessibilityLabel("全员模型，当前\(model.teamModel?.label ?? "未同步")")
    }

    private var navigation: some View {
        HStack(spacing: 0) {
            ForEach(Destination.allCases, id: \.self) { page in
                Button { switchTab(page) } label: {
                    VStack(spacing: 2) {
                        Image(systemName: page.icon).symbolVariant(tab == page ? .fill : .none).font(.system(size: 17, weight: tab == page ? .semibold : .regular))
                            .frame(height: 20)
                            .overlay(alignment: .topTrailing) {
                                if page == .devices && !model.online { Circle().fill(Color.orange).frame(width: 8, height: 8) }
                            }
                        Text(page.rawValue).font(.system(size: 10.5)).fontWeight(tab == page ? .semibold : .medium)
                    }
                    .foregroundStyle(tab == page ? Color.blueInk : Color.fine)
                    .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(tab == page ? .isSelected : [])
            }
        }
        // Sit a little into the home-indicator area, like the system tab bar, instead of stacking above it.
        .padding(.top, 2).padding(.bottom, -10)
        .background(Color.page.ignoresSafeArea(edges: .bottom))
    }

    private func dismissKeyboard() {
        typing = false
        UIApplication.shared.endTyping()
    }

    private func switchTab(_ page: Destination) {
        dismissKeyboard()
        tab = page
    }

    private func open(_ member: String) {
        switching = false
        switchTab(.chat)
        model.select(member)
    }

    private var composer: some View {
        let target = model.recipient
        let draft = answering == nil
            ? Binding(get: { model.drafts[target] ?? "" }, set: { model.drafts[target] = $0 })
            : $answer
        let placeholder = answering.map { "回答\($0.name)…" } ?? (model.online ? "发给\(name)" : "Mac 离线，暂存为草稿")
        let media = answering == nil ? model.attachments[target] ?? [] : []
        let empty = draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && media.isEmpty
        return VStack(alignment: .leading, spacing: 0) {
            if !media.isEmpty || preparing > 0 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(media) { item in
                            MediaChip(item: item) { model.attachments[target]?.removeAll { $0.id == item.id } }
                        }
                        if preparing > 0 {
                            ProgressView().frame(width: 58, height: 58)
                                .background(Color.rule.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                        }
                    }.padding(.horizontal, 12).padding(.top, 10)
                }
            }
            if let ask = answering {
                HStack(spacing: 6) {
                    Image(systemName: "arrowshape.turn.up.left").font(.caption)
                    Text("回答 \(ask.name)：" + ask.text).font(.caption).lineLimit(1)
                    Spacer(minLength: 4)
                    Button { answering = nil } label: {
                        Image(systemName: "xmark.circle.fill").frame(width: 30, height: 30)
                    }.accessibilityLabel("取消回答")
                }.foregroundStyle(Color.fine).padding(.leading, 14).padding(.top, 4)
            }
            HStack(alignment: .bottom, spacing: 6) {
                if answering == nil {
                    PhotosPicker(selection: $picks, maxSelectionCount: max(1, RemotePacket.maxAttachments - media.count),
                                 matching: .any(of: [.images, .videos]), preferredItemEncoding: .compatible) {
                        Image(systemName: "photo.badge.plus").font(.system(size: 19)).frame(width: 38, height: 40)
                            .foregroundStyle(media.count >= RemotePacket.maxAttachments ? Color.rule : Color.fine)
                    }.accessibilityLabel("添加图片或视频").disabled(media.count >= RemotePacket.maxAttachments || preparing > 0)
                        .padding(.leading, 4)
                }
                TextField(placeholder, text: draft, axis: .vertical)
                    .focused($typing)
                    .lineLimit(1...5).padding(.vertical, 9).padding(.leading, answering == nil ? 0 : 14)
                Button {
                    let text = draft.wrappedValue
                    let ask = answering
                    dismissKeyboard()
                    if let ask {
                        answering = nil
                        answer = ""
                        model.perform { try await model.send(text, to: ask.member, answer: ask.id) }
                    } else {
                        model.perform { try await model.send(text, to: target, media: media) }
                    }
                } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 28)).frame(width: 40, height: 40)
                        .foregroundStyle(!model.online || empty ? Color.rule.opacity(0.5) : Color.ink)
                }.accessibilityLabel("发送").disabled(!model.online || model.busy || model.switchingTeam || empty || preparing > 0)
            }
        }.background(Color.page, in: RoundedRectangle(cornerRadius: 19))
            .overlay(RoundedRectangle(cornerRadius: 19).stroke(Color.rule.opacity(typing ? 0.75 : 0.42)))
            .padding(.horizontal, 12).padding(.top, 6).padding(.bottom, 8)
            .onChange(of: picks) { _, chosen in
                guard !chosen.isEmpty else { return }
                picks = []
                prepare(chosen, for: target)
            }
    }

    private func prepare(_ chosen: [PhotosPickerItem], for target: String) {
        preparing += chosen.count
        Task {
            for item in chosen {
                defer { preparing -= 1 }
                do {
                    let ready = try await PickedMedia.load(item, number: (model.attachments[target]?.count ?? 0) + 1)
                    var list = model.attachments[target] ?? []
                    guard list.count < RemotePacket.maxAttachments else { continue }
                    list.append(ready)
                    model.attachments[target] = list
                } catch {
                    model.notice = error.localizedDescription
                }
            }
        }
    }
}

/// One picked picture or video above the text field, with a way to take it out.
private struct MediaChip: View {
    let item: PhoneModel.PhoneMedia
    let remove: () -> Void
    var body: some View {
        ZStack(alignment: .topTrailing) {
            Group {
                if let data = item.preview, let image = UIImage(data: data) {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: item.video ? "film" : "photo").foregroundStyle(Color.fine)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(width: 58, height: 58).clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(alignment: .bottomLeading) {
                if item.video {
                    Image(systemName: "play.fill").font(.system(size: 10)).foregroundStyle(.white)
                        .padding(4).background(.black.opacity(0.55), in: Circle()).padding(4)
                }
            }
            Button(action: remove) {
                Image(systemName: "xmark.circle.fill").font(.system(size: 18))
                    .symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.6))
            }.accessibilityLabel("移除附件").offset(x: 6, y: -6)
        }.padding(.top, 6).padding(.trailing, 6)
    }
}

/// Turns a photo-library pick into something the relay can carry: pictures become JPEG up to 2048 px,
/// videos are re-encoded at 960×540 so a minute of footage stays well under the 32 MB limit.
enum PickedMedia {
    private struct Movie: Transferable {
        let url: URL
        static var transferRepresentation: some TransferRepresentation {
            FileRepresentation(importedContentType: .movie) { received in
                let copy = FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString + "." + (received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension))
                try FileManager.default.copyItem(at: received.file, to: copy)
                return Movie(url: copy)
            }
        }
    }

    static func load(_ item: PhotosPickerItem, number: Int) async throws -> PhoneModel.PhoneMedia {
        if item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
            guard let movie = try await item.loadTransferable(type: Movie.self) else { throw ClientError("读取不到这段视频。") }
            defer { try? FileManager.default.removeItem(at: movie.url) }
            return try await video(movie.url, number: number)
        }
        guard let data = try await item.loadTransferable(type: Data.self), let image = UIImage(data: data) else {
            throw ClientError("读取不到这张图片。")
        }
        guard let jpeg = shrink(image, edge: 2048)?.jpegData(compressionQuality: 0.8),
              jpeg.count <= RemotePacket.imageUploadLimit else { throw ClientError("图片太大，无法发送。") }
        return .init(name: "photo-\(number).jpg", data: jpeg, video: false,
                     preview: shrink(image, edge: 180)?.jpegData(compressionQuality: 0.7))
    }

    private static func video(_ url: URL, number: Int) async throws -> PhoneModel.PhoneMedia {
        let asset = AVURLAsset(url: url)
        let output = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: output) }
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPreset960x540) else {
            throw ClientError("这段视频无法压缩。")
        }
        export.outputURL = output
        export.outputFileType = .mp4
        export.shouldOptimizeForNetworkUse = true
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in export.exportAsynchronously { done.resume() } }
        guard export.status == .completed else { throw ClientError(export.error?.localizedDescription ?? "这段视频无法压缩。") }
        let data = try Data(contentsOf: output)
        guard data.count <= RemotePacket.videoUploadLimit else {
            throw ClientError("视频压缩后仍超过 32 MB，请剪短一些再发（大约 3 分钟以内）。")
        }
        let cover = AVAssetImageGenerator(asset: asset)
        cover.appliesPreferredTrackTransform = true
        cover.maximumSize = CGSize(width: 240, height: 240)
        let frame = try? await cover.image(at: .zero).image
        return .init(name: "video-\(number).mp4", data: data, video: true,
                     preview: frame.flatMap { UIImage(cgImage: $0).jpegData(compressionQuality: 0.7) })
    }

    static func shrink(_ image: UIImage, edge: CGFloat) -> UIImage? {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = min(1, edge / max(size.width, size.height))
        let target = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: target)) }
    }
}

/// What is happening right now, above the composer: tasks on their way, members at work,
/// and decisions waiting for the owner. Nothing here needs a separate page.
private struct ChatTray: View {
    @Environment(PhoneModel.self) private var model
    let answer: (RemotePacket.Ask) -> Void
    @State private var page = 0
    @State private var expanded: String?

    private struct Decision: Identifiable {
        let id: String
        let ask: RemotePacket.Ask?
        let route: RemotePacket?
    }

    private var decisions: [Decision] {
        model.questions.map { Decision(id: "q" + $0.id, ask: $0, route: nil) }
            + model.routes.compactMap { r in r.id.map { Decision(id: "r" + $0, ask: nil, route: r) } }
    }

    private var activities: [PhoneModel.Activity] {
        model.activities.filter { model.recipient.isEmpty || $0.member == model.recipient }
    }

    private var failures: [PhoneModel.Failed] {
        model.failed.filter { model.recipient.isEmpty || $0.member == model.recipient }
    }

    var body: some View {
        let list = decisions
        let running = activities
        let lost = failures
        if !list.isEmpty || !running.isEmpty || !lost.isEmpty {
            VStack(spacing: 8) {
                ForEach(lost) { item in failure(item) }
                ForEach(running) { activity in status(activity) }
                if !list.isEmpty {
                    let index = min(page, list.count - 1)
                    card(list[index], index: index, total: list.count)
                }
            }.padding(.horizontal, 14).padding(.top, 8)
                .animation(.easeOut(duration: 0.2), value: running.map(\.stage))
                .animation(.easeOut(duration: 0.2), value: list.map(\.id))
                .animation(.easeOut(duration: 0.2), value: lost.map(\.id))
        }
    }

    private func failure(_ item: PhoneModel.Failed) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange).font(.subheadline)
                VStack(alignment: .leading, spacing: 3) {
                    Text("未送达：" + item.reason).font(.subheadline.weight(.medium)).lineLimit(2)
                    Text(item.text).font(.caption).foregroundStyle(Color.fine).lineLimit(2)
                }
                Spacer(minLength: 0)
                Button { model.discard(item.id) } label: {
                    Image(systemName: "xmark").font(.caption.weight(.semibold)).foregroundStyle(Color.fine)
                        .frame(width: 30, height: 30)
                }.accessibilityLabel("不再发送")
            }
            HStack(spacing: 8) {
                Button { model.perform { try await model.resend(item.id) } } label: {
                    Label("重新发送", systemImage: "arrow.clockwise").font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12).frame(minHeight: 32)
                }.buttonStyle(.borderedProminent).tint(Color.ink)
                    .disabled(!model.online || model.busy || model.switchingTeam)
                if item.answer == nil {
                    Button { model.discard(item.id, edit: true) } label: {
                        Text("改一改").font(.subheadline).padding(.horizontal, 8).frame(minHeight: 32)
                    }.buttonStyle(.bordered).tint(Color.fine)
                }
                if !model.online { Text("Mac 连上后可重发").font(.caption).foregroundStyle(Color.fine) }
            }.padding(.leading, 24)
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.page, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.orange.opacity(0.45), lineWidth: 0.8))
    }

    private func status(_ activity: PhoneModel.Activity) -> some View {
        let open = expanded == activity.id
        return Button { withAnimation(.easeOut(duration: 0.15)) { expanded = open ? nil : activity.id } } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    if activity.member.isEmpty { Image("Brand").resizable().frame(width: 22, height: 22).clipShape(RoundedRectangle(cornerRadius: 5)) }
                    else { Avatar(id: activity.member, edge: 22) }
                    TimelineView(.periodic(from: .now, by: 1)) { tick in
                        HStack(spacing: 6) {
                            Text(activity.title(at: tick.date)).font(.subheadline.weight(.medium)).lineLimit(1)
                            Spacer(minLength: 4)
                            Text(Self.clock(tick.date.timeIntervalSince(activity.start)))
                                .font(.caption.monospacedDigit()).foregroundStyle(Color.fine)
                        }
                    }
                    WorkingDots()
                }
                if let step = activity.steps.last {
                    Label(step.x, systemImage: Self.icon(step.k)).font(.caption).foregroundStyle(Color.fine)
                        .lineLimit(open ? 4 : 1)
                }
                if open {
                    ForEach(Array(activity.steps.dropLast().reversed().enumerated()), id: \.offset) { _, step in
                        Label(step.x, systemImage: Self.icon(step.k)).font(.caption).foregroundStyle(Color.fine.opacity(0.8)).lineLimit(3)
                    }
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.page, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.rule.opacity(0.28), lineWidth: 0.7))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityElement(children: .combine)
    }

    @ViewBuilder private func card(_ decision: Decision, index: Int, total: Int) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                if let ask = decision.ask {
                    Avatar(id: ask.member, edge: 24)
                    Text("\(ask.name) 等你确认").font(.subheadline.bold())
                } else if let route = decision.route {
                    Avatar(id: route.member ?? "", edge: 24)
                    Text("秘书建议交给 \(route.name ?? "这位员工")").font(.subheadline.bold())
                }
                Spacer()
                if total > 1 {
                    Button { page = (index + 1) % total } label: {
                        HStack(spacing: 3) { Text("\(index + 1)/\(total)"); Image(systemName: "chevron.right") }
                            .font(.caption.monospacedDigit()).frame(minHeight: 30)
                    }.accessibilityLabel("下一个待确认")
                }
                if let ask = decision.ask {
                    Button { model.perform { try await model.dismissQuestion(ask.id) } } label: {
                        Label("跳过", systemImage: "xmark").font(.subheadline.weight(.medium))
                            .padding(.horizontal, 10).frame(minHeight: 36)
                            .background(Color.tan.opacity(0.45), in: Capsule())
                    }.buttonStyle(.plain).accessibilityHint("关闭问题，不发送回答")
                }
            }
            if let ask = decision.ask {
                ScrollView { Text(ask.text).font(.callout).lineSpacing(3).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(maxHeight: 120).fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(ask.options, id: \.self) { option in
                        Button { model.perform { try await model.send(option, to: ask.member, answer: ask.id) } } label: {
                            Text(option).font(.subheadline.weight(.medium)).multilineTextAlignment(.leading)
                                .padding(.horizontal, 12).padding(.vertical, 8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.blueInk.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                        }.buttonStyle(.plain).foregroundStyle(Color.blueInk)
                    }
                    Button("自己回答…") { answer(ask) }.font(.subheadline).frame(minHeight: 32)
                }
            } else if let route = decision.route, let text = route.text, let member = route.member, let id = route.id {
                Text(text).font(.callout).lineLimit(3).textSelection(.enabled)
                HStack(spacing: 18) {
                    Button("确认派发") { model.perform { try await model.send(text, to: member, route: id) } }
                        .font(.subheadline.weight(.semibold))
                    Button("暂不派发") { model.routes.removeAll { $0.id == id } }.font(.subheadline).tint(Color.fine)
                }.frame(minHeight: 32)
            }
        }
        .disabled(model.busy || !model.online)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.page, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.blueInk.opacity(0.35), lineWidth: 1))
        .shadow(color: Color.ink.opacity(0.06), radius: 6, y: 2)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    static func clock(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        return s < 60 ? "\(s) 秒" : String(format: "%d:%02d", s / 60, s % 60)
    }

    static func icon(_ kind: String) -> String {
        switch kind {
        case "read": "doc.text.magnifyingglass"
        case "search": "magnifyingglass"
        case "edit": "pencil"
        case "run": "terminal"
        case "tool": "wrench.and.screwdriver"
        default: "text.bubble"
        }
    }
}

/// Three dots that keep moving while something is in progress, so a quiet wait never looks frozen.
private struct WorkingDots: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 0.25)) { tick in
            let phase = Int(tick.date.timeIntervalSinceReferenceDate * 4) % 4
            HStack(spacing: 3) {
                ForEach(0..<3, id: \.self) { i in
                    Circle().fill(Color.blueInk.opacity(i < phase ? 0.85 : 0.2)).frame(width: 4, height: 4)
                }
            }
        }.accessibilityHidden(true)
    }
}

private struct People: View {
    @Environment(PhoneModel.self) private var model
    let open: (String) -> Void
    @State private var search = ""
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.fine)
                TextField("搜索员工或岗位", text: $search).submitLabel(.search)
                    .onSubmit { UIApplication.shared.endTyping() }
                if !search.isEmpty { Button("清空", systemImage: "xmark.circle.fill") { search = "" }.labelStyle(.iconOnly) }
            }.padding(11).background(Color.tan.opacity(0.35), in: RoundedRectangle(cornerRadius: 13)).padding(.horizontal).padding(.top, 12)
            ScrollView {
                LazyVStack(spacing: 0) {
                    row(id: "", name: "团队群聊", detail: "查看全部对话，交给团队分工", busy: false)
                    ForEach(model.members.filter { search.isEmpty || ($0.name + $0.job).localizedCaseInsensitiveContains(search) }, id: \.id) { member in
                        row(id: member.id, name: member.name, detail: member.job, busy: member.busy)
                    }
                }.padding(.horizontal)
            }.scrollDismissesKeyboard(.immediately)
        }
    }

    private func row(id: String, name: String, detail: String, busy: Bool) -> some View {
        Button { open(id) } label: {
            HStack(spacing: 12) {
                Avatar(id: id, edge: 40)
                VStack(alignment: .leading, spacing: 4) {
                    Text(name).font(.headline)
                    if let draft = model.drafts[id], !draft.isEmpty {
                        Text("草稿 · " + draft).font(.subheadline).foregroundStyle(Color.blueInk).lineLimit(1)
                    } else {
                        Text((busy ? "工作中 · " : "") + detail).font(.subheadline).foregroundStyle(Color.fine).lineLimit(1)
                    }
                }
                Spacer()
                if model.recipient == id { Image(systemName: "checkmark").foregroundStyle(Color.blueInk) }
            }.padding(.vertical, 14).contentShape(Rectangle())
        }.buttonStyle(.plain).overlay(alignment: .bottom) { Divider().padding(.leading, 46) }
    }
}

extension View {
    func paperPanel() -> some View {
        self.padding(.horizontal, 14).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.page, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.rule.opacity(0.24), lineWidth: 0.7))
    }
}

private struct Devices: View {
    @Environment(\.scenePhase) private var scene
    @State private var thumbnails: [String:UIImage] = [:]
    @Environment(PhoneModel.self) private var model
    @State private var selected: RemotePacket.Option?
    @State private var issue = ""
    @State private var retry = 0
    @State private var loading = false
    @State private var longOffline = false
    /// The Mac's main screen as a still, refreshed every 15 s while this page is in front.
    @State private var still: (image: UIImage, at: Date)?
    @State private var stillIssue = ""
    @State private var stillLoading = false
    @State private var stillRound = 0
    @State private var stillViewer = UUID().uuidString
    @State private var note = ""
    private var devices: [RemotePacket.Option] { model.deviceSnapshot?.desktops ?? [] }
    private var capture: Bool { model.deviceSnapshot?.screenPermission != false }
    private var allowed: Bool { model.deviceSnapshot?.desktopAccess == true }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 14) {
                        Image(systemName: "laptopcomputer").font(.system(size: 34)).foregroundStyle(Color.blueInk)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(model.mac?.name ?? "我的 Mac").font(.headline)
                            HStack(spacing: 6) {
                                Circle().fill(model.online ? Color.green : Color.orange).frame(width: 7, height: 7)
                                Text(model.online ? "Mac 在线" : (model.retrying ? "正在重连" : "Mac 离线"))
                            }.font(.subheadline).foregroundStyle(Color.fine)
                        }
                        Spacer()
                        if loading { ProgressView() }
                    }
                    status
                }.paperPanel()
                if !devices.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("其他电脑").font(.headline)
                        VStack(spacing: 0) {
                            ForEach(devices) { device in
                                if device != devices.first { Divider().padding(.vertical, 12) }
                                row(device)
                            }
                        }.paperPanel()
                    }
                } else if model.online && !loading && issue.isEmpty {
                    Text("在 Mac「工作桌面」配对其他电脑后，可在这里连接。").font(.callout).foregroundStyle(Color.fine)
                }
                Label("仅查看 · 优先直连 Mac，无法直连时使用加密预览。", systemImage: "lock")
                    .font(.footnote).foregroundStyle(Color.fine).frame(maxWidth: .infinity)
            }.padding(16)
        }
        .refreshable { retry += 1 }
        .task(id: !model.online && !model.retrying) {
            // The relay answers but the Mac stays silent: after an update it may be waiting for its keychain.
            longOffline = false
            guard !model.online, !model.retrying else { return }
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { longOffline = true }
        }
        .task(id: "\(model.online)-\(retry)") {
            guard model.online else { loading = false; return }
            issue = ""
            loading = true
            do {
                _ = try await model.request(.init("devices"), expecting: "devices")
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
            if !Task.isCancelled { loading = false }
        }
        .task(id: "\(model.online)-\(allowed)-\(scene == .active)-\(selected == nil)-\(devices.map(\.id))-\(retry)") {
            thumbnails = [:]
            guard allowed, model.online, selected == nil, scene == .active,
                  model.deviceSnapshot?.supportsVideo == true else { return }
            for device in devices where !device.id.hasPrefix("unpaired-") {
                guard !Task.isCancelled else { return }
                let request = RemotePacket("thumbnail", ev: device.id)
                if let bytes = try? await model.request(request, expecting: "thumbnail").bytes,
                   !Task.isCancelled, allowed, selected == nil, scene == .active, bytes.count <= 32_000 {
                    thumbnails[device.id] = UIImage(data: bytes)
                }
            }
        }
        .task(id: "\(model.online)-\(allowed)-\(capture)-\(scene == .active)-\(selected == nil)-\(stillRound)") {
            guard allowed, capture, model.online, selected == nil, scene == .active else {
                stillLoading = false
                if !allowed { still = nil }
                return
            }
            while !Task.isCancelled {
                stillLoading = true
                do {
                    let shot = try await model.screen("mac", viewer: stillViewer, jpeg: true)
                    try Task.checkCancellation()
                    guard let image = UIImage(data: shot.data) else { throw ClientError("无法解码 Mac 画面。") }
                    still = (image, shot.at)
                    stillIssue = ""
                } catch {
                    if Task.isCancelled { return }
                    stillIssue = error.localizedDescription
                }
                stillLoading = false
                try? await Task.sleep(for: .seconds(15))
            }
        }
        .onDisappear { thumbnails = [:] }
        .fullScreenCover(item: $selected) { device in PhoneScreen(device: device) }
    }

    @ViewBuilder private var status: some View {
        if !model.online {
            Text("请保持 Mac 唤醒并打开 Myteam。").font(.callout).foregroundStyle(Color.fine)
            if longOffline && !model.retrying {
                Text("Mac 刚更新过？在 Mac 顶栏点一次「恢复手机连接」。").font(.callout).foregroundStyle(Color.fine)
            }
            Button("重新连接") { model.restart() }.buttonStyle(Primary())
        } else if !issue.isEmpty {
            Text(issue).font(.callout)
            Button("重新检查") { retry += 1 }
        } else if model.deviceSnapshot != nil {
            if !allowed {
                Text("这台 iPhone 还没有查看 Mac 画面的权限。").font(.callout)
                Button("向 Mac 申请查看权限") { askMac() }.buttonStyle(Primary())
                Text(note.isEmpty ? "Mac 上会弹出确认，点「允许」即可。也可以在 Mac「设置 → Myteam 账号」为这台 iPhone 打开「允许查看桌面」。" : note)
                    .font(.footnote).foregroundStyle(Color.fine)
            } else if !capture {
                Text("Mac 未开启屏幕录制权限，请在 Mac 上允许。").font(.callout)
                Button("在 Mac 上打开屏幕录制设置") { askMac() }.buttonStyle(Primary())
                Text(note.isEmpty ? "在 Mac「系统设置 → 隐私与安全性 → 屏幕与系统音频录制」允许 Myteam，必要时重新打开 Myteam。" : note)
                    .font(.footnote).foregroundStyle(Color.fine)
                Button("重新检查权限") { retry += 1 }
            } else {
                snapshot
                Button { selected = .init("mac", model.mac?.name ?? "我的 Mac") } label: {
                    Label("查看 Mac 桌面", systemImage: "display")
                }.buttonStyle(Primary())
            }
        }
    }

    @ViewBuilder private var snapshot: some View {
        Button { selected = .init("mac", model.mac?.name ?? "我的 Mac") } label: {
            Group {
                if let still {
                    Image(uiImage: still.image).resizable().scaledToFit()
                } else {
                    Text(stillIssue.isEmpty ? "正在读取 Mac 画面…" : stillIssue)
                        .font(.callout).foregroundStyle(Color.fine).multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, minHeight: 160).padding()
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.rule.opacity(0.3), lineWidth: 0.7))
            .privacySensitive()
        }.buttonStyle(.plain).accessibilityLabel("Mac 主屏幕画面，点按全屏查看")
        if still != nil, !stillIssue.isEmpty {
            Text(stillIssue).font(.footnote).foregroundStyle(Color.fine)
        }
        HStack {
            Text(stillLoading ? (still == nil ? "正在读取…" : "正在刷新…")
                 : still.map { $0.at.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)) + " 的画面 · 点图全屏" } ?? "")
                .font(.footnote).foregroundStyle(Color.fine)
            Spacer()
            Button("刷新") { stillRound += 1 }.disabled(stillLoading)
        }
    }

    private func askMac() {
        note = ""
        Task {
            do { note = try await model.requestDisplay() }
            catch { note = error.localizedDescription }
        }
    }

    private func row(_ device: RemotePacket.Option) -> some View {
        let paired = !device.id.hasPrefix("unpaired-")
        let available = model.online && paired && allowed
        return Button { selected = device } label: {
            HStack(spacing: 12) {
                if paired, available, let thumbnail = thumbnails[device.id] {
                    Image(uiImage: thumbnail).resizable().scaledToFit().frame(width: 80, height: 52)
                        .clipShape(RoundedRectangle(cornerRadius: 5)).privacySensitive()
                } else {
                    Image(systemName: "desktopcomputer").font(.title2).foregroundStyle(Color.fine)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(device.name).fontWeight(.medium).foregroundStyle(Color.ink)
                    Text(!paired ? "请在 Mac 工作桌面完成配对" : !model.online ? "等待 Mac 上线" : allowed ? "通过 Mac 查看" : "等待授权")
                        .font(.footnote).foregroundStyle(Color.fine)
                }.multilineTextAlignment(.leading)
                Spacer()
                if available {
                    Text("连接").font(.subheadline.weight(.medium)).foregroundStyle(Color.blueInk)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(Color.blueInk)
                }
            }.frame(minHeight: 48).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(!available)
    }
}

private struct PhoneScreen: View {
    let device: RemotePacket.Option
    @Environment(PhoneModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var video = LiveDesktop()
    @State private var frame: UIImage?
    private var displaySize: CGSize? { video.size ?? frame?.size }
    private var mode: String {
        if video.size != nil { return video.fps > 0 ? "实时 · \(video.fps) FPS" : "实时" }
        return previewOnly ? "定时预览" : "高清预览"
    }
    @State private var issue = ""
    @State private var attempt = 0
    @State private var viewer = UUID().uuidString
    @Environment(\.verticalSizeClass) private var vertical
    @State private var magnified = false
    @State private var zoomRequest = 0
    @State private var controls = true
    private var landscape: Bool { vertical == .compact }
    private var immersive: Bool { landscape && displaySize != nil && allowed && issue.isEmpty && model.online }
    @State private var reconnecting = false
    @State private var previewOnly = false
    private var allowed: Bool { model.deviceSnapshot?.desktopAccess == true }

    var body: some View {
        VStack(spacing: 0) {
            if !immersive {
                HStack {
                    Text(device.name).font(.headline).lineLimit(1)
                    Spacer()
                    Button("断开") { dismiss() }.frame(minHeight: 44)
                }.padding(.horizontal)
            }
            if !model.online || !issue.isEmpty {
                Spacer()
                Image(systemName: "display.trianglebadge.exclamationmark").font(.largeTitle)
                Text(model.online ? issue : "与 Mac 的连接中断，正在等待恢复。")
                    .multilineTextAlignment(.center).padding()
                Button("重新连接") { if model.online { attempt += 1 } else { model.restart() } }
                    .buttonStyle(.bordered)
                Spacer()
            } else if let displaySize, allowed {
                DesktopCanvas(image: frame, videoLayer: video.size == nil ? nil : video.layer, imageSize: displaySize, magnified: $magnified, zoomRequest: zoomRequest) {
                    if landscape { withAnimation(.easeOut(duration: 0.15)) { controls.toggle() } }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .topLeading) {
                    if landscape && controls {
                        Text(mode).font(.caption.monospacedDigit()).padding(.horizontal, 10).padding(.vertical, 6)
                            .background(.regularMaterial, in: Capsule()).padding(8).allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .trailing) {
                    if landscape && controls {
                        VStack(spacing: 4) {
                            Button { dismiss() } label: {
                                Image(systemName: "xmark").frame(width: 44, height: 44)
                            }.accessibilityLabel("断开")
                            Divider().frame(width: 24)
                            Button { zoomRequest += 1 } label: {
                                Image(systemName: magnified ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                                    .frame(width: 44, height: 44)
                            }.accessibilityLabel(magnified ? "适应屏幕" : "放大画面")
                        }
                        .font(.system(size: 16, weight: .semibold))
                        .background(.regularMaterial, in: Capsule())
                        .shadow(color: Color.ink.opacity(0.12), radius: 6, y: 2)
                        .padding(.trailing, 5)
                    }
                }
                if !landscape {
                    HStack {
                        Label(mode + " · \(Int(displaySize.width))×\(Int(displaySize.height))", systemImage: "eye")
                            .lineLimit(1).minimumScaleFactor(0.75)
                        Spacer()
                        Button(magnified ? "适应屏幕" : "放大画面") { zoomRequest += 1 }
                    }.font(.subheadline).padding()
                }

            } else {
                Spacer()
                ProgressView(reconnecting ? "正在重新连接…" : "正在连接桌面…")
                Spacer()
            }
        }
        .ignoresSafeArea(.container, edges: immersive ? .bottom : [])
        .statusBarHidden(immersive)
        .persistentSystemOverlays(immersive ? .hidden : .automatic)
        .onChange(of: immersive) { controls = true }
        .onChange(of: displaySize == nil) { if displaySize == nil { magnified = false } }
        .task(id: immersive && controls) {
            guard immersive && controls else { return }
            do {
                try await Task.sleep(for: .seconds(4))
                withAnimation(.easeOut(duration: 0.15)) { controls = false }
            } catch {}
        }
        .background(Color.paper.ignoresSafeArea()).foregroundStyle(Color.ink)
        .onChange(of: phase) {
            if phase != .active { video.stop(); frame = nil }
            if phase == .background { dismiss() }
        }
        .onChange(of: allowed) { if !allowed { video.stop(); frame = nil; dismiss() } }
        .onDisappear { video.stop(); frame = nil; Task { await model.closeScreen(viewer) } }
        .task(id: "\(attempt)-\(model.online)-\(phase == .active)") {
            frame = nil
            issue = ""
            guard model.online, phase == .active, allowed else { return }
            if model.deviceSnapshot?.supportsVideo == true {
                var request = RemotePacket("video", ev: device.id)
                request.viewerID = viewer
                if let response = try? await model.request(request, expecting: "video"),
                   response.viewerID == viewer, let offer = response.videoOffer,
                   !Task.isCancelled, allowed, phase == .active {
                    try? await video.play(offer)
                }
            }
            var retries = 0
            while !Task.isCancelled && model.online && phase == .active && allowed {
                do {
                    let (bytes, preview, _) = try await model.screen(device.id, viewer: viewer)
                    try Task.checkCancellation()
                    guard let image = UIImage(data: bytes) else { throw ClientError("无法解码桌面画面。") }
                    previewOnly = preview
                    frame = image
                    retries = 0
                    reconnecting = false
                    try await Task.sleep(for: preview ? .seconds(6) : .milliseconds(360))
                } catch {
                    guard !Task.isCancelled else { return }
                    let wasLive = frame != nil || retries > 0
                    frame = nil
                    if wasLive && retries < 2 && model.online && allowed {
                        retries += 1
                        reconnecting = true
                        try? await Task.sleep(for: .seconds(retries))
                    } else {
                        reconnecting = false
                        issue = error.localizedDescription
                        await model.closeScreen(viewer)
                        return
                    }
                }
            }
        }
    }
}

/// Keep pan and zoom when replacing a frame with another of the same aspect ratio.
private struct DesktopCanvas: UIViewRepresentable {
    let image: UIImage?
    let videoLayer: CALayer?
    let imageSize: CGSize
    @Binding var magnified: Bool
    let zoomRequest: Int
    let tap: () -> Void

    func makeUIView(context: Context) -> Canvas {
        let view = Canvas()
        view.lastRequest = zoomRequest
        view.delegate = view
        view.contentInsetAdjustmentBehavior = .never
        view.showsVerticalScrollIndicator = false
        view.showsHorizontalScrollIndicator = false
        view.bouncesZoom = true
        view.addSubview(view.picture)
        let twice = UITapGestureRecognizer(target: view, action: #selector(Canvas.doubleTap(_:)))
        twice.numberOfTapsRequired = 2
        let once = UITapGestureRecognizer(target: view, action: #selector(Canvas.singleTap))
        once.require(toFail: twice)
        view.addGestureRecognizer(once)
        view.addGestureRecognizer(twice)
        return view
    }

    func updateUIView(_ view: Canvas, context: Context) {
        view.onTap = tap
        view.onZoom = { magnified = $0 }
        view.picture.image = image
        view.imageSize = imageSize
        if view.videoLayer !== videoLayer {
            view.videoLayer?.removeFromSuperlayer()
            view.videoLayer = videoLayer
            if let videoLayer { view.picture.layer.addSublayer(videoLayer) }
        }
        view.fitIfNeeded()
        if view.lastRequest != zoomRequest {
            view.lastRequest = zoomRequest
            view.toggle(at: view.picture.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), from: view))
        }
    }

    final class Canvas: UIScrollView, UIScrollViewDelegate {
        let picture = UIImageView()
        var imageSize = CGSize.zero
        var videoLayer: CALayer?
        var lastRequest = 0
        var onTap: (() -> Void)?
        var onZoom: ((Bool) -> Void)?
        private var viewport = CGSize.zero
        private var ratio: CGFloat = 0
        var zoomed: Bool { zoomScale > 1.01 }

        override func layoutSubviews() {
            super.layoutSubviews()
            fitIfNeeded()
        }

        func fitIfNeeded() {
            guard imageSize.height > 0, bounds.width > 0, bounds.height > 0 else { return }
            let aspect = imageSize.width / imageSize.height
            guard viewport != bounds.size || abs(aspect - ratio) > 0.005 else { return }
            viewport = bounds.size
            ratio = aspect
            let old = zoomScale
            setZoomScale(1, animated: false)
            let w = min(bounds.width, bounds.height * aspect)
            picture.frame = CGRect(x: 0, y: 0, width: w, height: w / aspect)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            videoLayer?.frame = picture.bounds
            CATransaction.commit()
            contentSize = picture.bounds.size
            maximumZoomScale = 5
            centerImage()
            contentOffset = CGPoint(x: -contentInset.left, y: -contentInset.top)
            if old > 1.01 {
                setZoomScale(old, animated: false)
                contentOffset = CGPoint(x: (contentSize.width - bounds.width) / 2, y: (contentSize.height - bounds.height) / 2)
            }
        }

        private func centerImage() {
            let x = max(0, (bounds.width - picture.frame.width) / 2)
            let y = max(0, (bounds.height - picture.frame.height) / 2)
            let padding = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
            if contentInset != padding { contentInset = padding }
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }
        func scrollViewDidZoom(_ scrollView: UIScrollView) { centerImage() }
        func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
            onZoom?(zoomed)
        }
        @objc func singleTap() { onTap?() }
        @objc func doubleTap(_ gesture: UITapGestureRecognizer) {
            toggle(at: gesture.location(in: picture))
        }
        func toggle(at point: CGPoint) {
            if zoomed { setZoomScale(1, animated: true); return }
            let size = CGSize(width: bounds.width / 2.5, height: bounds.height / 2.5)
            zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                            width: size.width, height: size.height), animated: true)
        }
    }
}


private struct ModelList: View {
    @Environment(PhoneModel.self) private var model
    @State private var query = ""
    @State private var expanded: String?
    @State private var showUsage = false
    @State private var loading = false
    @State private var problem = ""
    @State private var refresh = 0
    @State private var lastRefresh = 0
    @State private var picking: String?
    private var selection: RemotePacket.TeamModel? { model.teamModel }

    var body: some View {
        ScrollViewReader { proxy in
            content
                .onChange(of: showUsage) {
                    if showUsage { withAnimation { proxy.scrollTo("token-summary", anchor: .top) } }
                }
        }
    }

    private var content: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(selection?.label ?? (model.online ? "正在读取团队设置…" : "Mac 离线"))
                            .font(.title3.bold()).textSelection(.enabled)
                        Spacer()
                        if model.switchingTeam { ProgressView().controlSize(.small) }
                        else if let selection {
                            Text("\(selection.count) 人 · " + (model.online ? "与 Mac 同步" : "上次同步"))
                                .font(.footnote).foregroundStyle(Color.fine)
                        }
                    }
                    if let count = selection?.pending, count > 0 {
                        Text("\(count) 人将在当前任务结束后切换").font(.footnote).foregroundStyle(Color.fine)
                    } else {
                        Text(model.online ? "点选模型，对所有在岗员工的后续任务生效。" : "连接 Mac 后可切换全员模型。")
                            .font(.footnote).foregroundStyle(Color.fine)
                    }
                }.padding(.vertical, 4)
                if !model.switchError.isEmpty {
                    Label(model.switchError, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(Color.orange)
                } else if !model.switchNotice.isEmpty {
                    Label(model.switchNotice, systemImage: "checkmark.circle.fill").font(.callout)
                        .foregroundStyle(Color(red: 0.21, green: 0.46, blue: 0.31))
                }
                if !problem.isEmpty { Text(problem).font(.callout) }
                if model.providers.reduce(0, { $0 + $1.options.count }) > 8 {
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass").foregroundStyle(Color.fine)
                        TextField("搜索模型", text: $query).autocorrectionDisabled().textInputAutocapitalization(.never)
                        if !query.isEmpty {
                            Button("清空", systemImage: "xmark.circle.fill") { query = "" }.labelStyle(.iconOnly)
                        }
                    }.padding(12).background(Color.tan.opacity(0.30), in: RoundedRectangle(cornerRadius: 13))
                }
                ForEach(model.providers) { provider in
                    let filtered = provider.options.filter {
                        query.isEmpty || ($0.name + $0.id + provider.name).localizedCaseInsensitiveContains(query)
                    }
                    if !filtered.isEmpty || query.isEmpty || provider.name.localizedCaseInsensitiveContains(query) {
                        card(provider, options: filtered)
                    }
                }
                if loading { ProgressView("更新模型与额度…").frame(maxWidth: .infinity) }
                else if model.providersRefreshing {
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text("正在读取最新额度…") }
                        .font(.footnote).foregroundStyle(Color.fine).frame(maxWidth: .infinity)
                }
                else {
                    Button("刷新模型与额度", systemImage: "arrow.clockwise") { refresh += 1 }
                        .font(.subheadline).frame(maxWidth: .infinity, minHeight: 44).disabled(!model.online)
                }
                if query.isEmpty {
                    VStack(spacing: 0) {
                        Divider()
                        Button {
                            UIApplication.shared.endTyping()
                            showUsage.toggle()
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "chart.bar")
                                Text("运营中心 · Token 统计")
                                Spacer()
                                Image(systemName: showUsage ? "chevron.down" : "chevron.right").font(.caption)
                            }
                            .font(.subheadline).foregroundStyle(Color.fine)
                            .frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityValue(showUsage ? "已展开" : "已折叠")
                        if showUsage { PhoneTokenTable().id(model.mac?.id) }
                    }.id("token-summary")
                }
            }.padding(16)
        }.scrollDismissesKeyboard(.immediately)
        .task(id: "\(model.online)-\(refresh)") {
            guard model.online else { loading = false; return }
            if refresh == 0 && model.recent(model.providerStamp) && !model.providers.isEmpty && selection != nil {
                loading = false
                return
            }
            loading = true
            problem = ""
            do {
                let manual = refresh != lastRefresh
                lastRefresh = refresh
                let reply = try await model.loadProviders(manual: manual)
                try Task.checkCancellation()
                if reply.teamModel == nil { problem = "请更新 Mac 版 Myteam 以同步全员模型。" }
            } catch { if !Task.isCancelled { problem = error.localizedDescription } }
            if !Task.isCancelled { loading = false }
        }
    }

    private func card(_ provider: RemotePacket.Provider, options: [RemotePacket.Option]) -> some View {
        let active = selection?.engine == provider.id
        let open = expanded == provider.id || !query.isEmpty
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if let logo = ToolBrand.logo(provider.id) {
                    Image(logo).resizable().interpolation(.high).frame(width: 26, height: 26)
                        .clipShape(RoundedRectangle(cornerRadius: 6)).accessibilityHidden(true)
                }
                Text(ToolBrand.title(provider)).font(.headline)
                if active { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.blueInk).accessibilityLabel("全员使用中") }
                Spacer()
                Text(provider.status).font(.footnote).foregroundStyle(provider.enabled ? Color.fine : .orange)
            }
            ForEach(provider.balances, id: \.self) { value in
                QuotaLine(value: value)
            }
            if provider.balances.isEmpty { Text("暂无额度读数").font(.subheadline).foregroundStyle(Color.fine) }
            if let updated = provider.updated { Text(updated).font(.caption).foregroundStyle(Color.fine) }
            Divider()
            HStack(spacing: 8) {
                pick(provider, nil, title: "\(ToolBrand.title(provider)) 默认")
                if !provider.options.isEmpty && query.isEmpty {
                    Button { expanded = open ? nil : provider.id } label: {
                        HStack(spacing: 6) {
                            Text(open ? "收起" : "更多模型")
                            Image(systemName: open ? "chevron.up" : "chevron.down").font(.caption)
                        }.font(.subheadline).frame(minHeight: 44).contentShape(Rectangle())
                    }
                }
            }
            if open {
                ForEach(options) { item in
                    pick(provider, item.id, title: item.name)
                }
            }
        }.paperPanel()
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(active ? Color.blueInk.opacity(0.42) : .clear, lineWidth: 1))
    }

    private func pick(_ provider: RemotePacket.Provider, _ id: String?, title: String) -> some View {
        let current = selection?.engine == provider.id && selection?.modelID == id
        let enabled = model.online && provider.enabled && (selection?.count ?? 0) > 0
        let key = provider.id + "/" + (id ?? "")
        let note = current ? "全员使用中" : !model.online ? "Mac 离线" : !provider.enabled ? provider.status
            : selection == nil ? "等待同步" : nil
        return Button {
            UIApplication.shared.endTyping()
            picking = key
            Task {
                await model.switchTeam(engine: provider.id, modelID: id)
                picking = nil
                if model.switchError.isEmpty { query = ""; expanded = nil }
            }
        } label: {
            HStack(spacing: 8) {
                if picking == key { ProgressView().controlSize(.small).frame(width: 20) }
                else {
                    Image(systemName: current ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(current ? Color.blueInk : Color.rule.opacity(0.65))
                }
                Text(title).font(.subheadline.weight(current ? .semibold : .regular)).multilineTextAlignment(.leading)
                Spacer(minLength: 4)
                if let note { Text(note).font(.caption).foregroundStyle(current ? Color.blueInk : Color.fine) }
            }.frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(!enabled || current || model.switchingTeam)
            .opacity(enabled || current ? 1 : 0.55)
            .accessibilityLabel("全员切换为 \(ToolBrand.title(provider)) \(title)")
            .accessibilityAddTraits(current ? .isSelected : [])
    }
}

/// A meter is shown only for a percentage actually reported by the Mac.
private struct QuotaLine: View {
    let value: String
    var body: some View {
        let parts = value.components(separatedBy: "  ·  ")
        let balance = parts[0].components(separatedBy: "  剩 ")
        VStack(alignment: .leading, spacing: 5) {
            if balance.count == 2, balance[1].hasSuffix("%"),
               let percent = Double(balance[1].dropLast()), (0...100).contains(percent) {
                HStack(spacing: 12) {
                    Text(balance[0]).font(.subheadline)
                    ProgressView(value: percent, total: 100).progressViewStyle(.linear)
                        .tint(percent <= 15 ? Color.orange : Color(red: 0.21, green: 0.46, blue: 0.31))
                        .accessibilityHidden(true)
                    Text("剩 \(balance[1])").font(.subheadline.weight(.medium)).monospacedDigit()
                }
                if parts.count > 1 { Text(parts.dropFirst().joined(separator: " · ")).font(.caption).foregroundStyle(Color.fine) }
            } else {
                Text(value).font(.subheadline).monospacedDigit()
            }
        }.accessibilityElement(children: .combine)
    }
}

/// Only open the statistics channel on demand. A change of Mac discards this view.
private struct PhoneTokenTable: View {
    typealias Row = RemotePacket.UsageRow
    @Environment(PhoneModel.self) private var model
    @State private var days = 7
    @State private var employee: Row?
    @State private var refresh = 0

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                if let employee {
                    Button { self.employee = nil } label: { Label("全员", systemImage: "chevron.left") }
                    Text(employee.name).font(.headline).lineLimit(1)
                } else {
                    Text("全员用量").font(.headline)
                }
                Spacer()
                Button("刷新", systemImage: "arrow.clockwise") { refresh += 1 }
                    .labelStyle(.iconOnly).frame(width: 44, height: 44).disabled(!model.online)
            }
            Picker("统计周期", selection: $days) {
                Text("今天").tag(1)
                Text("近 7 天").tag(7)
                Text("近 30 天").tag(30)
                Text("全部").tag(0)
            }.pickerStyle(.segmented)
            if model.online {
                PhoneTokenRows(days: days, employee: employee?.id) { employee = $0 }
                    .id("\(days)-\(employee?.id ?? "")-\(refresh)")
            } else {
                Text("连接 Mac 后可查看统计表。").foregroundStyle(Color.fine)
            }
        }.foregroundStyle(Color.ink)
    }
}

private struct PhoneTokenRows: View {
    typealias Row = RemotePacket.UsageRow
    @Environment(PhoneModel.self) private var model
    let days: Int
    let employee: String?
    let open: (Row) -> Void
    @State private var rows = [Row]()
    @State private var total: Row?
    @State private var cursor: String?
    @State private var more = false
    @State private var loading = true
    @State private var problem = ""

    private func sum(_ row: Row) -> String {
        guard let input = row.input, let output = row.output else { return "—" }
        return (input + output).formatted()
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            if let total {
                Text(total.unknown > 0 ? "已知用量" : "总用量").font(.caption).foregroundStyle(Color.fine)
                Text("\(sum(total)) Token").font(.title2.bold()).padding(.vertical, 4)
                Text("\(total.count) 次调用 · \(total.unknown) 次未知")
                Text("输入 \(total.input?.formatted() ?? "—") · 输出 \(total.output?.formatted() ?? "—")")
                Text("输入含缓存读取 \(total.cached?.formatted() ?? "—")，未知用量未计入合计。")
                    .font(.caption).foregroundStyle(Color.fine).padding(.top, 3).padding(.bottom, 16)
                if employee == nil {
                    columns("员工", "调用", "未知", "总 Token").foregroundStyle(Color.fine)
                } else {
                    Text("调用明细 · 按 Token 从高到低").foregroundStyle(Color.fine)
                }
            }
            ForEach(rows) { row in
                Divider()
                if let date = row.date {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(row.name).bold()
                        Text(date.formatted(date: .abbreviated, time: .standard) + (row.failed ? " · 未完成" : ""))
                            .foregroundStyle(Color.fine)
                        Text("输入 \(row.input?.formatted() ?? "—") · 其中缓存 \(row.cached?.formatted() ?? "—")")
                        HStack {
                            Text("输出 \(row.output?.formatted() ?? "—")")
                            Spacer()
                            Text("\(sum(row)) Token").bold()
                        }
                    }.padding(.vertical, 12)
                } else {
                    Button { open(row) } label: {
                        columns(row.name, String(row.count), String(row.unknown), sum(row))
                    }.buttonStyle(.plain).disabled(row.count == 0)
                }
            }
            if loading {
                ProgressView("读取用量…").padding()
            } else if !problem.isEmpty {
                Text(problem).foregroundStyle(Color.fine).padding(.vertical)
            } else if more {
                Button("查看更多") { cursor = rows.last?.id }.frame(maxWidth: .infinity, minHeight: 44)
            }
        }.font(.subheadline).monospacedDigit().padding(.bottom, 16)
        .task(id: cursor) {
            loading = true
            do {
                let query = RemotePacket("tokenUsage", member: employee, n: days, before: cursor)
                let packet = try await model.request(query, expecting: "tokenUsage")
                try Task.checkCancellation()
                guard let summary = packet.usageTotal, let page = packet.usageRows, packet.member == employee else {
                    throw ClientError("统计数据不完整，请刷新。")
                }
                let ids = Set(rows.map(\.id))
                rows.append(contentsOf: page.filter { !ids.contains($0.id) })
                total = summary
                more = packet.more == true && !page.isEmpty
            } catch { if !Task.isCancelled { problem = error.localizedDescription } }
            if !Task.isCancelled { loading = false }
        }
    }

    private func columns(_ name: String, _ count: String, _ unknown: String, _ tokens: String) -> some View {
        HStack(spacing: 4) {
            Text(name).frame(maxWidth: .infinity, alignment: .leading).lineLimit(2)
            Text(count).frame(width: 45, alignment: .trailing)
            Text(unknown).frame(width: 43, alignment: .trailing)
            Text(tokens).fontWeight(.semibold).frame(width: 102, alignment: .trailing)
            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(Color.fine).opacity(count == "调用" || count == "0" ? 0 : 1)
        }.lineLimit(1).minimumScaleFactor(0.75).frame(minHeight: 44).contentShape(Rectangle())
    }
}

import AVKit
import SwiftUI
import MyteamCore

/// AVKit owns the transport, scrubber, volume, keyboard shortcuts and native full screen.
struct InlineMoviePlayer: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.showsFullScreenToggleButton = true
        view.videoGravity = .resizeAspect
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: AVPlayerView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 480, height: 270))
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        view.player?.pause()
        view.player = nil
    }
}

struct ReplyMovie: View {
    enum Source {
        case project(URL, String?)
        case attachment(ChatAttachment, AppStore)

        @MainActor func load() async throws -> ChatMovie {
            switch self {
            case let .project(url, directory):
                return try await Task.detached {
                    guard let file = ProjectLocalFile.resolve(url, in: directory) else {
                        throw ClientError("视频不在当前项目内。")
                    }
                    return try ChatMovie(file: file)
                }.value
            case let .attachment(item, store):
                let file = try await store.previewFile(item)
                return try await Task.detached { try ChatMovie(attachment: file) }.value
            }
        }
    }

    private static weak var lastPlayer: AVPlayer?
    let source: Source
    let title: String
    var compact = false
    var report = false
    var reuse: (() -> Void)?
    @State private var movie: ChatMovie?
    @State private var cover: ChatMovie.Cover?
    @State private var player: AVPlayer?
    @State private var failed = false
    @State private var enlarged = false
    @State private var saveError = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let movie, let cover {
                let ratio = CGFloat(cover.image.width) / CGFloat(cover.image.height)
                let width: CGFloat = compact ? 112 : report ? min(840, max(240, ratio * 500)) : min(540, max(320, ratio * 360))
                Color.black
                    .aspectRatio(compact ? width / 66 : report ? max(0.48, min(2.8, ratio)) : max(0.85, min(2.4, ratio)), contentMode: .fit)
                    .overlay {
                        if let player, !compact {
                            InlineMoviePlayer(player: player)
                        } else {
                            Button {
                                let playback = AVPlayer(playerItem: AVPlayerItem(asset: movie.asset()))
                                Self.lastPlayer?.pause()
                                Self.lastPlayer = playback
                                player = playback
                                if compact { enlarged = true }
                                playback.play()
                            } label: {
                                poster(cover)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("播放视频 " + title)
                            .help(compact ? "预览视频，模型仅接收封面" : "播放视频")
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: compact ? 9 : 12))
                    .frame(maxWidth: width, alignment: .leading)
                if !compact {
                    HStack(spacing: 8) {
                        Text(verbatim: title).lineLimit(report ? nil : 1).truncationMode(.middle).help(title)
                        Button("另存为", systemImage: "square.and.arrow.down") {
                            saveError = false
                            let panel = NSSavePanel()
                            if case .attachment(let item, _) = source {
                                panel.nameFieldStringValue = item.name
                            } else { panel.nameFieldStringValue = movie.url.lastPathComponent }
                            guard panel.runModal() == .OK, let file = panel.url, file != movie.url else { return }
                            if case let .project(url, directory) = source,
                               ProjectLocalFile.resolve(url, in: directory) != movie.url {
                                saveError = true
                                return
                            }
                            Task {
                                do {
                                    try await Task.detached {
                                        try Data(contentsOf: movie.url, options: .mappedIfSafe).write(to: file, options: .atomic)
                                    }.value
                                } catch { saveError = true }
                            }
                        }.labelStyle(.iconOnly).help("另存原视频")
                        if let reuse, case let .attachment(item, store) = source {
                            Button("重新添加到草稿", systemImage: "plus.circle", action: reuse)
                                .labelStyle(.iconOnly).help("重新添加到草稿").disabled(store.attachments.contains(item))
                        }
                        if saveError { Text("保存失败") }
                    }.scaledFont(.caption).foregroundStyle(.secondary).frame(maxWidth: width, alignment: .leading)
                }
            } else if failed {
                Label(compact ? "无法预览" : title + " · 找不到项目视频或编码不受支持", systemImage: "video.slash")
                    .scaledFont(.caption).foregroundStyle(.secondary)
            } else {
                ProgressView().controlSize(.small).frame(width: compact ? 96 : 220, height: compact ? 66 : 124)
            }
        }
        .frame(width: compact ? 112 : nil, height: compact ? 66 : nil, alignment: .leading)
        .sheet(isPresented: $enlarged, onDismiss: stop) {
            if let player {
                VStack {
                    HStack {
                        Text(verbatim: title).lineLimit(report ? nil : 1)
                        Spacer()
                        Button("关闭") { enlarged = false }.keyboardShortcut(.cancelAction)
                    }
                    InlineMoviePlayer(player: player)
                }.padding().frame(width: 760, height: 500)
            }
        }
        .task {
            guard movie == nil else { return }
            do {
                let file = try await source.load()
                let poster = try await file.cover(maxPixels: compact ? 360 : report ? 1680 : 1080)
                try Task.checkCancellation()
                movie = file
                cover = poster
            } catch { if !Task.isCancelled { failed = true } }
        }
        .onDisappear { stop() }
    }

    private func stop() {
        player?.pause()
        player = nil
    }

    private func poster(_ cover: ChatMovie.Cover) -> some View {
        let seconds = Int(min(cover.seconds.rounded(.up), 359999))
        return Color.black
            .overlay { Image(decorative: cover.image, scale: 1).resizable().scaledToFit() }
            .overlay {
                Image(systemName: "play.fill").scaledFont(.system(size: compact ? 12 : 21))
                    .offset(x: 1).padding(compact ? 8 : 18).background(.black.opacity(0.6), in: Circle())
            }
            .overlay(alignment: compact ? .topLeading : .bottomTrailing) {
                Text(String(format: "%d:%02d", seconds / 60, seconds % 60))
                    .scaledFont(.system(size: compact ? 10 : 12, weight: .medium)).monospacedDigit()
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 5))
                    .padding(compact ? 3 : 9)
            }.foregroundStyle(.white).contentShape(Rectangle())
    }
}

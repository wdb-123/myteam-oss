import SwiftUI
import ImageIO
import UniformTypeIdentifiers

/// Only the editor and active portraits subscribe to a particular avatar.
@MainActor @Observable
final class AvatarMotion {
    private static var entries: [Int: AvatarMotion] = [:]
    static func forAvatar(_ id: Int) -> AvatarMotion {
        if let entry = entries[id] { return entry }
        let entry = AvatarMotion(id)
        entries[id] = entry
        return entry
    }

    private let key: String
    /// Imported by the user. Replaces the animation that comes with the avatar.
    private(set) var data: Data?
    @ObservationIgnored lazy var bundled = Portrait.resources.url(forResource: "work-\(id)", withExtension: "gif", subdirectory: "Motion").flatMap { try? Data(contentsOf: $0) }
    @ObservationIgnored private let id: Int
    private init(_ id: Int) {
        self.id = id
        key = "avatar.motion.\(id)"
        data = UserDefaults.standard.data(forKey: key)
    }

    func save(_ draft: Data) {
        data = draft.isEmpty ? nil : draft
        UserDefaults.standard.set(data, forKey: key)
    }

    static func read(_ url: URL) throws -> Data {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let limit = 512 * 1024
        guard let data = try file.read(upToCount: limit + 1), data.count <= limit,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.gif.identifier,
              CGImageSourceGetStatus(source) == .statusComplete,
              (2...48).contains(CGImageSourceGetCount(source)),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = info[kCGImagePropertyPixelWidth] as? Int,
              let h = info[kCGImagePropertyPixelHeight] as? Int,
              (1...192).contains(w), (1...192).contains(h),
              NSImage(data: data) != nil else {
            throw NSError(domain: "AvatarMotion", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "请选择完整的动态 GIF：不超过 512 KB、192 × 192 像素、2–48 帧。"
            ])
        }
        return data
    }
}

/// AppKit owns frame scheduling. Each view has its own playback cursor.
struct AnimatedPortrait: NSViewRepresentable {
    let data: Data
    final class Coordinator { var loaded: Data? }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView()
        view.imageScaling = .scaleProportionallyUpOrDown
        return view
    }
    func updateNSView(_ view: NSImageView, context: Context) {
        guard context.coordinator.loaded != data else { return }
        view.animates = false
        view.image = NSImage(data: data)
        view.animates = true
        context.coordinator.loaded = data
    }
    /// Without this the view takes the GIF's own size and the avatar is cropped.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSImageView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: nsView.intrinsicContentSize)
    }
    static func dismantleNSView(_ view: NSImageView, coordinator: Coordinator) {
        view.animates = false
        view.image = nil
    }
}

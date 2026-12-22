import AVFoundation
import ImageIO
import UniformTypeIdentifiers

/// Only self-contained local movies. A reference movie must never load another
/// file or go online while the chat is generating its cover.
public final class ChatMovie: Sendable {
    public static let extensions = ["mp4", "mov", "m4v"]
    public let url: URL
    private let temporary: URL?

    public init(file: URL) throws {
        guard file.isFileURL, Self.extensions.contains(file.pathExtension.lowercased()),
              (try file.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else {
            throw ClientError("找不到本地视频。")
        }
        url = file
        temporary = nil
    }

    public init(attachment: ChatFile) throws {
        let ext = (attachment.ref.name as NSString).pathExtension.lowercased()
        guard attachment.ref.video, Self.extensions.contains(ext) else { throw ClientError("附件不是视频。") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Myteam-video-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        temporary = directory
        url = directory.appendingPathComponent("clip." + ext)
        do { try attachment.bytes.write(to: url, options: .withoutOverwriting) }
        catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    deinit {
        if let temporary { try? FileManager.default.removeItem(at: temporary) }
    }

    public func asset() -> AVURLAsset {
        AVURLAsset(url: url, options: [
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
            AVURLAssetShouldSupportAliasDataReferencesKey: false
        ])
    }

    public struct Cover: Sendable {
        public let image: CGImage
        public let seconds: Double
    }

    public func cover(maxPixels: CGFloat = 960) async throws -> Cover {
        let asset = asset()
        let seconds = try await asset.load(.duration).seconds
        guard seconds.isFinite, seconds > 0, try await asset.load(.isPlayable),
              try await !asset.loadTracks(withMediaType: .video).isEmpty else {
            throw ClientError("没有可播放的视频轨。")
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixels, height: maxPixels)
        let time = CMTime(seconds: min(1, seconds * 0.1), preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.15, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = generator.requestedTimeToleranceBefore
        let image: CGImage
        do { image = try await generator.image(at: time).image }
        catch {
            try Task.checkCancellation()
            generator.requestedTimeToleranceAfter = .positiveInfinity
            image = try await generator.image(at: .zero).image
        }
        return Cover(image: image, seconds: seconds)
    }
}

extension ChatFile {
    /// The image transports understand JPEG/PNG only. Keep the animated original
    /// for local playback and send an explicitly labelled still to the model.
    public func modelImage() async throws -> Data? {
        let frame: CGImage
        if ref.video {
            let movie = try ChatMovie(attachment: self)
            frame = try await movie.cover(maxPixels: 1280).image
        } else if ref.motion == .gif {
            guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                  let first = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 1280
                  ] as CFDictionary) else { throw ClientError("无法读取 GIF 首帧。") }
            frame = first
        } else { return imageData }
        let buffer = NSMutableData()
        guard let output = CGImageDestinationCreateWithData(buffer, UTType.png.identifier as CFString, 1, nil) else {
            throw ClientError("无法生成预览图。")
        }
        CGImageDestinationAddImage(output, frame, nil)
        guard CGImageDestinationFinalize(output) else { throw ClientError("无法生成预览图。") }
        return buffer as Data
    }
}

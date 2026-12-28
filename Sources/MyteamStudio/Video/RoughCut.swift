@preconcurrency import AVFoundation
import CoreText
import Foundation
import MyteamCore
import QuartzCore

/// Evenly sample each clip (including a single long take) in selection order.
/// Aspect-fit and per-cut transforms preserve screen recordings and phone footage.
package enum RoughCut {
    /// A voice track, when given, replaces the clips' own sound and is cut to the film's length.
    /// Without one, cuts stay inside the parts of each clip that have sound.
    /// Returns the seconds each file plays.
    @discardableResult
    package static func export(_ files: [URL], seconds: Int, vertical: Bool, to url: URL, highlights: [Double] = [], pace: Double = 4,
                              voice: URL? = nil, cues: [StudioCue] = []) async throws -> [Double] {
        guard (1...12).contains(files.count), [12,30,60].contains(seconds), !FileManager.default.fileExists(atPath: url.path)
        else { throw ClientError("请选择 1–12 段素材，另存为一个新文件。") }
        let movie = AVMutableComposition()
        guard let video = movie.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let audio = movie.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw ClientError("不能创建剪辑轨道。") }
        let size = vertical ? CGSize(width: 720,height: 1280) : CGSize(width: 1280,height: 720)
        var instructions: [AVMutableVideoCompositionInstruction] = []
        var cursor = CMTime.zero
        var used = [Double](repeating: 0, count: files.count)
        for (index,file) in files.enumerated() {
            let source = AVURLAsset(url: file)
            guard let track = try await source.loadTracks(withMediaType: .video).first else { throw ClientError("没有视频轨：\(file.lastPathComponent)") }
            let sound = voice == nil ? try await source.loadTracks(withMediaType: .audio).first : nil
            let range = try await track.load(.timeRange)
            let duration = range.duration.seconds
            guard duration.isFinite, duration > 0.1 else { throw ClientError("无法读取素材时长。") }
            let transform = try await track.load(.preferredTransform)
            let bounds = CGRect(origin: .zero, size: try await track.load(.naturalSize)).applying(transform)
            let scale = min(size.width / bounds.width, size.height / bounds.height)
            let fit = transform.concatenating(CGAffineTransform(scaleX: scale, y: scale))
                .concatenating(CGAffineTransform(translationX: size.width/2 - bounds.midX*scale, y: size.height/2 - bounds.midY*scale))
            let spans = sound.flatMap { Audible.levels(of: source, track: $0) }.map { Audible.spans(levels: $0, duration: duration) } ?? []
            let usable = spans.isEmpty ? duration : Audible.length(spans)
            let budget = Double(seconds)/Double(files.count)
            let cuts = usable <= budget ? 1 : Int(ceil(budget/max(1,pace)))
            let length = min(budget,usable)/Double(cuts)
            func time(_ value: Double) -> CMTime { CMTime(seconds: value, preferredTimescale: 600) }
            for i in 0..<cuts {
                let base = usable * Double(i)/Double(cuts)
                let end = usable * Double(i+1)/Double(cuts)
                let marked = highlights.indices.contains(index) ? highlights[index]*duration : -1
                let center = marked < 0 || spans.isEmpty ? marked : Audible.effective(marked, in: spans)
                let focus = center >= base && center < end ? center : (base+end)/2
                let offset = max(base,min(end-length,focus-length/2))
                let part: CMTimeRange
                if let first = spans.first, let last = spans.last {
                    if cuts == 1 && usable <= budget {
                        // A short clip plays whole, minus the silence before and after.
                        part = CMTimeRange(start: range.start + time(first.lowerBound), duration: time(min(budget, last.upperBound - first.lowerBound)))
                    } else {
                        let point = Audible.real(offset, in: spans)
                        part = CMTimeRange(start: range.start + time(point.start), duration: time(min(length, point.room)))
                    }
                } else {
                    part = cuts == 1 && duration <= budget ? range : CMTimeRange(start: range.start + time(offset), duration: time(length))
                }
                guard part.duration.seconds > 0.05 else { continue }
                try video.insertTimeRange(part, of: track, at: cursor)
                used[index] += part.duration.seconds
                if let sound {
                    let available = part.intersection(try await sound.load(.timeRange))
                    if available.duration > .zero {
                        let position = cursor + (available.start - part.start)
                        if position > audio.timeRange.end { audio.insertEmptyTimeRange(CMTimeRange(start:audio.timeRange.end,end:position)) }
                        try audio.insertTimeRange(available, of:sound, at:position)
                    }
                }
                let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: video)
                layer.setTransform(fit, at:cursor)
                let segment = AVMutableVideoCompositionInstruction()
                segment.timeRange = CMTimeRange(start:cursor,duration:part.duration)
                segment.layerInstructions = [layer]
                instructions.append(segment)
                cursor = cursor + part.duration
            }
        }
        // Hold the narration asset until export ends: a track whose asset is released cannot be inserted (-12780).
        let spoken = voice.map { AVURLAsset(url: $0) }
        defer { withExtendedLifetime(spoken) {} }
        if let spoken {
            guard let narration = try await spoken.loadTracks(withMediaType: .audio).first else { throw ClientError("配音文件没有音轨。") }
            let range = try await narration.load(.timeRange)
            let length = CMTimeMinimum(range.duration, cursor)
            if length > .zero { try audio.insertTimeRange(CMTimeRange(start: range.start, duration: length), of: narration, at: .zero) }
        }
        if audio.segments.isEmpty { movie.removeTrack(audio) }
        let composition = AVMutableVideoComposition()
        composition.instructions = instructions
        composition.renderSize = size
        composition.frameDuration = CMTime(value:1,timescale:30)
        if !cues.isEmpty { composition.animationTool = subtitles(cues, size: size, until: cursor.seconds) }
        guard let job = AVAssetExportSession(asset:movie, presetName:AVAssetExportPresetHighestQuality) else { throw ClientError("无法创建导出任务。") }
        job.videoComposition = composition
        job.outputFileType = .mp4
        job.outputURL = url
        job.shouldOptimizeForNetworkUse = true
        await job.export()
        if let error = job.error { throw error }
        guard job.status == .completed else { throw ClientError("视频导出失败。") }
        return used
    }

    /// Burn subtitles in: one text layer per line, shown only during its time.
    private static func subtitles(_ cues: [StudioCue], size: CGSize, until end: Double) -> AVVideoCompositionCoreAnimationTool {
        let frame = CGRect(origin: .zero, size: size)
        let parent = CALayer(), film = CALayer()
        parent.frame = frame; film.frame = frame
        parent.addSublayer(film)
        let points = size.width < size.height ? 38.0 : 32.0
        let font = CTFontCreateWithName("PingFangSC-Semibold" as CFString, points, nil)
        for cue in cues where cue.start < end {
            let line = CATextLayer()
            line.string = cue.text
            line.font = font
            line.fontSize = points
            line.foregroundColor = CGColor(gray: 1, alpha: 1)
            line.backgroundColor = CGColor(gray: 0, alpha: 0.45)
            line.cornerRadius = 8
            line.alignmentMode = .center
            line.isWrapped = true
            line.contentsScale = 2
            line.frame = CGRect(x: 36, y: size.height * 0.07, width: size.width - 72, height: points * 2.6)
            line.opacity = 0
            let show = CABasicAnimation(keyPath: "opacity")
            show.fromValue = 1; show.toValue = 1
            show.beginTime = AVCoreAnimationBeginTimeAtZero + cue.start
            show.duration = min(cue.end, end) - cue.start
            show.isRemovedOnCompletion = true
            line.add(show, forKey: "show")
            parent.addSublayer(line)
        }
        return AVVideoCompositionCoreAnimationTool(postProcessingAsVideoLayer: film, in: parent)
    }
}

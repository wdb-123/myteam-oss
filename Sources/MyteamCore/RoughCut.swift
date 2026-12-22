@preconcurrency import AVFoundation
import Foundation

/// Evenly sample each clip (including a single long take) in selection order.
/// Aspect-fit and per-cut transforms preserve screen recordings and phone footage.
public enum RoughCut {
    public static func export(_ files: [URL], seconds: Int, vertical: Bool, to url: URL, highlights: [Double] = [], pace: Double = 4) async throws {
        guard (1...12).contains(files.count), [12,30,60].contains(seconds), !FileManager.default.fileExists(atPath: url.path)
        else { throw ClientError("请选择 1–12 段素材，另存为一个新文件。") }
        let movie = AVMutableComposition()
        guard let video = movie.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let audio = movie.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw ClientError("不能创建剪辑轨道。") }
        let size = vertical ? CGSize(width: 720,height: 1280) : CGSize(width: 1280,height: 720)
        var instructions: [AVMutableVideoCompositionInstruction] = []
        var cursor = CMTime.zero
        for (index,file) in files.enumerated() {
            let source = AVURLAsset(url: file)
            guard let track = try await source.loadTracks(withMediaType: .video).first else { throw ClientError("没有视频轨：\(file.lastPathComponent)") }
            let sound = try await source.loadTracks(withMediaType: .audio).first
            let range = try await track.load(.timeRange)
            let duration = range.duration.seconds
            guard duration.isFinite, duration > 0.1 else { throw ClientError("无法读取素材时长。") }
            let transform = try await track.load(.preferredTransform)
            let bounds = CGRect(origin: .zero, size: try await track.load(.naturalSize)).applying(transform)
            let scale = min(size.width / bounds.width, size.height / bounds.height)
            let fit = transform.concatenating(CGAffineTransform(scaleX: scale, y: scale))
                .concatenating(CGAffineTransform(translationX: size.width/2 - bounds.midX*scale, y: size.height/2 - bounds.midY*scale))
            let budget = Double(seconds)/Double(files.count)
            let cuts = duration <= budget ? 1 : Int(ceil(budget/max(1,pace)))
            let length = min(budget,duration)/Double(cuts)
            for i in 0..<cuts {
                let base = duration * Double(i)/Double(cuts)
                let end = duration * Double(i+1)/Double(cuts)
                let center = highlights.indices.contains(index) ? highlights[index]*duration : -1
                let focus = center >= base && center < end ? center : (base+end)/2
                let offset = max(base,min(end-length,focus-length/2))
                let part = cuts == 1 && duration <= budget ? range : CMTimeRange(start: range.start + CMTime(seconds:offset,preferredTimescale:600),
                                                                                    duration: CMTime(seconds:length,preferredTimescale:600))
                try video.insertTimeRange(part, of: track, at: cursor)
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
        if audio.segments.isEmpty { movie.removeTrack(audio) }
        let composition = AVMutableVideoComposition()
        composition.instructions = instructions
        composition.renderSize = size
        composition.frameDuration = CMTime(value:1,timescale:30)
        guard let job = AVAssetExportSession(asset:movie, presetName:AVAssetExportPresetHighestQuality) else { throw ClientError("无法创建导出任务。") }
        job.videoComposition = composition
        job.outputFileType = .mp4
        job.outputURL = url
        job.shouldOptimizeForNetworkUse = true
        await job.export()
        if let error = job.error { throw error }
        guard job.status == .completed else { throw ClientError("视频导出失败。") }
    }
}

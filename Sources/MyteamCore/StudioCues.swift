@preconcurrency import AVFoundation
import Foundation

/// One subtitle line on the film's own clock.
public struct StudioCue: Equatable, Sendable {
    public let start: Double
    public let end: Double
    public let text: String
    public init(start: Double, end: Double, text: String) { self.start = start; self.end = end; self.text = text }

    /// Lines from an .srt file, in order.
    public static func parse(srt: String) -> [StudioCue] {
        func seconds(_ stamp: Substring) -> Double? {
            let parts = stamp.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".").split(separator: ":")
            guard parts.count == 3, let h = Double(parts[0]), let m = Double(parts[1]), let s = Double(parts[2]) else { return nil }
            return h * 3600 + m * 60 + s
        }
        var cues: [StudioCue] = []
        for block in srt.replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n\n") {
            let lines = block.split(separator: "\n", omittingEmptySubsequences: true)
            guard let timing = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let ends = lines[timing].components(separatedBy: "-->")
            guard ends.count == 2, let start = seconds(Substring(ends[0])), let end = seconds(Substring(ends[1])), end > start else { continue }
            let text = lines[(timing + 1)...].joined(separator: " ").trimmingCharacters(in: .whitespaces)
            if !text.isEmpty { cues.append(StudioCue(start: start, end: end, text: text)) }
        }
        return cues
    }

    /// Without timings, spread the script's sentences over the narration by length.
    public static func spread(script: String, over seconds: Double) -> [StudioCue] {
        guard seconds > 0.5 else { return [] }
        let lines = script.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") && !$0.hasPrefix("标题：") && !$0.hasPrefix("文案：") }
        var sentences: [String] = []
        for line in lines {
            var current = ""
            for character in line {
                current.append(character)
                let breaks = "。！？；!?;".contains(character) || ("，,".contains(character) && current.count >= 14)
                if breaks || current.count >= 24 {
                    let piece = current.trimmingCharacters(in: CharacterSet(charactersIn: "，,。！？；!?; "))
                    if !piece.isEmpty { sentences.append(piece) }
                    current = ""
                }
            }
            let rest = current.trimmingCharacters(in: CharacterSet(charactersIn: "，,。！？；!?; "))
            if !rest.isEmpty { sentences.append(rest) }
        }
        let total = Double(sentences.reduce(0) { $0 + $1.count })
        guard total > 0 else { return [] }
        var clock = 0.0
        return sentences.map { sentence in
            let length = seconds * Double(sentence.count) / total
            defer { clock += length }
            return StudioCue(start: clock, end: clock + length, text: sentence)
        }
    }
}

/// One cut of the film: the source it came from and how long it plays.
public struct StudioShot: Equatable, Codable, Sendable {
    public let id: UUID
    public let seconds: Double
    public init(id: UUID, seconds: Double) { self.id = id; self.seconds = seconds }
}

/// Where a clip actually has sound, so cuts skip dead air at the ends and long pauses inside.
public enum Audible {
    /// Merge loud 0.1 s windows; gaps under 0.6 s stay, spans under 0.5 s are dropped.
    public static func spans(levels: [Float], window: Double = 0.1, duration: Double) -> [ClosedRange<Double>] {
        guard let peak = levels.max(), peak > 0.01 else { return [] }
        let threshold = max(0.008, peak * 0.1)
        var spans: [ClosedRange<Double>] = []
        for (i, level) in levels.enumerated() where level >= threshold {
            let start = Double(i) * window, end = start + window
            if let last = spans.last, start - last.upperBound <= 0.6 { spans[spans.count - 1] = last.lowerBound...end }
            else { spans.append(start...end) }
        }
        return spans.map { max(0, $0.lowerBound - 0.2)...min(duration, $0.upperBound + 0.2) }
            .filter { $0.upperBound - $0.lowerBound >= 0.5 }
    }

    /// Total audible time.
    public static func length(_ spans: [ClosedRange<Double>]) -> Double {
        spans.reduce(0) { $0 + $1.upperBound - $1.lowerBound }
    }

    /// Map a point on the audible-only clock to the clip's clock, with the room left in that span.
    public static func real(_ time: Double, in spans: [ClosedRange<Double>]) -> (start: Double, room: Double) {
        var left = max(0, time)
        for span in spans {
            let size = span.upperBound - span.lowerBound
            if left < size { return (span.lowerBound + left, size - left) }
            left -= size
        }
        guard let last = spans.last else { return (time, 0) }
        return (last.upperBound, 0)
    }

    /// Map a point on the clip's clock to the audible-only clock.
    public static func effective(_ time: Double, in spans: [ClosedRange<Double>]) -> Double {
        var passed = 0.0
        for span in spans {
            if time < span.lowerBound { return passed }
            if time <= span.upperBound { return passed + time - span.lowerBound }
            passed += span.upperBound - span.lowerBound
        }
        return passed
    }

    /// RMS loudness per window, read as 8 kHz mono. Nil when the track cannot be read.
    static func levels(of asset: AVAsset, track: AVAssetTrack, window: Double = 0.1) -> [Float]? {
        guard let reader = try? AVAssetReader(asset: asset) else { return nil }
        let rate = 8000.0
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }
        let size = Int(rate * window)
        var levels: [Float] = [], sum: Float = 0, count = 0
        while let buffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let bytes = CMBlockBufferGetDataLength(block)
            var samples = [Int16](repeating: 0, count: bytes / 2)
            guard CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: samples.count * 2, destination: &samples) == kCMBlockBufferNoErr else { continue }
            for sample in samples {
                let value = Float(sample) / 32768
                sum += value * value
                count += 1
                if count == size { levels.append((sum / Float(size)).squareRoot()); sum = 0; count = 0 }
            }
        }
        return reader.status == .completed ? levels : nil
    }
}

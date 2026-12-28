import CoreMedia
import VideoToolbox
import MyteamCore
import Foundation

/// The decoder produces immutable, retained CVPixelBuffers for the Metal view.
package struct VideoSurface: @unchecked Sendable {
    package let buffer: CVPixelBuffer
    package var width: Int { CVPixelBufferGetWidth(buffer) }
    package var height: Int { CVPixelBufferGetHeight(buffer) }
}

package enum DesktopImage: Sendable {
    case bitmap(DesktopFrame)
    case video(VideoSurface)
    package var width: Int {
        switch self { case .bitmap(let f): f.width; case .video(let f): f.width }
    }
    package var height: Int {
        switch self { case .bitmap(let f): f.height; case .video(let f): f.height }
    }
}

package final class DesktopVideo {
    private var session: VTDecompressionSession?
    private var format: CMVideoFormatDescription?
    private let stream: DesktopStream
    private let invalid = ClientError("H.264 视频格式无效，请重连或改用 VNC。")

    package init(_ stream: DesktopStream) throws {
        self.stream = stream
        try stream.startVideo()
    }

    deinit { if let session { VTDecompressionSessionInvalidate(session) } }

    private func configure(_ avcc: Data) throws {
        // The desktop encoder emits one SPS, one PPS, four-byte NAL lengths and no B frames.
        guard avcc.count >= 11, avcc[0] == 1, avcc[4] & 3 == 3, avcc[5] & 31 == 1 else { throw invalid }
        let sps = Int(avcc[6]) * 256 + Int(avcc[7])
        guard sps > 0, 11+sps <= avcc.count, avcc[8+sps] == 1 else { throw invalid }
        let pps = Int(avcc[9+sps]) * 256 + Int(avcc[10+sps])
        guard pps > 0, 11+sps+pps <= avcc.count else { throw invalid }
        var description: CMVideoFormatDescription?
        let status = avcc.withUnsafeBytes { bytes -> OSStatus in
            let base = bytes.bindMemory(to: UInt8.self).baseAddress!
            return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                allocator: nil, parameterSetCount: 2, parameterSetPointers: [base+8, base+11+sps],
                parameterSetSizes: [sps, pps], nalUnitHeaderLength: 4, formatDescriptionOut: &description)
        }
        guard status == noErr, let description else { throw invalid }
        let size = CMVideoFormatDescriptionGetDimensions(description)
        guard size.width == stream.desktopSize.width, size.height == stream.desktopSize.height else {
            throw ClientError("视频与远端桌面尺寸不一致，请切到单屏并重新连接。")
        }
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil
        let spec = [kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: true] as CFDictionary
        let attrs = [kCVPixelBufferMetalCompatibilityKey: true,
                     kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange] as CFDictionary
        let result = VTDecompressionSessionCreate(allocator: nil, formatDescription: description,
            decoderSpecification: spec, imageBufferAttributes: attrs, outputCallback: nil,
            decompressionSessionOut: &session)
        guard result == noErr, let session else { throw ClientError("此 Mac 无法启动 H.264 硬件解码，请选择 VNC。") }
        VTSessionSetProperty(session, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        format = description
    }

    // Without asynchronous/temporal processing flags, the callback completes before decode returns.
    private final class Output: @unchecked Sendable {
        var frame: VideoSurface?
    }

    package func next() throws -> VideoSurface {
        while true {
            let packet = try stream.videoPacket()
            if packet.configuration {
                try configure(packet.data)
                continue
            }
            guard let session, let format else { throw invalid }
            let length = packet.data.count
            var block: CMBlockBuffer?
            guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil,
                blockLength: length, blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
                dataLength: length, flags: 0, blockBufferOut: &block) == noErr, let block else { throw invalid }
            let copied = packet.data.withUnsafeBytes {
                CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block,
                    offsetIntoDestination: 0, dataLength: length)
            }
            var sample: CMSampleBuffer?
            guard copied == noErr, CMSampleBufferCreateReady(allocator: nil, dataBuffer: block,
                formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 0,
                sampleTimingArray: nil, sampleSizeEntryCount: 1, sampleSizeArray: [length],
                sampleBufferOut: &sample) == noErr, let sample else { throw invalid }
            let out = Output()
            let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample,
                flags: [], infoFlagsOut: nil) { code, _, pixel, _, _ in
                    if code == noErr, let pixel { out.frame = VideoSurface(buffer: pixel) }
                }
            guard status == noErr, let frame = out.frame else { throw invalid }
            return frame
        }
    }
}

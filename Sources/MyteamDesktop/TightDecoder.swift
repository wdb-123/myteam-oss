import Foundation
import MyteamCore
import zlib

/// RFB keeps the compressor dictionary between rectangles. zlib also retains the
/// address of z_stream, so it must remain stable until inflateEnd.
final class DesktopInflater {
    private let state = UnsafeMutablePointer<z_stream>.allocate(capacity: 1)
    private var started = false

    init() { state.initialize(to: z_stream()) }
    deinit {
        if started { inflateEnd(state) }
        state.deinitialize(count: 1)
        state.deallocate()
    }

    func decode(_ data: Data, size: Int) throws -> Data {
        let invalid = ClientError("无效的远程压缩数据。")
        guard !data.isEmpty, size > 0, size <= 64 * 1024 * 1024 else { throw invalid }
        if !started {
            guard inflateInit_(state, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw invalid }
            started = true
        }
        // One spare byte detects excess output and lets inflate consume the flush marker.
        var output = Data(count: size + 1)
        try data.withUnsafeBytes { input in
            try output.withUnsafeMutableBytes { dest in
                state.pointee.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: UInt8.self).baseAddress)
                state.pointee.avail_in = UInt32(input.count)
                state.pointee.next_out = dest.bindMemory(to: UInt8.self).baseAddress
                state.pointee.avail_out = UInt32(dest.count)
                defer { state.pointee.next_in = nil; state.pointee.next_out = nil }
                let result = inflate(state, Z_SYNC_FLUSH)
                guard result == Z_OK || result == Z_STREAM_END,
                      state.pointee.avail_in == 0, state.pointee.avail_out == 1 else { throw invalid }
                if result == Z_STREAM_END { inflateEnd(state); started = false }
            }
        }
        output.removeLast()
        return output
    }
}

/// Tight uses RGB triples with our negotiated 32-bit, depth-24 pixel format.
/// https://github.com/rfbproto/rfbproto/blob/master/rfbproto.rst#tight-encoding
final class TightDecoder {
    private var streams = (0..<4).map { _ in DesktopInflater() }
    private let invalid = ClientError("无效的 Tight 图像。")

    func decode(_ x: Int, _ y: Int, _ w: Int, _ h: Int, stride: Int, pixels: inout Data,
                number: (Int) throws -> Int, read: (Int) throws -> Data) throws {
        func length() throws -> Int {
            let a = try number(1)
            if a < 128 { return a }
            let b = try number(1)
            var n = (a & 127) | ((b & 127) << 7)
            if b >= 128 { n |= try number(1) << 14 }
            return n
        }
        let control = try number(1), mode = control >> 4
        for i in 0..<4 where control & (1 << i) != 0 { streams[i] = DesktopInflater() }
        if mode == 8 {
            let color = UInt32(try number(3))
            pixels.withUnsafeMutableBytes { bytes in
                let dest = bytes.bindMemory(to: UInt32.self).baseAddress!
                for row in y..<(y+h) { (dest + row*stride+x).update(repeating: color, count: w) }
            }
            return
        }
        guard mode < 8 else { throw invalid }
        let filter = mode & 4 == 0 ? 0 : try number(1)
        guard filter <= 2 else { throw invalid }
        var palette = [UInt32]()
        var rowBytes = w * 3
        if filter == 1 {
            let count = try number(1) + 1
            guard count >= 2 else { throw invalid }
            for _ in 0..<count { palette.append(UInt32(try number(3))) }
            rowBytes = count == 2 ? (w + 7) / 8 : w
        }
        let size = rowBytes * h
        let data = size < 12 ? try read(size) : try streams[mode & 3].decode(read(length()), size: size)
        try pixels.withUnsafeMutableBytes { dest in
            let target = dest.bindMemory(to: UInt32.self)
            try data.withUnsafeBytes { bytes in
                let src = bytes.bindMemory(to: UInt8.self)
                for row in 0..<h {
                    let start = (y+row)*stride+x
                    for col in 0..<w {
                        let at = start+col
                        if filter == 1 {
                            let index: Int
                            if palette.count == 2 {
                                index = Int(src[row*rowBytes+col/8] >> (7-col%8)) & 1
                            } else {
                                index = Int(src[row*rowBytes+col])
                                guard index < palette.count else { throw invalid }
                            }
                            target[at] = palette[index]
                        } else {
                            let pos = row*rowBytes+col*3
                            if filter == 0 {
                                target[at] = UInt32(src[pos]) << 16 | UInt32(src[pos+1]) << 8 | UInt32(src[pos+2])
                            } else {
                                var rgb: UInt32 = 0
                                for c in 0..<3 {
                                    let shift = 16-c*8
                                    let left = col == 0 ? 0 : Int(target[at-1] >> shift & 255)
                                    let above = row == 0 ? 0 : Int(target[at-stride] >> shift & 255)
                                    let corner = col == 0 || row == 0 ? 0 : Int(target[at-stride-1] >> shift & 255)
                                    let predicted = UInt8(clamping: left+above-corner)
                                    rgb |= UInt32(predicted &+ src[pos+c]) << shift
                                }
                                target[at] = rgb
                            }
                        }
                    }
                }
            }
        }
    }
}

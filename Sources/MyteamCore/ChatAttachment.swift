import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import CryptoKit

/// Only a small reference travels through the conversation, queue and retry record.
public struct ChatAttachment: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let image: Bool
    public enum Motion: String, Codable, Sendable { case gif, video }
    public let motion: Motion?
    public var video: Bool { motion == .video }
    public var visual: Bool { image || video }
    public let size: Int
    fileprivate let checksum: Data
    public var label: String {
        let ext = (name as NSString).pathExtension.lowercased()
        if video { return name + "（仅发送封面）" }
        if motion == .gif { return name + "（仅发送首帧）" }
        return !image && ["pdf", "docx"].contains(ext) ? name + "（提取文字）" : name
    }

    public static func validate(_ items: [Self]) throws {
        guard items.count <= 6, Set(items.map(\.id)).count == items.count,
              items.allSatisfy({ (1...($0.video ? 33_554_432 : 8_388_608)).contains($0.size) }),
              items.reduce(0, { $0 + $1.size }) <= 50_331_648,
              items.filter({ !$0.video }).reduce(0, { $0 + $1.size }) <= 16_777_216,
              items.filter({ !$0.visual }).reduce(0, { $0 + $1.size }) <= 131_072
        else { throw ClientError("最多 6 个不同附件，共 48 MB，非视频共 16 MB，文字合计不超过 128 KB。") }
    }
}

public struct ChatFile: Sendable {
    public let ref: ChatAttachment
    let bytes: Data

    init(ref: ChatAttachment, bytes: Data) throws {
        guard bytes.count == ref.size, Data(SHA256.hash(data: bytes)) == ref.checksum else {
            throw ClientError("附件校验失败，请重新添加。")
        }
        self.ref = ref
        self.bytes = bytes
    }

    public init(url: URL) throws {
        guard url.isFileURL, !url.hasDirectoryPath else { throw ClientError("请选择本地文件。") }
        let limit = ChatMovie.extensions.contains(url.pathExtension.lowercased()) ? 33_554_432 : 8_388_608
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize, size <= limit else {
            throw ClientError("视频限 32 MB，其他普通文件限 8 MB。")
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try self.init(name: url.lastPathComponent, data: handle.read(upToCount: limit + 1) ?? Data())
    }

    public init(name: String, data: Data) throws {
        let lower = name.lowercased()
        let movie = ChatMovie.extensions.contains((lower as NSString).pathExtension)
        guard !data.isEmpty, data.count <= (movie ? 33_554_432 : 8_388_608),
              !name.isEmpty, !name.contains("/"), name.rangeOfCharacter(from: .controlCharacters) == nil,
              lower != ".env", !lower.hasPrefix(".env."), !["auth.json","id_rsa","id_ed25519"].contains(lower),
              !["pem","key","p12","pfx"].contains((lower as NSString).pathExtension) else {
            throw ClientError("文件为空、超过大小限制 或可能是凭证，请检查后重新选择。")
        }
        let content: Data
        let image: Bool
        var motion: ChatAttachment.Motion?
        if movie {
            guard data.count >= 12, ["ftyp", "moov", "mdat", "wide", "free"].contains(
                String(decoding: data.dropFirst(4).prefix(4), as: UTF8.self)) else {
                throw ClientError("请选择有效的 MP4、MOV 或 M4V 视频。")
            }
            motion = .video
            image = false
            content = data
        } else if lower.hasSuffix(".docx") {
            image = false
            content = try DocxText.extract(data)
        } else if let source = CGImageSourceCreateWithData(data as CFData, nil),
           let type = CGImageSourceGetType(source) as String?, [UTType.png.identifier, UTType.jpeg.identifier, UTType.gif.identifier].contains(type) {
            guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString:Any],
                  let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
                  (1...16000).contains(w), (1...16000).contains(h), w * h <= 40_000_000,
                  CGImageSourceGetStatus(source) == .statusComplete else { throw ClientError("图片损坏或分辨率过大。") }
            content = data
            image = true
            if type == UTType.gif.identifier { motion = .gif }
        } else {
            image = false
            if lower.hasSuffix(".pdf") {
                guard let pdf = PDFDocument(data:data), !pdf.isLocked, pdf.pageCount <= 100,
                      let text = pdf.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw ClientError("PDF 加密、超过 100 页或无可提取文字，请改发页面截图。")
                }
                content = Data(text.utf8)
            } else {
                guard !data.contains(0), String(data:data, encoding:.utf8) != nil else {
                    throw ClientError("支持 Word（.docx）、文字型 PDF、PNG、JPEG、GIF、MP4、MOV、M4V、UTF-8 文本和源码。")
                }
                content = data
            }
        }
        bytes = content
        ref = ChatAttachment(id: UUID(), name: name, image: image, motion: motion, size: content.count, checksum: Data(SHA256.hash(data:content)))
        try ChatAttachment.validate([ref])
    }

    public var imageData: Data? { ref.image ? bytes : nil }
    public var movieData: Data? { ref.video ? bytes : nil }
}

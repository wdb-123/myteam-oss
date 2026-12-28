import Foundation
import CoreGraphics
import ImageIO
import MyteamCore

extension RemoteDocument {
    /// Preserve searchable text where practical. For graphics-heavy pages send
    /// one bounded, high-resolution JPEG instead of copying the PDF's resources.
    static func paperPreview(_ data: Data, index: Int) throws -> Self {
        guard let provider = CGDataProvider(data: data as CFData),
              let pdf = CGPDFDocument(provider), pdf.isUnlocked,
              index >= 0, index < pdf.numberOfPages, let page = pdf.page(at: index + 1) else {
            throw ClientError("无法读取该页，请在 Mac 确认 PDF 是否有效、已解锁。")
        }
        var size = page.getBoxRect(.cropBox).size
        if page.rotationAngle % 180 != 0 { size = CGSize(width: size.height, height: size.width) }
        let longest = max(size.width, size.height)
        guard longest.isFinite, longest <= 100_000, min(size.width, size.height) > 0 else {
            throw ClientError("论文页面尺寸无效。")
        }
        func draw(_ context: CGContext, in bounds: CGRect) {
            context.concatenate(page.getDrawingTransform(.cropBox, rect: bounds, rotate: 0, preserveAspectRatio: true))
            context.drawPDFPage(page)
        }
        let output = NSMutableData()
        var bounds = CGRect(origin: .zero, size: size)
        if let consumer = CGDataConsumer(data: output),
           let context = CGContext(consumer: consumer, mediaBox: &bounds, nil) {
            context.beginPDFPage(nil)
            draw(context, in: bounds)
            context.endPDFPage()
            context.closePDF()
            if output.length > 0, output.length <= 5 * RemotePacket.chunkSize {
                return Self(data: output as Data, filename: "page.pdf", attachments: [], paperPages: pdf.numberOfPages)
            }
        }
        let scale = 2200 / longest
        let w = max(1, Int((size.width * scale).rounded())), h = max(1, Int((size.height * scale).rounded()))
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw ClientError("Mac 无法生成此页。") }
        let frame = CGRect(x: 0, y: 0, width: w, height: h)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(frame)
        context.interpolationQuality = .high
        // Scale the logical page explicitly, including when the bitmap is larger.
        context.scaleBy(x: CGFloat(w) / size.width, y: CGFloat(h) / size.height)
        draw(context, in: bounds)
        guard let image = context.makeImage() else { throw ClientError("无法渲染论文。") }
        for quality in [0.86, 0.68, 0.48] {
            let bytes = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(bytes, "public.jpeg" as CFString, 1, nil) else { break }
            CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            if CGImageDestinationFinalize(dest), bytes.length <= 11 * RemotePacket.chunkSize || quality == 0.48 {
                return Self(data: bytes as Data, filename: "page.jpg", attachments: [], paperPages: pdf.numberOfPages)
            }
        }
        throw ClientError("无法生成论文预览。")
    }
}

import Foundation
import CoreText
import PDFKit
import CryptoKit

/// Coordinates are in the unrotated PDF page, with the origin at bottom left.
/// A paragraph never crosses a column boundary. Charts and equations stay in the source layer.
public enum PaperLayout {
    public struct Block: Sendable {
        public let text: String
        let rect: CGRect
        let lineHeight: CGFloat
        let heading: Bool
        let centered: Bool
    }
    public struct Failure: LocalizedError {
        public let errorDescription: String?
        public init(_ reason: String) { errorDescription = reason }
    }
    public static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format:"%02x",$0) }.joined()
    }
    public static func extract(_ data: Data) throws -> [[Block]] {
        guard let doc = PDFDocument(data:data), !doc.isLocked, doc.pageCount > 0 else { throw Failure("无法读取 PDF，请先检查原件。") }
        return try (0..<doc.pageCount).map { i in
            try Task.checkCancellation()
            guard let page = doc.page(at:i) else { throw Failure("第 \(i+1) 页无法读取。") }
            return blocks(page)
        }
    }
    private static func blocks(_ page: PDFPage) -> [Block] {
        let crop = page.bounds(for:.cropBox)
        guard page.rotation == 0, let selection = page.selection(for:crop) else { return [] }
        var result = [Block]()
        var group = [(box:CGRect, text:String)]()
        func flush() {
            guard let line = group.first else { return }
            defer { group.removeAll(keepingCapacity:true) }
            let box = group.reduce(line.box) { $0.union($1.box) }
            var str = ""
            for part in group {
                if str.last == "-", part.text.first?.isLowercase == true, !["vision-","action-","world-","non-","end-","memory-","history-","real-","task-"].contains(where: { str.lowercased().hasSuffix($0) }) { str.removeLast() }
                else if !str.isEmpty { str += " " }
                str += part.text
            }
            let title = line.box.height >= 15 && (box.width > crop.width*0.4 || abs(box.midX-crop.midX)<10) && box.midY > crop.minY + crop.height * 0.76
            let heading = title || str.range(of:#"(?i)^(abstract|keywords|summary|introduction|conclusion|references|acknowledg(e)?ments|appendix|discussion|results|methods|related work|[0-9]+(\.[0-9]+)*\.?\s+[A-Z][A-Za-z -]{2,80})$"#,options:.regularExpression) != nil
            let caption = str.range(of:#"^(Fig(ure)?\.?|Table|Algorithm)\s+[0-9IVX]"#,options:.regularExpression) != nil
            // Skip diagram labels, author lists, bibliography entries, and standalone maths.
            let words = str.split(whereSeparator: { $0.isWhitespace }).filter { $0.contains(where: { $0.isLetter }) }
            guard !(group.count == 1 && !heading && !caption && (line.box.height < 11 || str.first == "(" || (str.first?.isNumber == true && !str.contains(" ")))),
                  str.range(of:"[A-Za-z]{3}",options:.regularExpression) != nil,
                  heading || caption || (words.count >= 5 && (group.count > 1 || box.width > crop.width*0.22 && !(str.first?.isNumber == true && str.contains("University")))),
                  !str.hasPrefix("["), !str.contains("@"), !str.hasPrefix("http"),
                  !(str.filter({$0 == ","}).count >= 3 && box.minY > crop.minY+crop.height*0.74 && group.count <= 2 && str.range(of:"[a-z][0-9]",options:.regularExpression) != nil)
            else { return }
            result.append(Block(text:str, rect:box, lineHeight:line.box.height, heading:heading,
                                centered:title && abs(box.midX-crop.midX) < crop.width*0.08))
        }
        for item in selection.selectionsByLine() {
            let box = item.bounds(for:page).intersection(crop)
            let text = (item.string ?? "").split(whereSeparator: { $0.isWhitespace }).joined(separator:" ")
            guard !box.isNull, box.height >= 6, box.height <= 46, box.width > 8, !text.isEmpty else { flush();continue }
            if let prev = group.last, let first = group.first {
                let gap = prev.box.midY-box.midY, h = max(prev.box.height,box.height)
                let left = abs(first.box.minX-box.minX)
                let aligned = left <= 15 || (h >= 15 && abs(prev.box.midX-box.midX) < 6)
                let paragraph = !(h >= 15 && abs(prev.box.midX-box.midX) < 6) && box.minX - prev.box.minX > 6 && prev.text.last == "."
                if text.hasPrefix("•") || gap < h*0.57 || gap > h*(h >= 15 ? 1.52 : 1.42) || !aligned || paragraph ||
                    abs(prev.box.height-box.height) > 3 || box.minX >= prev.box.maxX ||
                    (prev.box.maxX-box.maxX > 44 && prev.text.last == ".") { flush() }
            }
            group.append((box,text))
        }
        flush()
        return result
    }

    public static func render(_ data:Data, blocks:[[Block]], translations:[[String]], facing:Bool = false) throws -> Data {
        guard let pdf = CGPDFDocument(CGDataProvider(data:data as CFData)!),
              pdf.numberOfPages == blocks.count, blocks.count == translations.count else { throw Failure("原件页数发生变化。") }
        let output = NSMutableData()
        guard let sink = CGDataConsumer(data:output), let ctx = CGContext(consumer:sink,mediaBox:nil,nil) else { throw Failure("不能创建译本。") }
        for i in blocks.indices {
            try Task.checkCancellation()
            guard let page = pdf.page(at:i+1), blocks[i].count == translations[i].count else { throw Failure("第 \(i+1) 页的段落不完整。") }
            let source = page.getBoxRect(.mediaBox)
            var sheet = source
            if facing { sheet.size.width *= 2 }
            ctx.beginPage(mediaBox:&sheet)
            if facing { ctx.drawPDFPage(page); ctx.translateBy(x:source.width,y:0) }
            ctx.drawPDFPage(page)
            ctx.setFillColor(CGColor(gray:1,alpha:1))
            for b in blocks[i] { ctx.fill(b.rect.insetBy(dx:-0.45,dy:0)) }
            for (b,text) in zip(blocks[i],translations[i]) {
                guard draw(text,in:b,context:ctx) else { throw Failure("第 \(i+1) 页有段落无法排入原位置，请重试。") }
            }
            ctx.endPage()
        }
        // closePDF writes the cross-reference table before the caller reads the bytes.
        ctx.closePDF()
        return output as Data
    }

    private static func draw(_ text:String,in b:Block,context ctx:CGContext) -> Bool {
        let rect = b.rect
        var alignment: CTTextAlignment = b.centered ? .center : b.heading ? .natural : .justified
        let initial = min(23,b.lineHeight * (b.centered ? 1.04 : b.heading ? 0.9 : 0.76))
        for step in 0...25 {
            let size = initial - CGFloat(step)*0.4
            if size < 4 { break }
            let font = CTFontCreateWithName((b.heading ? "PingFangSC-Semibold" : "SongtiSC-Regular") as CFString,size,nil)
            var spacing: CGFloat = rect.height > b.lineHeight*1.5 ? size * 0.13 : 0
            let style = withUnsafePointer(to:&alignment) { a in
                withUnsafePointer(to:&spacing) { s in
                    CTParagraphStyleCreate([
                        CTParagraphStyleSetting(spec:.alignment,valueSize:MemoryLayout<CTTextAlignment>.size,value:a),
                        CTParagraphStyleSetting(spec:.lineSpacingAdjustment,valueSize:MemoryLayout<CGFloat>.size,value:s)
                    ],2)
                }
            }
            let value = NSAttributedString(string:text,attributes:[
                .init(kCTFontAttributeName as String):font,
                .init(kCTForegroundColorAttributeName as String):CGColor(gray:0,alpha:1),
                .init(kCTParagraphStyleAttributeName as String):style])
            let setter = CTFramesetterCreateWithAttributedString(value)
            let frame = CTFramesetterCreateFrame(setter,CFRange(),CGPath(rect:rect,transform:nil),nil)
            guard CTFrameGetVisibleStringRange(frame).length == value.length, value.length > 0 else { continue }
            ctx.saveGState()
            ctx.clip(to:rect); ctx.textMatrix = .identity
            CTFrameDraw(frame,ctx)
            ctx.restoreGState()
            return true
        }
        return false
    }
}

extension PaperLayout {
    public static func decode(_ reply:String, for input:[String]) throws -> [String] {
        var json = reply.trimmingCharacters(in:.whitespacesAndNewlines)
        if json.hasPrefix("```"), json.hasSuffix("```") { json = json.components(separatedBy:"\n").dropFirst().dropLast().joined(separator:"\n") }
        guard let values = try? JSONDecoder().decode([String].self,from:Data(json.utf8)), values.count == input.count else {
            throw Failure("模型返回的段落数与原文不符，请继续翻译。")
        }
        let clean = values.map { $0.trimmingCharacters(in:.whitespacesAndNewlines) }
        for (value, original) in zip(clean,input) {
            guard !value.isEmpty, value.count <= max(90,original.count * 2),
                  original.count < 90 || value.range(of:"[一-龥]",options:.regularExpression) != nil else {
                throw Failure("模型返回空白、过长或未翻译的段落，请继续翻译。")
            }
        }
        return clean
    }
}

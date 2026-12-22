import Foundation

/// Read only the Word main story. Do not extract media, follow relationships or run fields.
final class DocxText: NSObject, XMLParserDelegate {
    private static let invalid = ClientError("无法读取 DOCX。请确认文档未加密、未损坏，或用 Word 另存为 .docx 后重试。")

    static func extract(_ data: Data) throws -> Data {
        guard data.starts(with: [0x50, 0x4b, 3, 4]) else { throw invalid }
        let xml = try documentXML(data)
        // WordprocessingML has no DTD. Reject declarations before parsing any entities.
        guard !xml.contains(0), xml.range(of: Data("<!DOCTYPE".utf8)) == nil else { throw invalid }
        let reader = DocxText()
        let parser = XMLParser(data: xml)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = reader
        guard parser.parse(), parser.parserError == nil, reader.hasBody else { throw invalid }
        let text = reader.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            throw ClientError("DOCX 正文没有可提取的文字。扫描件或图片请直接发截图。")
        }
        return Data(text.utf8)
    }

    private static func documentXML(_ data: Data) throws -> Data {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("myteam-docx-\(UUID())")
        try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: dir) }
        let file = dir.appendingPathComponent("input.docx")
        try data.write(to: file)
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-p", "-P", "", file.path, "word/document.xml"]
        process.environment = [:]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardOutput = pipe
        try process.run()
        let input = pipe.fileHandleForReading
        defer {
            try? input.close()
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }
        var xml = Data()
        while let chunk = try input.read(upToCount: 65536), !chunk.isEmpty {
            guard xml.count + chunk.count <= 16 * 1024 * 1024 else {
                throw ClientError("DOCX 正文结构过大，请拆分文档后再添加。")
            }
            xml.append(chunk)
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw invalid }
        return xml
    }

    private var text = ""
    private var hasBody = false
    private var inBody = false
    private var inText = false
    private var skipped = 0

    private func word(_ uri: String?) -> Bool {
        uri == "http://schemas.openxmlformats.org/wordprocessingml/2006/main" ||
        uri == "http://purl.oclc.org/ooxml/wordprocessingml/main"
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI uri: String?,
                qualifiedName: String?, attributes: [String: String]) {
        if skipped > 0 { skipped += 1; return }
        if name == "Fallback" && uri == "http://schemas.openxmlformats.org/markup-compatibility/2006" {
            skipped = 1
            return
        }
        guard word(uri) else { return }
        if name == "body" { inBody = true; hasBody = true }
        guard inBody else { return }
        switch name {
        case "del", "moveFrom": skipped = 1
        case "t": inText = true
        case "tab": text.append("\t")
        case "br", "cr": text.append("\n")
        case "noBreakHyphen": text.append("‑")
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inText && skipped == 0 { text.append(string) }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI uri: String?, qualifiedName: String?) {
        if skipped > 0 { skipped -= 1; return }
        guard inBody, word(uri) else { return }
        switch name {
        case "t": inText = false
        case "p": text.append("\n")
        case "tc":
            if text.last == "\n" { text.removeLast() }
            text.append("\t")
        case "tr":
            if text.last == "\t" { text.removeLast() }
            text.append("\n")
        case "body": inBody = false
        default: break
        }
    }
}

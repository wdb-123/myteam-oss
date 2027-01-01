import AppKit
import SwiftUI
import PDFKit
import MyteamCore

/// Page coordinates remain stable at any zoom. Markup is overlaid on the
/// in-memory document only. No write access to the original file is needed.
struct ReadingMark: Identifiable, Codable {
    var id = UUID()
    var page: Int
    var lines: [CGRect]
    var quote: String
    var text: String
}

@MainActor @Observable final class PaperSession: NSObject {
    private(set) var page = 1
    private(set) var count = 0
    private(set) var selection = ""
    private(set) var marks = [ReadingMark]()
    var error: String?
    @ObservationIgnored private weak var pdf: PDFView?
    @ObservationIgnored private var folder: URL?
    @ObservationIgnored private var highlights = [PDFAnnotation]()

    func connect(_ view: PDFView, notes: URL) {
        let center = NotificationCenter.default
        center.removeObserver(self)
        let previous = page
        pdf = view
        selection = ""; marks = []; highlights = []; error = nil
        folder = notes
        count = view.document?.pageCount ?? 0
        guard count > 0 else { error = "无法显示这份 PDF，请检查原件。"; return }
        do {
            if FileManager.default.fileExists(atPath: notes.path) {
                marks = try JSONDecoder().decode([ReadingMark].self, from: Data(contentsOf: notes))
            }
            render()
        } catch {
            folder = nil
            self.error = "批注文件无法读取，已保留原文件。"
        }
        center.addObserver(self, selector: #selector(updatePage), name: .PDFViewPageChanged, object: view)
        center.addObserver(self, selector: #selector(updateSelection), name: .PDFViewSelectionChanged, object: view)
        if previous > 1 { go(min(previous,count)) }
        updatePage()
        updateSelection()
    }

    @objc private func updatePage() {
        if let doc = pdf?.document, let current = pdf?.currentPage {
            let index = doc.index(for: current)
            if index < doc.pageCount { page = index + 1 }
        }
    }
    @objc private func updateSelection() {
        selection = String((pdf?.currentSelection?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(6000))
    }
    func go(_ number: Int) {
        if number > 0, number <= count, let p = pdf?.document?.page(at: number - 1) { pdf?.go(to: p) }
    }
    func zoom(_ step: Int) {
        if step == 0 { pdf?.autoScales = true }
        else if step > 0 { pdf?.zoomIn(nil) }
        else { pdf?.zoomOut(nil) }
    }
    func capture() -> ReadingMark {
        guard let doc = pdf?.document, let selected = pdf?.currentSelection,
              !selection.isEmpty, let first = selected.pages.first else {
            return ReadingMark(page: page, lines: [], quote: "", text: "")
        }
        let parts = selected.selectionsByLine().filter { $0.pages.first === first }
        let lines = parts.map { $0.bounds(for: first) }
        let quote = parts.compactMap(\.string).joined(separator: " ")
        return ReadingMark(page: doc.index(for: first) + 1, lines: lines,
                           quote: String((quote.isEmpty ? selection : quote).prefix(6000)), text: "")
    }
    var excerpt: String {
        if !selection.isEmpty { return "第 \(capture().page) 页起的选文\n\(selection)" }
        return "第 \(page) 页\n" + String((pdf?.currentPage?.string ?? "").prefix(6000))
    }
    func save(_ mark: ReadingMark, remove: Bool = false) -> Bool {
        guard let folder else { error = "批注暂不可写。"; return false }
        var next = marks.filter { $0.id != mark.id }
        if !remove { next.insert(mark, at: 0) }
        do {
            try FileManager.default.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(next).write(to: folder, options: .atomic)
            marks = next
            render()
            error = nil
            return true
        } catch { self.error = "保存失败，\(error.localizedDescription)"; return false }
    }
    private func render() {
        for annotation in highlights { annotation.page?.removeAnnotation(annotation) }
        highlights.removeAll()
        for mark in marks where (1...count).contains(mark.page) {
            guard let page = pdf?.document?.page(at: mark.page - 1) else { continue }
            for rect in mark.lines where !rect.isEmpty && !rect.isInfinite {
                let highlight = PDFAnnotation(bounds: rect, forType: .highlight, withProperties: nil)
                highlight.color = NSColor.systemYellow.withAlphaComponent(0.55)
                highlight.contents = mark.text
                page.addAnnotation(highlight)
                highlights.append(highlight)
            }
        }
    }
}

struct ReadingPDF: NSViewRepresentable {
    let url: URL
    let notes: URL
    let session: PaperSession
    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.displayMode = .singlePageContinuous
        view.backgroundColor = .clear
        view.document = PDFDocument(url: url)
        view.autoScales = true
        DispatchQueue.main.async { session.connect(view, notes: notes) }
        return view
    }
    func updateNSView(_ view: PDFView, context: Context) {}
}

import Foundation
import PDFKit

extension BoardSearchIndex {
    // Shared by the two serial warm lanes; allocated before either lane, but
    // only decodes on a real reconciliation. Never survives this warm request.
    final class IndexSnapshot {
        let bookKey: String
        let revision: String
        let files: BoardStore.JournalFiles?
        private var board: Board?
        // Positions belong to this single decoded Board, not a potentially repeated block ID.
        // Only complete, short PDFKit strings; no page images, OCR output or permissions.
        private struct PDFLocation: Hashable {
            let block: Int
            let page: Int
        }
        private var shortPDFText = [PDFLocation: String]()
        func rememberPDFText(_ text: String, block: Int, page: Int) {
            guard shortPDFText.count < 128, !text.isEmpty,
                  text.utf8.prefix(513).count <= 512 else { return }
            shortPDFText[PDFLocation(block: block, page: page)] = text
        }
        func pdfText(block: Int, page: Int) -> String? {
            shortPDFText[PDFLocation(block: block, page: page)]
        }
        init(bookKey: String, revision: String, files: BoardStore.JournalFiles?) {
            self.bookKey = bookKey
            self.revision = revision
            self.files = files
        }
        func load(_ book: Notebook) throws -> Board {
            if let board { return board }
            let saved = try book.store.load()
            board = saved
            return saved
        }
    }

    /// Cooperative background slices; the immutable PDF stays with the index actor.
    /// The caller still commits the entire matching revision, never a partial prefix.
    func backgroundPDFEntries(_ item: BoardBlock, capture: (snapshot: IndexSnapshot, block: Int)? = nil,
                              checkpoint: () async throws -> Void) async throws -> [Entry] {
        guard item.kind == .pdf else { return try Self.entries(Board(blocks: [item])) }
        var metadata = item
        metadata.data = nil
        var output = try Self.entries(Board(blocks: [metadata]))
        // Use the same copy-permission gate as all other text extraction.
        guard let pdf = try? Documents.extractionPDF(item.data) else { return output }
        let count = pdf.pageCount
        let center = CGPoint(x: item.frame.midX, y: item.frame.midY)
        var sliceStart = ContinuousClock.now
        var slicePages = 0
        for i in 0..<count {
            try Task.checkCancellation()
            if slicePages >= 8 || (slicePages > 0 && sliceStart.duration(to: .now) >= .milliseconds(20)) {
                try await checkpoint()
                try Task.checkCancellation()
                sliceStart = .now
                slicePages = 0
            }
            autoreleasepool {
                if let text = pdf.page(at: i)?.string, !text.isEmpty {
                    if let capture { capture.snapshot.rememberPDFText(text, block: capture.block, page: i) }
                    output.append(Entry(text: text, label: "PDF", point: center, block: item.id, page: i))
                }
            }
            slicePages += 1
        }
        return output
    }

    static func entries(_ board: Board, includeGraphFormulas: Bool = false) throws -> [Entry] {
        var output: [Entry] = []
        for item in board.blocks {
            try Task.checkCancellation()
            let center = CGPoint(x: item.frame.midX, y: item.frame.midY)
            func add(_ value: String, _ label: String, _ page: Int? = nil, recording: RecordingLocation? = nil,
                     isBlockTitle: Bool? = nil) {
                if !value.isEmpty {
                    output.append(Entry(text: value, label: label, point: center, block: item.id, page: page,
                                        localRecording: item.kind == .recording ? true : nil, recording: recording,
                                        isBlockTitle: isBlockTitle))
                }
            }
            add(item.title, searchText("名称"), isBlockTitle: true)
            for (number, note) in item.notes.sorted(by: { $0.key < $1.key }) {
                if (0..<100000).contains(number) { add(note, searchText("笔记"), number) }
            }
            switch item.kind {
            case .recording:
                if let audio = item.recording {
                    let transcript = searchText("录音文稿")
                    let summary = searchText("录音重点")
                    for cue in audio.transcript {
                        add(cue.display, transcript, recording: RecordingLocation(time: cue.time, summary: false))
                    }
                    for cue in audio.summary {
                        add(cue.display, summary, recording: RecordingLocation(time: cue.time, summary: true))
                    }
                }
            case .image:
                // This extractor is also used by the tutor and question intake. Only
                // the private on-device search index opts in to formula source text.
                if includeGraphFormulas, let graph = item.mathGraph {
                    for layer in graph.layers {
                        try Task.checkCancellation()
                        guard let formula = GraphFormulaLocation(layer) else { continue }
                        output.append(Entry(text: formula.searchableText, label: "图形公式", point: center,
                                            block: item.id, graphFormula: formula))
                    }
                }
            case .text: add(item.text, searchText("文字"))
            case .sheet:
                for (index, row) in item.rows.enumerated() { add(row.joined(separator: " · "), searchText("表格 · 行 %d", index + 1)) }
            case .pdf:
                if let pdf = try? Documents.extractionPDF(item.data) {
                    for i in 0..<pdf.pageCount {
                        try Task.checkCancellation()
                        autoreleasepool { add(pdf.page(at: i)?.string ?? "", "PDF", i) }
                    }
                }
            case .epub:
                let text: String
                if item.text.isEmpty, let data = item.data {
                    text = (try? DocumentPackage(data).book().pages.joined(separator: "\u{c}")) ?? ""
                } else { text = item.text }
                for (i, page) in text.components(separatedBy: "\u{c}").enumerated() where !page.hasPrefix("\u{2}") {
                    add(page, searchText("电子书"), i)
                }
            case .word, .presentation:
                if let data = item.data, let package = try? DocumentPackage(data) {
                    let pages = (try? package.officeText(slides: item.kind == .presentation)) ?? []
                    try Task.checkCancellation()
                    for (index, page) in pages.enumerated() { add(page, item.kind == .word ? "Word" : searchText("幻灯片 %d", index + 1)) }
                }
            default: break
            }
        }
        return output
    }
}

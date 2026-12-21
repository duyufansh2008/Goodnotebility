import XCTest
import PencilKit
import UIKit
@testable import MilesWrite

extension BoardTests {
    private func shelfBook() -> Notebook {
        Notebook(id: UUID(), name: "Synthetic", filename: store.url.lastPathComponent,
                 directory: store.url.deletingLastPathComponent())
    }

    func testShelfUsesFirstNotebookPageInsteadOfSavedScroll() async throws {
        let book = shelfBook()
        let worker = ShelfThumbnailWorker()
        var note = Board.notebook()
        note.pages?.sheets.append(.init())
        let y = NotePages.pitch + 60
        note.center = CGPoint(x: 120, y: y)
        let text = BoardBlock(kind: .text, frame: CGRect(x: 8, y: y, width: 200, height: 80), text: "Second page")
        note.blocks = [text]
        try store.save(note)
        let noCover = try await worker.image(for: book, dark: false)
        XCTAssertNil(noCover)
        note.blocks[0].frame.origin.y = 60
        try store.save(note)
        let newCover = try await worker.image(for: book, dark: false)
        let cover = try XCTUnwrap(newCover)
        XCTAssertLessThan(cover.size.width, cover.size.height)
        XCTAssertLessThanOrEqual(cover.size.height, 336)
    }

    func testShelfCarriesOnlyCertifiedBlankFirstPageAcrossLaterPageInk() async throws {
        let book = shelfBook(), worker = ShelfThumbnailWorker()
        var board = Board.notebook()
        var pages = try XCTUnwrap(board.pages)
        pages.sheets.append(contentsOf: (1..<20).map { _ in NotePages.Sheet() })
        board.pages = pages
        let base = try store.save(board), initial = try store.journalFiles()
        var witness: CGRect?
        let first = try ShelfCheckpoint.image(store, version: BoardFileVersion(book), dark: false) { witness = $0 }
        XCTAssertNil(first)
        XCTAssertEqual(witness, pages.frame(0))
        let old = try await worker.image(for: book, dark: false)
        XCTAssertNil(old)

        let session = UUID()
        func stroke(on index: Int) -> PKStroke {
            var ink = sample().strokes[0]
            let center = ink.renderBounds
            ink.transform = CGAffineTransform(translationX: pages.frame(index).midX - center.midX,
                                              y: pages.frame(index).midY - center.midY)
            return ink
        }
        func append(_ all: [PKStroke], new: PKStroke, previous: BoardStore.JournalFiles,
                    sequence: Int) throws -> NotebookChangeSet {
            try store.saveSuffix(all, zoom: 1, center: .zero, base: base, expected: previous)
            let next = try store.journalFiles()
            let region = try XCTUnwrap(NotebookChangeSet.Region.make([new.renderBounds], pages: pages))
            return .init(notebookID: book.id, url: store.url, session: session, sequence: sequence,
                         previousCheckpoint: base, contentRevision: sequence, commit:
                         .init(before: previous, after: next, checkpoint: base, scope: .appendedInk(region), center: .zero))
        }
        let last = stroke(on: 19), front = stroke(on: 0)
        let far = try append([last], new: last, previous: initial, sequence: 1)
        NotebookChangeSet.Ledger.shared.publish([far], at: store.url)
        let stillBlank = try await worker.image(for: book, dark: false)
        XCTAssertNil(stillBlank)
        let near = try append([last, front], new: front, previous: try XCTUnwrap(far.commit.after), sequence: 2)
        NotebookChangeSet.Ledger.shared.publish([far, near], at: store.url)
        let changed = try await worker.image(for: book, dark: false)
        XCTAssertNotNil(changed)
        var renamed = book
        renamed.name = "Different title"
        let same = try await worker.image(for: renamed, dark: false)
        XCTAssertTrue(try XCTUnwrap(changed) === XCTUnwrap(same))
    }

    func testShelfTracksJournalInkAndItsViewportWithoutOpeningAnEditor() async throws {
        let book = shelfBook(), worker = ShelfThumbnailWorker()
        let base = try store.save(Board(center: .zero))
        let empty = try await worker.image(for: book, dark: false)
        XCTAssertNil(empty)
        let center = CGPoint(x: 4086, y: 4100)
        try store.saveSuffix(sample().strokes, zoom: 2, center: center, base: base)
        let ink = try await worker.image(for: book, dark: false)
        XCTAssertNotNil(ink)
        try store.saveSuffix([], zoom: 1, center: .zero, base: UUID())
        let unrelated = try await worker.image(for: book, dark: false)
        XCTAssertNil(unrelated, "A suffix from another base must not provide the cover.")
    }

    func testShelfSkipsAudioAndRejectsLinkedCheckpoint() async throws {
        let book = shelfBook(), worker = ShelfThumbnailWorker()
        let tone = Data([0, 0, 0, 24]) + Data("ftypM4A ".utf8) + Data(repeating: 7, count: 2048)
        let recording = Recording(clips: [.init(duration: 1, audio: tone)])
        let area = CGRect(x: 4050, y: 4040, width: 260, height: 100)
        var board = Board(blocks: [BoardBlock(kind: .recording, frame: area, recording: recording)])
        try store.save(board)
        let hidden = try await worker.image(for: book, dark: false)
        XCTAssertNil(hidden)
        board.blocks += [BoardBlock(kind: .text, frame: area, text: "Saved note")]
        try store.save(board)
        try FileManager.default.removeItem(at: store.url.appendingPathExtension("audio"))
        let text = try await worker.image(for: book, dark: false)
        XCTAssertNotNil(text, "The preview must not even need the recording sidecar.")
        let link = store.url.deletingLastPathComponent().appending(path: "link.mwpk")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: store.url)
        var linked = book
        linked.filename = link.lastPathComponent
        do {
            _ = try await worker.image(for: linked, dark: false)
            XCTFail("A shelf preview must not follow a linked checkpoint.")
        } catch {}
    }

    func testShelfNeverExtractsCopyRestrictedPDF() async throws {
        let book = shelfBook(), worker = ShelfThumbnailWorker()
        let bounds = CGRect(x: 0, y: 0, width: 200, height: 280)
        func pdf(_ copy: Bool) -> Data {
            let format = UIGraphicsPDFRendererFormat()
            if !copy { format.documentInfo = [kCGPDFContextOwnerPassword as String: "fixture",
                                                kCGPDFContextAllowsCopying as String: false] }
            return UIGraphicsPDFRenderer(bounds: bounds, format: format).pdfData { renderer in
                renderer.beginPage()
                ("Study" as NSString).draw(at: .zero, withAttributes: [.font: UIFont.systemFont(ofSize: 16)])
            }
        }
        var note = Board.notebook()
        note.blocks = [BoardBlock(kind: .pdf, frame: bounds, data: pdf(false), pdfSizes: [bounds.size])]
        try store.save(note)
        let protected = try await worker.image(for: book, dark: false)
        XCTAssertNil(protected)
        var witness: CGRect?
        _ = try ShelfCheckpoint.image(store, version: BoardFileVersion(book), dark: false) { witness = $0 }
        XCTAssertNil(witness, "A restricted PDF is not a proven blank first page.")
        note.blocks[0].data = pdf(true)
        try store.save(note)
        let allowed = try await worker.image(for: book, dark: false)
        XCTAssertNotNil(allowed)
    }

    func testShelfAppearanceAndOversizedCheckpointNeverReuseOldImage() async throws {
        let book = shelfBook(), worker = ShelfThumbnailWorker()
        try store.save(Board(drawing: sample(), paper: .dots))
        let day = try await worker.image(for: book, dark: false)
        let night = try await worker.image(for: book, dark: true)
        XCTAssertNotEqual(try XCTUnwrap(day?.pngData()), try XCTUnwrap(night?.pngData()))
        let file = try FileHandle(forWritingTo: store.url)
        try file.truncate(atOffset: UInt64(ShelfCheckpoint.baseLimit + 1))
        try file.close()
        let tooLarge = try await worker.image(for: book, dark: true)
        XCTAssertNil(tooLarge)
    }
}

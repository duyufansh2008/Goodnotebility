import PDFKit
import PencilKit
import UIKit
import XCTest
@testable import MilesWrite

extension BoardTests {
    @MainActor
    func testSharedPDFOutlivesFirstNotebookAndBothLiveGenerationsOfItsPeer() throws {
        let fm = FileManager.default
        let root = store.url.deletingLastPathComponent()
        let workspace = root.appending(path: "shelf")
        let library = Library(root: workspace)
        let source = try library.appendRemote(Board(), title: "Source")
        let peer = library.current
        let box = CGRect(x: 0, y: 0, width: 320, height: 420)
        var bytes = UIGraphicsPDFRenderer(bounds: box).pdfData { context in
            context.beginPage()
            context.cgContext.fill(CGRect(x: 30, y: 40, width: 80, height: 20))
        }
        // Reach the sharing threshold without changing PDF object offsets.
        let trailer = try XCTUnwrap(bytes.range(of: Data("startxref".utf8), options: .backwards))
        let comment = "%" + String(repeating: "0", count: 62) + "\n"
        bytes.insert(contentsOf: String(repeating: comment, count: 16_384).utf8, at: trailer.lowerBound)
        XCTAssertEqual(try Documents.document(bytes).pageCount, 1)
        let original = BoardBlock(kind: .pdf, frame: box, data: bytes, pdfSizes: [box.size])
        let ink = sample().transformed(using: CGAffineTransform(translationX: -4000, y: -4000))
        let marked = BoardBlock(kind: .pdf, frame: box, data: bytes, pageInk: [0: ink.dataRepresentation()],
                                pdfSizes: [box.size])
        let pages = NotePages()
        try source.store.save(Board(drawing: sample(), blocks: [original]), sharePDF: true)
        let saved = try peer.store.saveRevision(Board(blocks: [marked], pages: pages), sharePDF: true)
        let files = try fm.contentsOfDirectory(at: peer.store.assetFolder, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 1)
        let asset = try XCTUnwrap(files.first)
        XCTAssertEqual(try Data(contentsOf: asset), bytes)
        let first = try source.store.load()
        XCTAssertTrue(first.hasSharedAssets)
        XCTAssertTrue(try source.store.loadPrevious().isSelfContained)
        let backup = try NotebookBackup.write(NotebookBackup.archive(first), to: root, title: "Source")

        // Only the synthetic source checkpoint leaves this workspace. Archiving
        // on the shelf would leave its shared reference in place.
        try fm.moveItem(at: source.store.url, to: root.appending(path: "detached.mwpk"))
        XCTAssertThrowsError(try source.store.load())
        let reopened = Library(root: workspace)
        XCTAssertEqual(reopened.current.id, peer.id)
        let active = reopened.current.store
        let live = try active.load()
        XCTAssertTrue(live.hasSharedAssets)
        XCTAssertEqual(live.blocks, [marked])
        try active.archiveAutosave(expected: saved.files)
        let history = try XCTUnwrap(reopened.revisions().first { $0.reason == "auto" })
        let replacement = BoardBlock(kind: .text, text: "First revision")
        let changed = try active.saveRevision(Board(blocks: [replacement], pages: pages),
                                              sharePDF: true, expected: saved.files)
        let previous = try active.loadPrevious()
        XCTAssertTrue(previous.hasSharedAssets)
        XCTAssertEqual(previous.blocks, [marked])
        XCTAssertEqual(previous.baseline, saved.checkpoint)

        // Rotate the rollback slot as well. Only automatic history now needs
        // the PDF in this workspace. Missing data must not publish a copy.
        let latest = BoardBlock(kind: .text, text: "Second revision")
        let current = try active.saveRevision(Board(blocks: [latest], pages: pages),
                                              sharePDF: true, expected: changed.files)
        let shelf = reopened.books
        let offline = root.appending(path: "offline")
        try fm.moveItem(at: asset, to: offline)
        XCTAssertEqual(try active.loadPrevious().blocks, [replacement])
        XCTAssertEqual(try active.load().blocks, [latest])
        XCTAssertThrowsError(try reopened.restore(history))
        XCTAssertEqual(reopened.books, shelf)
        XCTAssertEqual(try Library.index(at: workspace), shelf)

        let standalone = try NotebookBackup.read(backup)
        XCTAssertTrue(standalone.isSelfContained)
        try store.save(standalone, sharePDF: false)
        let imported = try store.load()
        XCTAssertEqual(imported.blocks, [original])
        XCTAssertEqual(imported.drawing.strokes.map { $0.path.count }, [12])
        XCTAssertNil(imported.pages)

        try fm.moveItem(at: offline, to: asset)
        let copy = try reopened.restore(history)
        XCTAssertFalse(shelf.contains { $0.id == copy.id })
        let restored = try copy.store.load()
        XCTAssertEqual(restored.pages, pages)
        XCTAssertEqual(restored.blocks, [marked])
        XCTAssertEqual(try PKDrawing(data: XCTUnwrap(restored.blocks.first?.pageInk?[0])).strokes.count, 1)
        XCTAssertEqual(reopened.current.id, peer.id)
        XCTAssertEqual(try active.journalFiles(), current.files)
        XCTAssertEqual(try active.load().blocks, [latest])
        XCTAssertFalse(fm.fileExists(atPath: source.store.url.path))
        XCTAssertEqual(try Data(contentsOf: asset), bytes)
    }
}

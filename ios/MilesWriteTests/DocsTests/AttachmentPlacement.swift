import PencilKit
import UIKit
import XCTest
@testable import MilesWrite

extension DocsTests {
    @MainActor
    func testPreviewRejectsPasteAndCancellingItDoesNotClearANewerOffer() {
        let imports = DeskImportState()
        let context = NotebookBackupTicket(book: UUID(), workspace: "guest", generation: 2)
        let selection = DeskFileImportSelection(context: context, canvas: "editor")
        let first = BoardBlock(kind: .pdf)
        let other = BoardBlock(kind: .pdf)
        var staged: BoardBlock? = first
        imports.offer = (first.id, selection)
        XCTAssertFalse(imports.acceptsPaste(staged: staged))
        imports.offer = (other.id, selection)
        imports.clearOffer(first.id, staged: &staged)
        XCTAssertNil(staged)
        XCTAssertEqual(imports.offer?.id, other.id)
        staged = other
        imports.clearOffer(first.id, staged: &staged)
        XCTAssertEqual(staged?.id, other.id)
        imports.clearOffer(other.id, staged: &staged)
        XCTAssertNil(imports.offer)
        XCTAssertNil(staged)
        XCTAssertTrue(imports.acceptsPaste(staged: staged))
        XCTAssertFalse(imports.acceptsPaste(staged: BoardBlock(kind: .image)))
        imports.selection = selection
        XCTAssertFalse(imports.acceptsPaste(staged: nil))
    }

    @MainActor
    func testAttachmentPreviewUsesTheChosenPaperPointAcrossRotationAndReopen() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = BoardStore(url: folder.appending(path: "handout.mwpk"))
        try store.save(.notebook())
        let board = CanvasController(store: store)
        board.view.frame = CGRect(x: 0, y: 0, width: 1376, height: 1032)
        board.view.layoutIfNeeded()
        if !board.ready { board.restore() }
        let pages = try XCTUnwrap(board.pages)
        let size = CGSize(width: 188, height: 118)
        let data = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: size)).pdfData { pdf in
            for _ in 0..<2 { pdf.beginPage() }
        }
        var item = try Documents.pdfForPlacement(named: "lesson.pdf", data: data).block
        let portrait = CGRect(x: -80, y: -60, width: 960, height: 1280)
        let landscape = CGRect(x: -160, y: -60, width: 1120, height: 840)
        let point = AttachmentPlacement.location(CGPoint(x: 1160, y: 1340),
            size: CGSize(width: 1200, height: 1600), viewport: portrait, zoom: 1.25)
        XCTAssertEqual(point, CGPoint(x: 848, y: 1012))
        let prepared = pages.fitted(item)
        let before = AttachmentPlacement.preview(prepared, target: point, viewport: portrait, pages: pages)
        let after = AttachmentPlacement.preview(prepared, target: point, viewport: landscape, pages: pages)
        XCTAssertEqual(before.frame, after.frame)
        XCTAssertEqual(after.frame.maxX, pages.frame(0).maxX)
        XCTAssertFalse(landscape.intersects(after.frame))
        let centered = AttachmentPlacement.preview(prepared, target: nil, viewport: landscape, pages: pages)
        XCTAssertEqual(centered.frame.midX, landscape.midX)
        XCTAssertEqual(centered.frame.midY, landscape.midY)
        let infinite = AttachmentPlacement.preview(item, target: point, viewport: landscape, pages: nil)
        XCTAssertEqual(infinite.frame.midX, point.x)
        XCTAssertEqual(infinite.frame.midY, point.y)
        XCTAssertTrue(board.blocks.isEmpty)

        let next = CGPoint(x: 753, y: 330)
        let preview = AttachmentPlacement.preview(prepared, target: next, viewport: landscape, pages: pages)
        item.center(at: next)
        XCTAssertTrue(board.placeStagedBlock(item, centerNew: false))
        XCTAssertEqual(board.blocks.first?.frame, preview.frame)
        board.undo()
        XCTAssertTrue(board.blocks.isEmpty)
        board.redo()
        board.save()
        XCTAssertEqual(board.status, .saved)
        let reopened = try store.load()
        XCTAssertEqual(reopened.blocks.map(\.id), [item.id])
        XCTAssertEqual(reopened.blocks.first?.frame, preview.frame)
        XCTAssertEqual(reopened.blocks.first?.data, data)
        XCTAssertEqual(reopened.pages?.sheets, pages.sheets)
    }

    @MainActor
    func testLargeHandoutPreviewMatchesFittingAtTheOriginalDropPoint() {
        let pages = NotePages()
        let source = CGSize(width: 900, height: 1280)
        var item = BoardBlock(kind: .pdf, frame: CGRect(origin: .zero, size: source),
                              pdfSizes: [source, source, source])
        let target = CGPoint(x: -70, y: NotePages.pitch + 80)
        let prepared = pages.fitted(item)
        let preview = AttachmentPlacement.preview(prepared, target: target, viewport: .zero, pages: pages)
        item.center(at: target)
        let actual = pages.fitted(item)
        XCTAssertEqual(preview.frame, actual.frame)
        XCTAssertEqual(preview.pdfSizes, actual.pdfSizes)
        XCTAssertEqual(pages.index(preview.frame.midY), 1)
        XCTAssertEqual(item.pdfSizes, [source, source, source])
    }
}

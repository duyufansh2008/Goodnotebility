import PencilKit
import UIKit
import XCTest
@testable import MilesWrite

extension PencilTests {
    @MainActor
    func testPaperPageArrowsMatchActualContactBarrierWithoutQueuingTurns() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "Lesson.mwpk")
        let store = BoardStore(url: url)
        var pages = NotePages()
        pages.sheets += [.init(pattern: .grid), .init(pattern: .lines)]
        var note = Board.notebook()
        note.pages = pages
        let first = mark(CGPoint(x: 80, y: 120), PKInk(.pen, color: .black))
        note.drawing = PKDrawing(strokes: [first])
        try store.save(note, sharePDF: false)
        let board = makeBoard(url)
        XCTAssertTrue(board.ready)
        let opening = board.drawing
        XCTAssertTrue(board.showPage(1, explicit: true))

        // These are the same static destination and observed ink values as the
        // previous/next buttons on a non-edge paper page.
        let arrow = NotePageArrowAvailability(ink: board.inkControls, hasDestination: true)
        let boundary = NotePageArrowAvailability(ink: board.inkControls, hasDestination: false)
        XCTAssertTrue(arrow.allowsTurning)
        XCTAssertEqual(arrow.hint, "")
        XCTAssertFalse(boundary.allowsTurning)
        XCTAssertEqual(boundary.hint, "")

        board.tools.penColor = "#FF0000"
        let pen = try XCTUnwrap(board.canvas.tool as? PKInkingTool)
        board.canvasViewDidBeginUsingTool(board.canvas)
        let point = CGPoint(x: 80 + board.inkOrigin.x, y: pages.frame(1).midY + board.inkOrigin.y)
        let second = mark(point, PKInk(pen.inkType, color: pen.color))
        board.canvas.drawing = PKDrawing(strokes: board.canvas.drawing.strokes + [second])
        board.canvasViewDrawingDidChange(board.canvas)
        XCTAssertTrue(board.inkBusy)
        XCTAssertTrue(board.inkControls.busy)
        XCTAssertFalse(arrow.allowsTurning)
        XCTAssertEqual(arrow.hint, CanvasInkControlState.HistoryBarrier.ink.hint)
        XCTAssertFalse(boundary.allowsTurning)
        XCTAssertEqual(boundary.hint, "")
        XCTAssertFalse(board.showPage(2, explicit: true))
        XCTAssertFalse(board.showPage(0, explicit: true))
        XCTAssertEqual(board.currentPage, 1)

        board.canvasViewDidEndUsingTool(board.canvas)
        try await board.waitForInkIdle()
        XCTAssertFalse(board.inkControls.busy)
        XCTAssertTrue(arrow.allowsTurning)
        XCTAssertEqual(arrow.hint, "")
        XCTAssertFalse(boundary.allowsTurning)
        XCTAssertEqual(boundary.hint, "")
        XCTAssertEqual(board.currentPage, 1, "Neither refused press may replay after pen lift.")

        // One new, explicit intent is required; it turns exactly one page.
        XCTAssertTrue(board.showPage(2, explicit: true))
        XCTAssertEqual(board.currentPage, 2)
        XCTAssertEqual(board.drawing.strokes.count, 2)
        XCTAssertTrue(BoardStore.hasPrefix(board.drawing.strokes, opening))
        board.save()
        XCTAssertEqual(board.status, .saved)
        let stored = try BoardStore(url: url).load()
        XCTAssertEqual(stored.pages, pages)
        XCTAssertEqual(stored.drawing.strokes.count, 2)
        XCTAssertTrue(BoardStore.hasPrefix(stored.drawing.strokes, opening))
        XCTAssertEqual(stored.drawing.strokes.last?.ink.color.inkHex, "#FF0000")
    }
}

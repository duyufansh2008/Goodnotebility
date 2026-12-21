import Combine
import PDFKit
import PencilKit
import UIKit
import XCTest
@testable import MilesWrite

extension PencilTests {
    @MainActor
    func testPagedLassoDoesNotRebindSelectionToUnselectedInk() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try BoardStore(url: url).save(.notebook())
        let c = makeBoard(url)
        let ink = PKInk(.pen, color: .black)
        let strokes = [10, 190, 500].map { mark(CGPoint(x: CGFloat($0), y: 100), ink) }
        c.replaceInk(PKDrawing(strokes: strokes))
        c.undoManager?.removeAllActions()
        c.selectInk([CGPoint(x: 1, y: 85), CGPoint(x: 205, y: 85),
                     CGPoint(x: 205, y: 115), CGPoint(x: 1, y: 115)].map {
            InkSample(point: $0, time: 0, force: 0.5, altitude: 1, azimuth: 0, roll: 0)
        })
        XCTAssertEqual(c.inkSelection?.strokes.count, 2)
        let before = c.drawing
        c.transformLasso(scale: 1.5, includeLabels: true)
        XCTAssertEqual(c.drawing.strokes.map(\.renderBounds), before.strokes.map(\.renderBounds))
        XCTAssertEqual(c.inkSelection?.strokes.count, 2)
        c.transformLasso(scale: 0.9, includeLabels: true)
        XCTAssertEqual(c.inkSelection?.strokes.count, 2)
        c.transformSelection(by: nil)
        XCTAssertEqual(c.drawing.strokes.map(\.renderBounds), [strokes[2].renderBounds])
        c.undo()
        XCTAssertTrue(c.drawing.strokes.contains { $0.renderBounds == strokes[2].renderBounds })
        c.redo()
        XCTAssertTrue(c.drawing.strokes.contains { $0.renderBounds == strokes[2].renderBounds })
        c.save()
        XCTAssertTrue(try BoardStore(url: url).load().drawing.strokes.contains { $0.renderBounds == strokes[2].renderBounds })
    }

    @MainActor
    private func lassoRectangle(_ c: CanvasController, _ rect: CGRect) {
        c.selectInk([CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                     CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)].map {
            InkSample(point: $0, time: 0, force: 0.5, altitude: 1, azimuth: 0, roll: 0)
        })
    }

    @MainActor
    func testMixedLassoEditsPublishAndUndoTogetherWithoutReordering() throws {
        let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let c = makeBoard(path)
        let store = BoardStore(url: path)
        let ink = PKInk(.pen, color: .black)
        let label = BoardBlock(kind: .text, frame: CGRect(x: 120, y: 120, width: 50, height: 20), text: "x")
        let outside = BoardBlock(kind: .text, frame: CGRect(x: 510, y: 120, width: 50, height: 20), text: "other")
        let second = BoardBlock(kind: .text, frame: CGRect(x: 180, y: 130, width: 45, height: 20), text: "y")
        for block in [label, outside, second] { c.change(block.id, to: block) }
        c.replaceInk(PKDrawing(strokes: [mark(CGPoint(x: 115, y: 140), ink),
                                         mark(CGPoint(x: 520, y: 150), ink),
                                         mark(CGPoint(x: 195, y: 155), ink)]))
        lassoRectangle(c, CGRect(x: 90, y: 110, width: 160, height: 60))
        XCTAssertEqual(c.inkSelection?.strokes.count, 2)
        XCTAssertTrue(c.hasLassoLabels)
        c.save()
        c.undoManager?.removeAllActions()
        let original = c.drawing
        let originalBlocks = c.blocks
        let initialRevision = c.savedContentRevision
        var publications = 0
        let observation = c.$blocks.dropFirst().sink { _ in publications += 1 }
        defer { observation.cancel() }
        c.transformLasso(angle: .pi / 12, includeLabels: true)
        let receipt = try XCTUnwrap(c.lastNotebookEdit)
        XCTAssertEqual(receipt.revision, initialRevision + 1)
        let moved = c.blocks
        XCTAssertEqual(moved.map(\.id), originalBlocks.map(\.id))
        XCTAssertNotEqual(moved[0], label)
        XCTAssertEqual(moved[1], outside)
        XCTAssertNotEqual(moved[2], second)
        XCTAssertEqual(c.drawing.strokes[1].renderBounds, original.strokes[1].renderBounds)
        XCTAssertEqual(publications, 1)
        XCTAssertEqual(c.inkSelection?.strokes.count, 2)
        XCTAssertTrue(c.hasLassoLabels)
        XCTAssertFalse(c.lastNotebookEditIsDurable)
        c.save()
        XCTAssertTrue(c.lastNotebookEditIsDurable)
        XCTAssertEqual(try store.load().blocks, moved)
        c.undo()
        XCTAssertNil(c.inkSelection)
        XCTAssertEqual(c.blocks, originalBlocks)
        XCTAssertTrue(BoardStore.hasPrefix(c.drawing.strokes, original))
        XCTAssertEqual(c.lastNotebookEdit?.id, receipt.id)
        XCTAssertEqual(c.lastNotebookEdit?.revision, receipt.revision + 1)
        c.redo()
        XCTAssertEqual(c.blocks, moved)
        XCTAssertEqual(c.lastNotebookEdit?.id, receipt.id)
        XCTAssertEqual(publications, 3)
    }

    @MainActor
    func testLassoUndoKeepsLaterPromotedSheetsAndReusesThemOnRedo() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let ink = PKInk(.pen, color: .black)
        var board = Board.notebook()
        board.pages?.sheets.append(.init())
        board.drawing = PKDrawing(strokes: [
            mark(CGPoint(x: 300, y: 250), ink),
            mark(CGPoint(x: 320, y: 2100), ink)
        ])
        try BoardStore(url: url).save(board)
        let c = makeBoard(url)
        let original = c.drawing
        c.undoManager?.removeAllActions()
        lassoRectangle(c, CGRect(x: 280, y: 230, width: 70, height: 1900))
        XCTAssertEqual(c.inkSelection?.strokes.count, 2)
        c.transformLasso(scale: 1.2, includeLabels: false)
        let transformed = c.drawing
        let receipt = try XCTUnwrap(c.lastNotebookEdit)
        XCTAssertEqual(c.pages?.sheets.count, 3)

        let nativeBeforeContact = c.canvas.drawing
        let stroke = mark(CGPoint(x: 340, y: 3 * NotePages.pitch + 140), ink)
        c.canvas.drawing = PKDrawing(strokes: nativeBeforeContact.strokes + [stroke])
        c.canvasViewDrawingDidChange(c.canvas)
        let retained = try XCTUnwrap(c.pages)
        XCTAssertEqual(retained.sheets.count, 4)
        // Match PencilKit's post-undo drawing without undoing the promoted sheet.
        c.canvas.drawing = nativeBeforeContact
        c.canvasViewDrawingDidChange(c.canvas)
        c.undo()
        XCTAssertTrue(BoardStore.hasPrefix(c.drawing.strokes, original))
        XCTAssertEqual(c.pages, retained)
        XCTAssertEqual(c.lastNotebookEdit?.id, receipt.id)
        c.redo()
        XCTAssertTrue(BoardStore.hasPrefix(c.drawing.strokes, transformed))
        XCTAssertEqual(c.pages, retained)
    }

    @MainActor
    func testLassoHittingPaperEdgeDoesNotMoveJustTheInkOrFitJustOneLabel() throws {
        let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        try BoardStore(url: path).save(.notebook())
        let c = makeBoard(path)
        let first = BoardBlock(kind: .text, frame: CGRect(x: 80, y: 80, width: 30, height: 20), text: "A")
        let edge = BoardBlock(kind: .text, frame: CGRect(x: 680, y: 80, width: 80, height: 20), text: "B")
        for block in [first, edge] { c.change(block.id, to: block) }
        c.replaceInk(PKDrawing(strokes: [mark(CGPoint(x: 60, y: 100), PKInk(.pen, color: .black))]))
        lassoRectangle(c, CGRect(x: 10, y: 20, width: 750, height: 140))
        XCTAssertTrue(c.hasLassoLabels)
        let before = c.drawing
        let paper = c.pages
        c.save()
        c.undoManager?.removeAllActions()
        c.transformLasso(scale: 1.07, includeLabels: true)
        XCTAssertTrue(BoardStore.hasPrefix(c.drawing.strokes, before))
        XCTAssertEqual(c.blocks, [first, edge])
        XCTAssertEqual(c.pages, paper)
        XCTAssertEqual(c.inkSelection?.strokes.count, 1)
        XCTAssertNil(c.lastNotebookEdit)
        XCTAssertEqual(c.status, .saved)
        XCTAssertFalse(c.undoManager?.canUndo == true)
    }
}

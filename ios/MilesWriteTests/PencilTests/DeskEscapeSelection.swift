import PencilKit
import UIKit
import XCTest
@testable import MilesWrite

extension PencilTests {
    // Infinite-canvas reads translate native coordinates back to the world
    // and can construct a fresh PKDrawing identity without changing a mark.
    // Equal length plus the storage layer's full ordered stroke comparison
    // checks every ink/path/transform/mask property, not just stroke count.
    private func assertSameDeskEscapeInk(_ actual: PKDrawing, _ expected: PKDrawing, line: UInt = #line) {
        XCTAssertEqual(actual.strokes.count, expected.strokes.count, line: line)
        XCTAssertTrue(BoardStore.hasPrefix(actual.strokes, expected),
                      "The complete ordered ink contents must be unchanged.", line: line)
    }

    @MainActor
    func testDeskEscapeWithoutASelectionKeepsWritingErasingAndTextTools() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let board = makeBoard(folder.appending(path: "Lesson.mwpk"))
        board.tools.style = "单线"
        board.tools.pen = 6
        board.tools.penColor = "#2266aa"
        board.tools.marker = 24
        board.tools.markerColor = "#66aa22"
        let history = board.history
        history.removeAllActions()
        history.groupsByEvent = false
        history.beginUndoGrouping()
        board.appendInk(mark(board.boardCenter, PKInk(.pen, color: .blue)))
        history.endUndoGrouping()
        let original = board.drawing
        XCTAssertEqual(original.strokes.count, 1)
        XCTAssertTrue(history.canUndo)
        XCTAssertFalse(history.canRedo)
        for tool in [Instrument.pen, .marker, .eraser, .text] {
            board.instrument = tool
            XCTAssertNil(board.selected)
            XCTAssertNil(board.inkSelection)
            XCTAssertFalse(board.hasDeskShortcutSelection, "\(tool)")
            let preference = board.tools.lastTool
            let revision = board.contentRevision
            let priorUndo = board.history.canUndo
            let priorRedo = board.history.canRedo
            // Unlike the canonical getter, the live native drawing must
            // not be replaced by this no-op. Keep its pre-command bytes too.
            let nativeBefore = board.canvas.drawing
            let nativeBytes = nativeBefore.dataRepresentation()
            // The same command used by the keyboard shortcut, even if a
            // previously registered action were delivered after deselection.
            board.cancelDeskShortcutSelection()
            XCTAssertEqual(board.instrument, tool)
            XCTAssertEqual(board.tools.lastTool, preference)
            XCTAssertEqual(board.tools.style, "单线")
            XCTAssertEqual(board.tools.pen, 6)
            XCTAssertEqual(board.tools.marker, 24)
            XCTAssertEqual(board.tools.penColor, "#2266aa")
            XCTAssertEqual(board.tools.markerColor, "#66aa22")
            XCTAssertEqual(board.contentRevision, revision)
            XCTAssertEqual(board.history.canUndo, priorUndo)
            XCTAssertEqual(board.history.canRedo, priorRedo)
            XCTAssertEqual(board.canvas.drawing, nativeBefore)
            XCTAssertEqual(board.canvas.drawing.dataRepresentation(), nativeBytes)
            assertSameDeskEscapeInk(board.drawing, original)
            if tool == .marker {
                XCTAssertEqual((board.canvas.tool as? PKInkingTool)?.inkType, .marker)
            } else if tool == .eraser {
                XCTAssertTrue(board.canvas.tool is PKEraserTool)
            }
        }
        // The sole prior ink edit is still the very next undo/redo, rather
        // than a spurious no-op selection command on the history stack.
        board.instrument = .pen
        board.undo()
        XCTAssertTrue(board.drawing.strokes.isEmpty)
        XCTAssertFalse(history.canUndo)
        XCTAssertTrue(history.canRedo)
        board.redo()
        assertSameDeskEscapeInk(board.drawing, original)
        XCTAssertTrue(history.canUndo)
        XCTAssertFalse(history.canRedo)
    }

    @MainActor
    func testDeskEscapeCancelsTheActualSelectionWithoutChangingInkOrUndo() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "Lesson.mwpk")
        let board = makeBoard(url)
        let block = BoardBlock(kind: .text, frame: CGRect(origin: board.boardCenter, size: CGSize(width: 160, height: 80)),
                               text: "Synthetic student note")
        board.apply(block, centerNew: false)
        let center = CGPoint(x: board.boardCenter.x - 90, y: board.boardCenter.y - 90)
        board.appendInk(mark(center, PKInk(.pen, color: .blue)))
        let original = board.drawing
        let blocks = board.blocks
        for tool in [Instrument.pen, .marker, .eraser] {
            board.instrument = tool
            board.selected = block.id
            XCTAssertTrue(board.hasDeskShortcutSelection)
            let revision = board.contentRevision
            let preference = board.tools.lastTool
            let priorUndo = board.history.canUndo
            let priorRedo = board.history.canRedo
            let nativeBefore = board.canvas.drawing
            board.cancelDeskShortcutSelection()
            XCTAssertNil(board.selected)
            XCTAssertFalse(board.hasDeskShortcutSelection)
            XCTAssertEqual(board.instrument, tool)
            XCTAssertEqual(board.tools.lastTool, preference)
            XCTAssertEqual(board.contentRevision, revision)
            XCTAssertEqual(board.history.canUndo, priorUndo)
            XCTAssertEqual(board.history.canRedo, priorRedo)
            XCTAssertEqual(board.canvas.drawing, nativeBefore)
            assertSameDeskEscapeInk(board.drawing, original)
        }

        // Move and Lasso are intentional selection modes; Esc still exits
        // them, and an actual native contact cannot be interrupted by Esc.
        board.instrument = .move
        board.selected = block.id
        board.cancelDeskShortcutSelection()
        XCTAssertNil(board.selected)
        XCTAssertEqual(board.instrument, .pen)
        board.instrument = .move
        XCTAssertTrue(board.hasDeskShortcutSelection)
        board.cancelDeskShortcutSelection()
        XCTAssertEqual(board.instrument, .pen)
        board.instrument = .lasso
        lassoRectangle(board, CGRect(x: center.x - 20, y: center.y - 20, width: 60, height: 60))
        XCTAssertNotNil(board.inkSelection)
        board.cancelDeskShortcutSelection()
        XCTAssertNil(board.inkSelection)
        XCTAssertEqual(board.instrument, .pen)

        board.instrument = .marker
        board.selected = block.id
        board.canvasViewDidBeginUsingTool(board.canvas)
        XCTAssertTrue(board.inkBusy)
        let nativeBeforeBusyEscape = board.canvas.drawing
        board.cancelDeskShortcutSelection()
        XCTAssertEqual(board.canvas.drawing, nativeBeforeBusyEscape)
        XCTAssertEqual(board.selected, block.id)
        XCTAssertEqual(board.instrument, .marker)
        board.canvasViewDidEndUsingTool(board.canvas)
        try await board.waitForInkIdle()
        board.cancelDeskShortcutSelection()
        XCTAssertNil(board.selected)
        XCTAssertEqual(board.instrument, .marker)
        assertSameDeskEscapeInk(board.drawing, original)
        XCTAssertEqual(board.blocks, blocks)
        board.save()
        XCTAssertEqual(board.status, .saved)
        let saved = try BoardStore(url: url).load()
        XCTAssertEqual(saved.blocks, blocks)
        XCTAssertEqual(saved.drawing.strokes.count, 1)
        XCTAssertTrue(BoardStore.hasPrefix(saved.drawing.strokes, original))
        XCTAssertEqual(saved.tools.lastTool, Instrument.marker.web)
    }
}

import Combine
import PDFKit
import PencilKit
import UIKit
import XCTest
@testable import MilesWrite

extension PencilTests {
    @MainActor
    func testLassoDeletionPreservesCanonicalInkAndHistoryOnDarkAndLightPaper() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }

        let leaf = CGSize(width: 120, height: 160)
        let bytes = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: leaf)).pdfData { context in
            context.beginPage()
            ("Lasso fixture" as NSString).draw(at: CGPoint(x: 10, y: 15),
                                                 withAttributes: [.font: UIFont.systemFont(ofSize: 12)])
        }
        let attachment = BoardBlock(kind: .pdf, frame: CGRect(x: 550, y: 640, width: leaf.width, height: leaf.height),
                                    data: bytes, mode: "single", pdfSizes: [leaf])
        let date = Date(timeIntervalSinceReferenceDate: 1)
        var selected = mark(CGPoint(x: 34, y: 82), PKInk(.pen, color: .black), date: date, seed: 301)
        selected.mask = UIBezierPath(rect: CGRect(x: 34, y: 77, width: 4, height: 10))
        let remainder = (0..<256).map { index in
            let point = CGPoint(x: 160 + (index % 16) * 22, y: 175 + (index / 16) * 25)
            return mark(point, PKInk(.pen, color: index.isMultiple(of: 2) ? .black : .red),
                        date: date, seed: UInt32(index + 1))
        }
        let slot = 90
        var source = remainder
        source.insert(selected, at: slot)

        for (file, paper, isDark) in [("Dark", Paper.dark, true), ("Light", Paper.plain, false)] {
            let store = BoardStore(url: directory.appending(path: file + ".mwpk"))
            var scene = Board.notebook()
            scene.paper = paper
            scene.blocks = [attachment]
            scene.drawing = PKDrawing(strokes: source)
            try store.save(scene, sharePDF: false)
            let c = makeBoard(store.url)
            XCTAssertTrue(c.ready)
            XCTAssertEqual(c.darkPaper, isDark)
            let history = try XCTUnwrap(c.undoManager)
            history.groupsByEvent = false
            history.removeAllActions()
            let original = c.drawing
            let originalPages = c.pages
            let originalBlocks = c.blocks
            XCTAssertEqual(originalBlocks.map(\.id), [attachment.id])
            XCTAssertEqual(originalBlocks.first?.frame, attachment.frame)
            XCTAssertEqual(originalBlocks.first?.data, bytes)
            let before = original.strokes
            XCTAssertEqual(before.count, source.count)
            guard before.indices.contains(slot), c.canvas.drawing.strokes.indices.contains(slot) else {
                XCTFail("The masked target must exist in both coordinate spaces.")
                return
            }
            XCTAssertNotNil(before[slot].mask)
            XCTAssertEqual(before[slot].randomSeed, 301)
            XCTAssertEqual(before[slot].ink.color.inkHex.lowercased(), "#000000")
            XCTAssertEqual(c.canvas.drawing.strokes[slot].ink.color.inkHex.lowercased(), isDark ? "#ffffff" : "#000000")
            XCTAssertEqual(c.canvas.drawing.strokes[1].ink.color.inkHex.lowercased(), "#ff0000")

            func verify(_ live: CanvasController, drawing: PKDrawing, line: UInt = #line) {
                let actual = live.drawing.strokes
                XCTAssertEqual(actual.count, drawing.strokes.count, line: line)
                XCTAssertTrue(BoardStore.hasPrefix(actual, drawing), "Order, transforms, color, paths and masks.", line: line)
                XCTAssertEqual(live.pages, originalPages, line: line)
                XCTAssertEqual(live.blocks, originalBlocks, line: line)
            }

            lassoRectangle(c, CGRect(x: 22, y: 66, width: 32, height: 32))
            XCTAssertEqual(c.inkSelection?.strokes.map(\.randomSeed), [301])
            XCTAssertNotNil(c.inkSelection?.strokes.first?.mask)
            XCTAssertEqual(c.inkSelection?.strokes.first?.ink.color.inkHex.lowercased(), "#000000")
            c.transformSelection(by: CGAffineTransform(translationX: -1000, y: 0))
            verify(c, drawing: original)
            XCTAssertEqual(c.inkSelection?.strokes.map(\.randomSeed), [301])
            XCTAssertFalse(history.canUndo)
            XCTAssertEqual(c.issue, "所选笔迹不能移出纸张")
            c.issue = nil

            let afterDelete = PKDrawing(strokes: before.enumerated().compactMap { $0.offset == slot ? nil : $0.element })
            history.beginUndoGrouping()
            #if DEBUG && targetEnvironment(simulator)
            // Count only conversions of the pre-edit drawing. Downstream
            // readers of the new drawing and undo have their own lifetimes.
            var beforeReads = [Bool]()
            c.pencilInput.observeCanonicalRead = { count, adapted in
                if count == before.count { beforeReads.append(adapted) }
            }
            #endif
            c.transformSelection(by: nil)
            #if DEBUG && targetEnvironment(simulator)
            c.pencilInput.observeCanonicalRead = nil
            XCTAssertEqual(beforeReads, [isDark], "Selection and undo must share the same pre-edit drawing.")
            #endif
            history.endUndoGrouping()
            XCTAssertNil(c.inkSelection)
            XCTAssertTrue(history.canUndo)
            verify(c, drawing: afterDelete)

            c.undo()
            verify(c, drawing: original)
            XCTAssertTrue(history.canRedo)
            c.redo()
            verify(c, drawing: afterDelete)
            c.undo()
            verify(c, drawing: original)
            XCTAssertFalse(history.canUndo)
            c.save()
            XCTAssertEqual(c.status, .saved)
            let reopened = makeBoard(store.url)
            XCTAssertTrue(reopened.ready)
            XCTAssertEqual(reopened.darkPaper, isDark)
            verify(reopened, drawing: original)
            XCTAssertEqual(reopened.blocks.first?.data, bytes)
        }
    }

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

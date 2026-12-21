import PDFKit
import PencilKit
import UIKit
import XCTest
@testable import MilesWrite

extension PencilTests {
    @MainActor
    func testPagedClipPreservesExactGeometryAndReinstallsDetachedMask() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try BoardStore(url: url).save(.notebook())
        let controller = makeBoard(url)
        let canvas = controller.canvas
        let pages = try XCTUnwrap(controller.pages)
        let mask = try XCTUnwrap(canvas.layer.mask as? CAShapeLayer)
        func checkClip() throws {
            let expected = CGMutablePath()
            let z = canvas.zoomScale
            for index in pages.visible(controller.visible) {
                expected.addRect(pages.frame(index).applying(CGAffineTransform(scaleX: z, y: z))
                    .offsetBy(dx: -canvas.contentOffset.x, dy: -canvas.contentOffset.y))
            }
            XCTAssertEqual(try XCTUnwrap(mask.path), expected)
            XCTAssertEqual(mask.frame, canvas.bounds)
        }
        let initial = try XCTUnwrap(mask.path)
        controller.scrollViewDidScroll(canvas)
        XCTAssertTrue(mask.path === initial)
        try checkClip()

        canvas.contentOffset.y += 19.375
        controller.scrollViewDidScroll(canvas)
        try checkClip()
        canvas.layer.mask = nil
        controller.scrollViewDidScroll(canvas)
        XCTAssertTrue(canvas.layer.mask === mask)
        try checkClip()

        controller.setZoom((canvas.bounds.width + 128) / NotePages.size.width)
        let width = canvas.contentSize.width - canvas.bounds.width
        XCTAssertGreaterThan(width, 0)
        canvas.contentOffset.x = width / 3 + 0.125
        controller.scrollViewDidScroll(canvas)
        try checkClip()
        let horizontal = try XCTUnwrap(mask.path)
        controller.scrollViewDidScroll(canvas)
        XCTAssertTrue(mask.path === horizontal)
    }

    @MainActor
    func testPagedNotebookRoundTripAndSparePaper() throws {
        var scene = Board.notebook()
        var pages = try XCTUnwrap(scene.pages)
        XCTAssertEqual(pages.count, 2)
        XCTAssertEqual(NotePages.fit(CGSize(width: 1280, height: 960)) * NotePages.size.width, 832, accuracy: 0.01)
        let ink = PKInk(.pen, color: .black)
        XCTAssertNil(pages.bounded(mark(CGPoint(x: 100, y: NotePages.size.height + 5), ink)))
        pages.sheets.append(.init(pattern: .grid))
        scene.pages = pages
        scene.drawing = PKDrawing(strokes: [mark(CGPoint(x: 30, y: 60 + NotePages.pitch), ink)])
        scene.blocks = [BoardBlock(kind: .text, frame: CGRect(x: 80, y: NotePages.pitch + 120, width: 100, height: 80), text: "B")]
        let moved = pages.reordered(scene, into: Array(pages.sheets.reversed()))
        let loaded = try BoardStore.readBackup(BoardStore.encode(moved))
        XCTAssertEqual(loaded.pages?.pattern(0), .grid)
        XCTAssertEqual(loaded.blocks.first?.frame.minY, 120)
        XCTAssertEqual(loaded.drawing.bounds.midY, scene.drawing.bounds.midY - NotePages.pitch, accuracy: 1)
        let layout = try XCTUnwrap(loaded.pages)
        let pdf = try Documents.document(NoteRenderer(loaded, pages: layout).pdf())
        XCTAssertEqual(pdf.pageCount, 2)
        XCTAssertEqual(layout.count, 3)
        let record = try WebBoard.export(loaded, visible: .zero)
        XCTAssertEqual(try WebBoard.read(record, viewport: .zero).pages, layout)
        XCTAssertThrowsError(try BoardStore.readBackup(record))
        XCTAssertNil(try BoardStore.readBackup(BoardStore.encode(Board())).pages)
    }

    @MainActor
    func testContinuePageUsesItsSourcePaperPreservesContentAndRestoresOriginalIDs() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        var board = Board.notebook()
        var pages = try XCTUnwrap(board.pages)
        pages.sheets[0].pattern = .lines
        pages.sheets.append(.init(pattern: .grid))
        board.pages = pages
        board.blocks = [BoardBlock(kind: .text, frame: CGRect(x: 40, y: NotePages.pitch + 60, width: 110, height: 50), text: "B")]
        try BoardStore(url: url).save(board)
        let c = makeBoard(url)
        let original = c.scene
        c.undoManager?.removeAllActions()
        XCTAssertTrue(c.applyPageListAction(.insertAfter(pages.sheets[0].id)))
        let next = try XCTUnwrap(c.pages)
        XCTAssertEqual(next.sheets.map(\.pattern), [.lines, .lines, .grid])
        XCTAssertEqual(next.sheets[0].id, pages.sheets[0].id)
        XCTAssertEqual(next.sheets[2].id, pages.sheets[1].id)
        XCTAssertNotEqual(next.sheets[1].id, pages.sheets[0].id)
        XCTAssertEqual(c.blocks.first?.id, original.blocks.first?.id)
        XCTAssertEqual(next.index(try XCTUnwrap(c.blocks.first).frame.midY), 2)
        c.undo()
        XCTAssertEqual(c.pages, original.pages)
        XCTAssertEqual(c.blocks, original.blocks)
        c.redo()
        XCTAssertEqual(c.pages, next)
        XCTAssertTrue(c.showPage(next.sheets.count, explicit: true)) // virtual trailing writing surface
        XCTAssertEqual(c.currentPage, next.sheets.count)
        XCTAssertTrue(c.applyPageListAction(.insertAfter(nil)))
        XCTAssertEqual(c.pages?.sheets.last?.pattern, .grid)
        c.setPattern(.blank)
        XCTAssertEqual(c.pages?.sheets.last?.pattern, .blank)
    }

    @MainActor
    func testTallSplitWindowKeepsTheChosenMiddleAndReservePageWithoutChangingZoom() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        var board = Board.notebook()
        var pages = try XCTUnwrap(board.pages)
        pages.sheets += [.init(pattern: .grid), .init(pattern: .lines), .init(pattern: .dots)]
        board.pages = pages
        try BoardStore(url: url).save(board)
        let c = makeBoard(url)
        c.view.frame = CGRect(x: 0, y: 0, width: 320, height: 1180)
        c.view.setNeedsLayout()
        c.view.layoutIfNeeded()
        let fit = NotePages.fit(c.canvas.bounds.size)
        c.setZoom(fit)
        XCTAssertEqual(c.canvas.zoomScale, fit, accuracy: 0.001)
        for index in [1, 0, pages.sheets.count] {
            XCTAssertTrue(c.showPage(index, explicit: true))
            XCTAssertEqual(c.currentPage, index)
            XCTAssertTrue(c.visible.intersects(pages.frame(index)))
            c.view.setNeedsLayout()
            c.view.layoutIfNeeded()
            XCTAssertEqual(c.currentPage, index)
            XCTAssertEqual(c.canvas.zoomScale, fit, accuracy: 0.001)
        }
        XCTAssertTrue(c.applyPageListAction(.insertAfter(nil)))
        XCTAssertEqual(c.pages?.sheets.last?.pattern, .dots)
        XCTAssertEqual(c.currentPage, pages.sheets.count)
        // Scrolling, rather than selecting another row, returns to viewport-based ownership.
        c.canvas.setContentOffset(CGPoint(x: c.canvas.contentOffset.x, y: 100), animated: false)
        c.scrollViewDidScroll(c.canvas)
        let live = try XCTUnwrap(c.pages)
        XCTAssertEqual(c.currentPage, live.index(c.visible.midY))
    }

    @MainActor
    func testRefusedPageActionsKeepTheSameNativeEditorAndMarkedTextWithoutPageUndo() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try BoardStore(url: url).save(Board.notebook())
        let c = makeBoard(url)
        let pages = try XCTUnwrap(c.pages)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let prior = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = c
        window.makeKeyAndVisible()
        defer { window.isHidden = true; prior?.makeKey() }
        window.layoutIfNeeded()
        c.instrument = .text
        c.beginCanvasText(at: CGPoint(x: pages.frame(0).midX, y: pages.frame(0).midY))
        let input = try XCTUnwrap(c.view.subviews.flatMap(\.subviews).first {
            $0.accessibilityIdentifier == "canvas-editor"
        } as? UITextView)
        let host = try XCTUnwrap(input.superview)
        XCTAssertTrue(host.superview === c.view)
        XCTAssertTrue(input.isFirstResponder)
        c.undoManager?.removeAllActions()
        // No composition yet: an invalid ID or last-page deletion must not remove the empty field.
        XCTAssertFalse(c.applyPageListAction(.insertAfter(UUID())))
        XCTAssertFalse(c.applyPageListAction(.delete(pages.sheets[0].id)))
        XCTAssertTrue(input.superview === host && host.superview === c.view)
        XCTAssertTrue(input.isFirstResponder)
        // A legitimate row target is not permission to end active keyboard composition.
        input.setMarkedText("pin", selectedRange: NSRange(location: 3, length: 0))
        XCTAssertNotNil(input.markedTextRange)
        XCTAssertFalse(c.applyPageListAction(.insertAfter(pages.sheets[0].id)))
        XCTAssertNotNil(input.markedTextRange)
        XCTAssertTrue(input.superview === host && host.superview === c.view)
        XCTAssertTrue(input.isFirstResponder)
        XCTAssertTrue(c.typingOnCanvas)
        XCTAssertEqual(c.pages, pages)
        XCTAssertFalse(c.undoManager?.canUndo ?? true)
        c.finishCanvasText(cancel: true)
    }

    @MainActor
    func testPageMenuRefusesMissingMovedOrBusyTargetsWithoutUndoOrQueuedMutation() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        var board = Board.notebook()
        var pages = try XCTUnwrap(board.pages)
        pages.sheets.append(.init(pattern: .dots))
        pages.sheets.append(.init(pattern: .grid))
        board.pages = pages
        try BoardStore(url: url).save(board)
        let c = makeBoard(url)
        c.undoManager?.removeAllActions()
        let missing = UUID()
        XCTAssertFalse(c.applyPageListAction(.insertAfter(missing)))
        XCTAssertFalse(c.applyPageListAction(.delete(missing)))
        XCTAssertFalse(c.applyPageListAction(.move(pages.sheets[0].id, by: 1, across: pages.sheets[2].id)))
        XCTAssertFalse(c.showPage(pages.count))
        c.canvasViewDidBeginUsingTool(c.canvas)
        XCTAssertFalse(c.showPage(1))
        XCTAssertFalse(c.applyPageListAction(.delete(pages.sheets[0].id)))
        XCTAssertEqual(c.pages, pages)
        XCTAssertFalse(c.undoManager?.canUndo ?? true)
        c.canvasViewDidEndUsingTool(c.canvas)
    }

    @MainActor
    func testPageEditUndoRestoresRemovedInkAndRedoCapturesLiveContents() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        var board = Board.notebook()
        var pages = try XCTUnwrap(board.pages)
        pages.sheets.append(.init(pattern: .grid))
        board.pages = pages
        board.paper = .dark
        let removed = BoardBlock(kind: .text, frame: CGRect(x: 80, y: NotePages.pitch + 60, width: 80, height: 30), text: "B")
        board.blocks = [removed]
        board.drawing = PKDrawing(strokes: [
            mark(CGPoint(x: 30, y: 60), PKInk(.pen, color: .black), seed: 11),
            mark(CGPoint(x: 30, y: NotePages.pitch + 60), PKInk(.pen, color: .red), seed: 22)
        ])
        try BoardStore(url: url).save(board)
        let c = makeBoard(url)
        let original = c.scene
        c.undoManager?.removeAllActions()
        c.editPages([pages.sheets[0]], focus: 0)
        XCTAssertEqual(c.drawing.strokes.count, 1)
        XCTAssertTrue(c.blocks.isEmpty)

        // A checkpoint doesn't open a separate undo group. Redo must restore
        // what was live at undo time, not the earlier prepared page edit.
        let late = BoardBlock(kind: .text, frame: CGRect(x: 90, y: 100, width: 80, height: 30), text: "A")
        c.change(late.id, to: late, inlineCheckpoint: true)
        let atUndo = c.scene
        c.undo()
        XCTAssertEqual(c.pages, original.pages)
        XCTAssertEqual(c.blocks, original.blocks)
        XCTAssertEqual(c.drawing.strokes.count, original.drawing.strokes.count)
        XCTAssertTrue(BoardStore.hasPrefix(c.drawing.strokes, original.drawing))
        c.redo()
        XCTAssertEqual(c.pages, atUndo.pages)
        XCTAssertEqual(c.blocks, atUndo.blocks)
        XCTAssertEqual(c.drawing.strokes.count, atUndo.drawing.strokes.count)
        XCTAssertTrue(BoardStore.hasPrefix(c.drawing.strokes, atUndo.drawing))
    }

    func testFittedRotatedPDFUsesTheSameStripAsExport() throws {
        let pages = NotePages()
        for count in [1, 2] {
            let sizes = Array(repeating: NotePages.size, count: count)
            var source = BoardBlock(kind: .pdf, rotation: .pi / 2, mode: "flip", pdfSizes: sizes)
            source.updatePDFFrame()
            let fitted = pages.fitted(source)
            let strip = PDFPageStrip(fitted)
            let row = try XCTUnwrap(strip.row(at: 0))
            XCTAssertEqual(row.width, fitted.frame.width, accuracy: 0.001)
            XCTAssertEqual(row.height, fitted.frame.height, accuracy: 0.001)
            XCTAssertLessThanOrEqual(row.applying(fitted.worldToPDF.inverted()).width, NotePages.size.width + 0.001)
            XCTAssertLessThanOrEqual(row.applying(fitted.worldToPDF.inverted()).height, NotePages.size.height + 0.001)
            XCTAssertEqual(strip.hit(CGPoint(x: row.minX + 5, y: row.midY)), 0)
        }
    }

    @MainActor
    func testNativeSameCountEditPromotesReserveBeforePDFOrPageReorder() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try BoardStore(url: url).save(.notebook())
        let c = makeBoard(url)
        let ink = PKInk(.pen, color: .black)
        c.replaceInk(PKDrawing(strokes: [mark(CGPoint(x: 60, y: 90), ink)]))
        XCTAssertEqual(c.pages?.sheets.count, 1)
        c.canvas.drawing = c.canvas.drawing.transformed(using: CGAffineTransform(translationX: 0, y: NotePages.pitch))
        c.canvasViewDrawingDidChange(c.canvas)
        let pages = try XCTUnwrap(c.pages)
        XCTAssertEqual(pages.sheets.count, 2)
        XCTAssertEqual(try Documents.document(NoteRenderer(c.scene, pages: pages).pdf()).pageCount, 2)
        let moved = pages.reordered(c.scene, into: Array(pages.sheets.reversed()))
        XCTAssertEqual(moved.drawing.strokes.count, 1)
        XCTAssertEqual(moved.drawing.bounds.midY, 90, accuracy: 1)
    }
}

import PDFKit
import PencilKit
import UIKit
import XCTest
@testable import MilesWrite

extension PencilTests {
    @MainActor
    func testReselectingReservedPagePaperKeepsItsSavedPagesUndoAndPDF() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        var initial = Board.notebook()
        var original = try XCTUnwrap(initial.pages)
        original.sheets[0].pattern = .lines
        initial.pages = original
        initial.drawing = PKDrawing(strokes: [mark(CGPoint(x: 60, y: 90), PKInk(.pen, color: .black))])

        func openFixture(_ tag: String) throws -> (CanvasController, BoardStore, UndoManager) {
            let store = BoardStore(url: folder.appending(path: tag + ".mwpk"))
            try store.save(initial, sharePDF: false)
            let c = makeBoard(store.url)
            XCTAssertTrue(c.ready)
            XCTAssertEqual(c.pages, original)
            XCTAssertTrue(c.showPage(original.sheets.count, explicit: true))
            XCTAssertEqual(c.currentPage, original.sheets.count)
            // A real viewport change may have dirtied the note before the paper action.
            c.save()
            XCTAssertEqual(c.status, .saved)
            let history = try XCTUnwrap(c.undoManager)
            history.removeAllActions()
            return (c, store, history)
        }
        func check(_ scene: Board, sheets expected: NotePages, ink: PKDrawing, line: UInt = #line) throws {
            let pages = try XCTUnwrap(scene.pages, line: line)
            XCTAssertEqual(pages, expected, line: line)
            XCTAssertEqual(scene.drawing.strokes.count, 1, line: line)
            XCTAssertTrue(BoardStore.hasPrefix(scene.drawing.strokes, ink), line: line)
            let pdf = try Documents.document(NoteRenderer(scene, pages: pages).pdf())
            XCTAssertEqual(pdf.pageCount, expected.sheets.count, line: line)
        }

        let (c, store, history) = try openFixture("Unchanged")
        let ink = c.drawing
        let revision = c.savedContentRevision
        let files = try store.journalFiles()
        let bytes = try Data(contentsOf: store.url)
        // An explicit empty group can itself make canUndo true. Let each
        // reselection register any history it would create in the app.
        XCTAssertFalse(history.canUndo)
        c.setPattern(.lines)
        XCTAssertEqual(c.currentPage, original.sheets.count)
        XCTAssertFalse(history.canUndo)
        XCTAssertFalse(history.canRedo)
        XCTAssertEqual(c.status, .saved)
        XCTAssertEqual(c.savedContentRevision, revision)
        try check(c.scene, sheets: original, ink: ink)
        c.save()
        XCTAssertEqual(c.savedContentRevision, revision)
        XCTAssertEqual(try store.journalFiles(), files)
        XCTAssertEqual(try Data(contentsOf: store.url), bytes)
        try check(makeBoard(store.url).scene, sheets: original, ink: ink)

        // The same equality rule on a real page must not consume a history edge.
        XCTAssertTrue(c.showPage(0, explicit: true))
        c.save()
        let sheetRevision = c.savedContentRevision
        XCTAssertFalse(history.canUndo)
        c.setPattern(.lines)
        XCTAssertEqual(c.pages, original)
        XCTAssertEqual(c.status, .saved)
        XCTAssertEqual(c.savedContentRevision, sheetRevision)
        XCTAssertFalse(history.canUndo)
        history.groupsByEvent = false
        history.beginUndoGrouping()
        c.setPattern(.grid)
        history.endUndoGrouping()
        var actualChange = original
        actualChange.sheets[0].pattern = .grid
        XCTAssertEqual(c.pages, actualChange)
        c.undo()
        XCTAssertEqual(c.pages, original)

        for (name, explicitAdd, pattern) in [("Different", false, Paper.Pattern.grid), ("AddSame", true, Paper.Pattern.lines)] {
            let (control, controlStore, controlHistory) = try openFixture(name)
            let controlInk = control.drawing
            controlHistory.groupsByEvent = false
            controlHistory.beginUndoGrouping()
            if explicitAdd { XCTAssertTrue(control.applyPageListAction(.insertAfter(nil))) }
            else { control.setPattern(pattern) }
            controlHistory.endUndoGrouping()
            let added = try XCTUnwrap(control.pages)
            XCTAssertEqual(added.sheets.count, 2)
            XCTAssertEqual(added.sheets.first, original.sheets.first)
            XCTAssertNotEqual(added.sheets.last?.id, original.sheets.first?.id)
            XCTAssertEqual(added.sheets.last?.pattern, pattern)
            XCTAssertTrue(controlHistory.canUndo)
            try check(control.scene, sheets: added, ink: controlInk)
            control.undo()
            XCTAssertEqual(control.pages, original)
            XCTAssertTrue(controlHistory.canRedo)
            control.redo()
            XCTAssertEqual(control.pages, added, "Redo must restore the same new page identity.")
            control.save()
            XCTAssertEqual(control.status, .saved)
            try check(makeBoard(controlStore.url).scene, sheets: added, ink: controlInk)
        }
    }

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
}

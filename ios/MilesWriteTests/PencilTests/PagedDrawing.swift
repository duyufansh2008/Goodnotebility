import Combine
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
        let moved = try XCTUnwrap(pages.reordered(scene, into: Array(pages.sheets.reversed())))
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
    func testExactPageInputAndStablePageMovesWithUndo() throws {
        XCTAssertEqual(PageNumberInput.index(" 80 ", count: 80), 79)
        for invalid in ["0", "-1", "1.2", "81", "", "999999999999999999999"] {
            XCTAssertNil(PageNumberInput.index(invalid, count: 80))
        }
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        var board = Board.notebook()
        let a = NotePages.Sheet(), b = NotePages.Sheet(pattern: .dots), c = NotePages.Sheet(pattern: .grid)
        board.pages = NotePages(sheets: [a, b, c])
        try BoardStore(url: url).save(board)
        let editor = makeBoard(url)
        XCTAssertFalse(editor.applyPageListAction(.moveTo(a.id, position: 1, replacing: c.id)))
        XCTAssertFalse(editor.applyPageListAction(.moveTo(a.id, position: 3, replacing: c.id)))
        XCTAssertTrue(editor.applyPageListAction(.moveTo(a.id, position: 2, replacing: c.id)))
        XCTAssertEqual(editor.pages?.sheets, [b, c, a])
        editor.undo()
        XCTAssertEqual(editor.pages?.sheets, [a, b, c])
        XCTAssertTrue(editor.applyPageListAction(.insertBefore(b.id)))
        let inserted = try XCTUnwrap(editor.pages)
        XCTAssertEqual(inserted.sheets.count, 4)
        XCTAssertEqual(inserted.sheets[1].pattern, b.pattern)
        XCTAssertEqual(inserted.sheets[2], b)
        editor.undo()
        XCTAssertEqual(editor.pages?.sheets, [a, b, c])
    }

    @MainActor
    func testNumberedPageJumpKeepsReserveAndOtherEditorsOutOfItsRange() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        var initial = Board.notebook()
        let pages = NotePages(sheets: (0..<80).map { _ in NotePages.Sheet() })
        initial.pages = pages
        initial.drawing = PKDrawing(strokes: [
            mark(CGPoint(x: 30, y: 80), PKInk(.pen, color: .black)),
            mark(CGPoint(x: 30, y: pages.frame(79).minY + 80), PKInk(.pen, color: .black))
        ])
        let store = BoardStore(url: url)
        try store.save(initial)
        let board = makeBoard(url)
        let request = try XCTUnwrap(NotePageJump(board))
        XCTAssertEqual(request.count, 80)
        XCTAssertEqual(board.pages?.count, 81)
        let history = try XCTUnwrap(board.undoManager)
        history.removeAllActions()
        let origin = board.canvas.contentOffset
        XCTAssertTrue(request.navigate("1", in: board))
        XCTAssertEqual(board.canvas.contentOffset, origin)
        for input in ["", "0", "81", "-2", "1.2"] {
            XCTAssertFalse(request.navigate(input, in: board))
            XCTAssertEqual(board.canvas.contentOffset, origin)
        }
        let drawing = board.drawing
        XCTAssertTrue(request.navigate("80", in: board))
        XCTAssertEqual(board.currentPage, 79)
        XCTAssertEqual(board.pages, pages)
        XCTAssertTrue(BoardStore.hasPrefix(board.drawing.strokes, drawing))
        XCTAssertEqual(board.drawing.strokes.count, drawing.strokes.count)
        XCTAssertFalse(history.canUndo)
        XCTAssertFalse(history.canRedo)
        board.save()
        XCTAssertEqual(board.status, .saved)
        let reopened = makeBoard(url)
        XCTAssertEqual(reopened.pages, pages)
        XCTAssertEqual(reopened.currentPage, 79)
        XCTAssertFalse(request.navigate("2", in: reopened), "The alert belongs only to the original editor.")
        XCTAssertEqual(reopened.currentPage, 79)
        XCTAssertTrue(board.applyPageListAction(.moveTo(pages.sheets[0].id, position: 1, replacing: pages.sheets[1].id)))
        let afterMove = board.canvas.contentOffset
        XCTAssertFalse(request.navigate("2", in: board), "A page reordering retires the old numeric offer.")
        XCTAssertEqual(board.canvas.contentOffset, afterMove)
        board.undo()
        XCTAssertEqual(board.pages, pages)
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

    @MainActor
    func testPageDeletionAfterInterruptedWritingKeepsReopenedReserveInkAndPaper() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = BoardStore(url: folder.appending(path: "interrupted.mwpk"))
        let a = NotePages.Sheet(pattern: .lines), b = NotePages.Sheet(pattern: .grid)
        let pages = NotePages(sheets: [a, b])
        var board = Board.notebook()
        board.pages = pages
        let removed = mark(CGPoint(x: 60, y: pages.frame(1).midY), PKInk(.pen, color: .red), seed: 11)
        board.drawing = PKDrawing(strokes: [removed])
        try store.save(board)
        do {
            let writer = makeBoard(store.url)
            XCTAssertTrue(writer.showPage(2, explicit: true))
            writer.canvasViewDidBeginUsingTool(writer.canvas)
            let tail = mark(CGPoint(x: 80, y: pages.frame(2).midY), PKInk(.pen, color: .black), seed: 22)
            writer.canvas.drawing = PKDrawing(strokes: writer.canvas.drawing.strokes + [tail])
            writer.canvasViewDrawingDidChange(writer.canvas)
            XCTAssertTrue(writer.inkBusy)
            XCTAssertEqual(writer.status, .pending)
            let terminal = XCTestExpectation(description: "inactivity save before pen lift")
            let observation = writer.$status.first { $0 == .saved || $0 == .failed }.sink { _ in terminal.fulfill() }
            defer { observation.cancel() }
            writer.saveForInactivity()
            let result = await XCTWaiter.fulfillment(of: [terminal], timeout: 10)
            XCTAssertEqual(result, .completed)
            XCTAssertEqual(writer.status, .saved)
            // Reopen only the durable checkpoint, with no tool-end callback.
        }

        let editor = makeBoard(store.url)
        let original = editor.scene
        XCTAssertEqual(original.pages, pages)
        XCTAssertEqual(original.drawing.strokes.map { $0.ink.color.inkHex }, ["#FF0000", "#000000"])
        for (i, stroke) in original.drawing.strokes.enumerated() {
            XCTAssertEqual(stroke.renderBounds.midY, pages.frame(i + 1).midY, accuracy: 1)
        }
        XCTAssertEqual(try Documents.document(NoteRenderer(original, pages: pages).pdf()).pageCount, 3)
        XCTAssertFalse(editor.hasUnreportedInk)
        XCTAssertTrue(editor.showPage(2, explicit: true))
        editor.setPattern(.grid)
        XCTAssertEqual(editor.pages, pages)
        XCTAssertFalse(editor.history.canUndo)
        XCTAssertTrue(editor.applyPageListAction(.delete(b.id)))
        let updated = try XCTUnwrap(editor.pages)
        XCTAssertEqual(updated.sheets.map(\.pattern), [.lines, .grid])
        XCTAssertEqual(updated.sheets.first, a)
        XCTAssertFalse(updated.sheets.contains(b))
        let kept = editor.drawing
        XCTAssertEqual(kept.strokes.map { $0.ink.color.inkHex }, ["#000000"])
        XCTAssertEqual(kept.bounds.midY, updated.frame(1).midY, accuracy: 1)
        var written = try XCTUnwrap(original.drawing.strokes.last)
        written.transform = written.transform.translatedBy(x: 0, y: -NotePages.pitch)
        XCTAssertTrue(BoardStore.hasPrefix(kept.strokes, PKDrawing(strokes: [written])))
        editor.undo()
        XCTAssertEqual(editor.pages, pages)
        XCTAssertEqual(editor.drawing.strokes.count, 2)
        XCTAssertTrue(BoardStore.hasPrefix(editor.drawing.strokes, original.drawing))
        XCTAssertFalse(editor.history.canUndo)
        editor.redo()
        XCTAssertEqual(editor.pages, updated)
        XCTAssertEqual(editor.drawing.strokes.count, 1)
        XCTAssertTrue(BoardStore.hasPrefix(editor.drawing.strokes, kept))
        editor.save()
        XCTAssertEqual(editor.status, .saved)
        let reopened = makeBoard(store.url)
        XCTAssertEqual(reopened.pages, updated)
        XCTAssertEqual(reopened.drawing.strokes.count, 1)
        let savedStroke = try XCTUnwrap(reopened.drawing.strokes.first)
        XCTAssertEqual(savedStroke.ink.color.inkHex, "#000000")
        XCTAssertEqual(savedStroke.renderBounds.midY, updated.frame(1).midY, accuracy: 1)
        let start = try XCTUnwrap(savedStroke.path.first).location.applying(savedStroke.transform)
        XCTAssertEqual(start, CGPoint(x: 80, y: updated.frame(1).midY))
        XCTAssertEqual(try Documents.document(NoteRenderer(reopened.scene, pages: updated).pdf()).pageCount, 2)
    }

    @MainActor
    func testInterruptedStrokeCrossingTheReserveStaysOnItsStartingSheet() throws {
        let pages = NotePages(sheets: [.init(), .init(pattern: .lines)])
        let spare = pages.frame(2).minY
        func crossing(_ first: CGFloat, _ last: CGFloat) -> PKStroke {
            let path = [first, last].enumerated().map { offset, y in
                PKStrokePoint(location: CGPoint(x: 60, y: y), timeOffset: Double(offset) * 0.2,
                              size: CGSize(width: 5, height: 5), opacity: 1, force: 1, azimuth: 0, altitude: 1)
            }
            return PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: path, creationDate: Date()),
                            transform: CGAffineTransform(translationX: 0, y: spare))
        }
        let fromSpare = crossing(25, -140)
        let fromPage = crossing(-35, 155)
        XCTAssertEqual(pages.index(fromSpare.renderBounds.midY), 1)
        XCTAssertEqual(pages.index(fromPage.renderBounds.midY), 2)
        XCTAssertEqual(pages.inkSheet(fromSpare), 2)
        XCTAssertEqual(pages.inkSheet(fromPage), 1)
        var erased = fromPage
        erased.mask = UIBezierPath(rect: CGRect(x: 40, y: 30, width: 40, height: 70))
        XCTAssertEqual(pages.inkSheet(erased), 2)
        for (ink, expected) in [(fromSpare, 3), (fromPage, 2), (erased, 3)] {
            let single = Board(drawing: PKDrawing(strokes: [ink]), pages: pages)
            XCTAssertEqual(pages.pdfPageCount(drawing: single.drawing, blocks: []), expected)
            XCTAssertEqual(NoteRenderer(single, pages: pages).pdfPageCount, expected)
        }
        let scene = Board(drawing: PKDrawing(strokes: [fromSpare, fromPage]), pages: pages)
        let after = try XCTUnwrap(pages.reordered(scene, into: [pages.sheets[0]]))
        XCTAssertEqual(after.pages?.sheets.map(\.pattern), [.blank, .lines])
        XCTAssertEqual(after.drawing.strokes.count, 1)
        let stroke = try XCTUnwrap(after.drawing.strokes.first)
        let start = try XCTUnwrap(stroke.path.first).location.applying(stroke.transform)
        XCTAssertEqual(start, CGPoint(x: 60, y: pages.frame(1).minY + 25))
        XCTAssertEqual(stroke.path.count, fromSpare.path.count)
        let promoted = try XCTUnwrap(after.pages)
        XCTAssertEqual(promoted.inkSheet(stroke), 1)
        let moved = try XCTUnwrap(promoted.reordered(after, into: Array(promoted.sheets.reversed())))
        let movedStroke = try XCTUnwrap(moved.drawing.strokes.first)
        XCTAssertEqual(try XCTUnwrap(movedStroke.path.first).location.applying(movedStroke.transform),
                       CGPoint(x: 60, y: 25))
    }

    @MainActor
    func testAnchoredPDFInsertionPreservesAnObjectOnTheReopenedReserve() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = BoardStore(url: folder.appending(path: "reserve-object.mwpk"))
        let a = NotePages.Sheet(pattern: .lines), b = NotePages.Sheet(pattern: .dots)
        let pages = NotePages(sheets: [a, b])
        let note = BoardBlock(kind: .text, frame: CGRect(x: 50, y: pages.frame(2).minY + 90, width: 150, height: 70),
                              text: "思路")
        var board = Board.notebook()
        board.pages = pages
        board.blocks = [note]
        let index = CanvasSpatialIndex(board.blocks.map(\.canvasBounds))
        XCTAssertEqual(pages.pdfPageCount(drawing: board.drawing, blocks: board.blocks, blockIndex: index), 3)
        XCTAssertEqual(NoteRenderer(board, pages: pages).pdfPageCount, 3)
        try store.save(board)
        let editor = makeBoard(store.url)
        XCTAssertTrue(editor.showPage(1, explicit: true))
        let bytes = UIGraphicsPDFRenderer(bounds: pages.frame(0)).pdfData { $0.beginPage() }
        let source = try Documents.pdfForPlacement(named: "Lesson.pdf", data: bytes)
        let pdf = NotePages.singleImportPage(source.block)
        XCTAssertTrue(try editor.insertPages([pdf], after: a.id))
        let inserted = try XCTUnwrap(editor.pages)
        XCTAssertEqual(inserted.sheets.map(\.pattern), [.lines, .blank, .dots, .dots])
        XCTAssertEqual(inserted.sheets.first, a)
        XCTAssertEqual(inserted.sheets.dropFirst(2).first, b)
        var shifted = note
        shifted.frame = note.frame.offsetBy(dx: 0, dy: NotePages.pitch)
        XCTAssertEqual(editor.blocks.first, shifted)
        let placed = try XCTUnwrap(editor.blocks.last)
        XCTAssertEqual(placed.id, pdf.id)
        XCTAssertEqual(placed.data, bytes)
        XCTAssertTrue(inserted.frame(1).contains(placed.frame))
        editor.undo()
        XCTAssertEqual(editor.pages, pages)
        XCTAssertEqual(editor.blocks, [note])
        editor.redo()
        editor.save()
        XCTAssertEqual(editor.status, .saved)
        let reopened = makeBoard(store.url)
        XCTAssertEqual(reopened.pages, inserted)
        XCTAssertEqual(reopened.blocks, [shifted, placed])
    }

    @MainActor
    func testOccupiedReserveAtPageLimitRefusesInsertionButAllowsReordering() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = BoardStore(url: folder.appending(path: "reserve-limit.mwpk"))
        let pages = NotePages(sheets: (1..<NotePages.limit).map { _ in NotePages.Sheet() })
        var board = Board.notebook()
        board.pages = pages
        board.blocks = [BoardBlock(kind: .text, frame: CGRect(x: 50, y: pages.frame(pages.sheets.count).midY,
                                                             width: 150, height: 70), text: "保留")]
        try store.save(board)
        let editor = makeBoard(store.url)
        XCTAssertTrue(editor.canEditPages)
        let files = try store.journalFiles()
        XCTAssertFalse(editor.applyPageListAction(.insertAfter(pages.sheets[0].id)))
        let limit = String(localized: "页数或对象数量超过上限。", table: "Canvas")
        XCTAssertEqual(editor.issue, limit)
        let bytes = UIGraphicsPDFRenderer(bounds: pages.frame(0)).pdfData { $0.beginPage() }
        let source = try Documents.pdfForPlacement(named: "Extra.pdf", data: bytes)
        XCTAssertThrowsError(try editor.insertPages([NotePages.singleImportPage(source.block)], after: pages.sheets[0].id)) {
            XCTAssertEqual($0.localizedDescription, limit)
        }
        XCTAssertEqual(editor.pages, pages)
        XCTAssertEqual(editor.blocks, board.blocks)
        XCTAssertFalse(editor.history.canUndo)
        XCTAssertEqual(editor.status, .saved)
        editor.save()
        XCTAssertEqual(try store.journalFiles(), files)
        XCTAssertEqual(try store.load().blocks, board.blocks)

        // Moving two real pages still leaves exactly enough room for the reserve.
        let first = pages.sheets[0], second = pages.sheets[1]
        XCTAssertTrue(editor.applyPageListAction(.move(first.id, by: 1, across: second.id)))
        let moved = try XCTUnwrap(editor.pages)
        XCTAssertEqual(moved.sheets.count, NotePages.limit)
        XCTAssertEqual(Array(moved.sheets.prefix(2)), [second, first])
        XCTAssertTrue(moved.valid)
        XCTAssertEqual(editor.blocks, board.blocks)
        editor.save()
        XCTAssertEqual(editor.status, .saved)
        XCTAssertEqual(try store.load().pages, moved)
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

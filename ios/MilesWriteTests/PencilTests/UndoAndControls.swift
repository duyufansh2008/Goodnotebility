import Combine
import Observation
import os
import PaperKit
import PDFKit
import PencilKit
import UIKit
import XCTest
@testable import MilesWrite

extension PencilTests {
    @MainActor
    func testInkControlEdgesDoNotBroadcastToTheDesk() {
        let c = CanvasController(store: BoardStore(url: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)))
        let busyChanges = OSAllocatedUnfairLock(initialState: 0)
        let shapeChanges = OSAllocatedUnfairLock(initialState: 0)
        withObservationTracking { _ = c.inkControls.busy } onChange: { busyChanges.withLock { $0 += 1 } }
        withObservationTracking { _ = c.inkControls.offersShape } onChange: { shapeChanges.withLock { $0 += 1 } }

        var deskChanges = 0
        let subscription = c.objectWillChange.sink { _ in deskChanges += 1 }
        defer { subscription.cancel() }

        c.inkSelection = nil
        c.inkSelection = nil
        c.inkControls.updateShape(false)
        c.canvasViewDidBeginUsingTool(c.canvas)
        XCTAssertTrue(c.inkControls.busy)
        XCTAssertEqual(busyChanges.withLock { $0 }, 1)
        XCTAssertEqual(shapeChanges.withLock { $0 }, 0)
        XCTAssertEqual(deskChanges, 0)

        c.inkControls.updateShape(true)
        XCTAssertEqual(shapeChanges.withLock { $0 }, 1)
        XCTAssertEqual(deskChanges, 0)
        c.inkSelection = PKDrawing()
        c.inkSelection = nil
        c.inkSelection = nil
        XCTAssertEqual(deskChanges, 2, "Notify once for selection and once for dismissal, never for an already-empty lasso.")
    }

    @MainActor
    func testInkControlsRemainBusyUntilTheLastStrokeFinishes() async {
        let board = CanvasController(store: BoardStore(url: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)))
        XCTAssertFalse(board.inkControls.busy)
        board.canvasViewDidBeginUsingTool(board.canvas)
        board.canvasViewDidEndUsingTool(board.canvas)
        XCTAssertTrue(board.inkControls.busy, "The final drawing callback may still arrive.")
        board.canvasViewDidBeginUsingTool(board.canvas)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertTrue(board.inkControls.busy, "The preceding stroke must not enable tools mid-stroke.")
        board.canvasViewDidEndUsingTool(board.canvas)
        XCTAssertTrue(board.inkControls.busy)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertFalse(board.inkControls.busy)
        XCTAssertEqual(board.inkControls.busy, board.inkBusy)
    }

    @MainActor
    func testHistoryButtonsObserveUndoAndRedoIndependently() {
        let ink = CanvasInkControlState()
        let undoChanges = OSAllocatedUnfairLock(initialState: 0)
        let redoChanges = OSAllocatedUnfairLock(initialState: 0)
        withObservationTracking { _ = ink.canUndo } onChange: { undoChanges.withLock { $0 += 1 } }
        withObservationTracking { _ = ink.canRedo } onChange: { redoChanges.withLock { $0 += 1 } }

        ink.updateHistory(undo: false, redo: false)
        ink.updateHistory(undo: true, redo: false)
        XCTAssertEqual(undoChanges.withLock { $0 }, 1)
        XCTAssertEqual(redoChanges.withLock { $0 }, 0)
        ink.updateHistory(undo: true, redo: true)
        XCTAssertEqual(redoChanges.withLock { $0 }, 1)
    }

    @MainActor
    func testHistoryAvailabilityAndBlockedInputNeverConsumeOrQueueAnUndo() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let destination = BoardStore(url: dir.appending(path: "synthetic.mwpk"))
        try destination.save(Board())
        let board = makeBoard(destination.url)
        let block = BoardBlock(kind: .text, text: "Keep this edit")
        board.apply(block)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertTrue(board.inkControls.canUndo)
        board.voice.preparing = true // Closed synthetic lock; never request the microphone.
        XCTAssertEqual(board.inkControls.historyBarrier, .recording)
        XCTAssertFalse(board.inkControls.canUndo)
        board.undo(); board.redo()
        XCTAssertTrue(board.allBlocks.contains { $0.id == block.id })
        board.voice.preparing = false
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertTrue(board.inkControls.canUndo)
        XCTAssertTrue(board.allBlocks.contains { $0.id == block.id }, "Refused input must not replay later.")
        board.undo()
        XCTAssertFalse(board.allBlocks.contains { $0.id == block.id })
    }

    @MainActor
    func testUndoOfLowerPDFPreservesOverlapAndAnnotatedExportsAfterReopen() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "Synthetic.mwpk")
        let store = BoardStore(url: url)
        let size = CGSize(width: 200, height: 300)
        func pdf(_ name: String, pages: Int) -> Data {
            UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: size)).pdfData { context in
                for page in 0..<pages {
                    context.beginPage()
                    ("\(name) \(page + 1)" as NSString).draw(at: CGPoint(x: 20, y: 20),
                                                            withAttributes: [.font: UIFont.systemFont(ofSize: 16)])
                }
            }
        }
        let exposed = CGPoint(x: 65, y: 140), overlap = CGPoint(x: 156, y: 141)
        let lowerSource = pdf("Lower student notes", pages: 3)
        let upperSource = pdf("Upper student notes", pages: 1)
        let lowerFrame = CGRect(x: 40, y: 60, width: 402, height: 300)
        let upperFrame = CGRect(x: 110, y: 60, width: 200, height: 300)
        let priorPoint = CGPoint(x: 30, y: 212)
        let prior = PKDrawing(strokes: [mark(priorPoint, PKInk(.pen, color: .red))]).dataRepresentation()
        var lower = BoardBlock(kind: .pdf, frame: lowerFrame, data: lowerSource,
                               mode: "flip", pdfSizes: Array(repeating: size, count: 3))
        lower.markupInk = [2: prior] // Hidden third leaf, not part of the live world drawing.
        let upper = BoardBlock(kind: .pdf, frame: upperFrame, data: upperSource,
                               mode: "single", pdfSizes: [size])
        let separate = BoardBlock(kind: .text, frame: CGRect(x: 490, y: 200, width: 115, height: 44),
                                  text: "Nonoverlapping control")
        let world = PKDrawing(strokes: [mark(overlap, PKInk(.pen, color: .blue))])
        try store.save(Board(drawing: world, center: CGPoint(x: 210, y: 210), blocks: [separate, lower, upper]))
        let controller = makeBoard(url)
        let initialInk = controller.drawing
        XCTAssertEqual(initialInk.strokes.count, 1)
        XCTAssertEqual(initialInk.bounds.midX, world.bounds.midX, accuracy: 0.01)
        XCTAssertEqual(initialInk.bounds.midY, world.bounds.midY, accuracy: 0.01)
        let history = try XCTUnwrap(controller.undoManager)
        history.groupsByEvent = false
        func edit(_ work: () -> Void) {
            history.beginUndoGrouping()
            work()
            history.endUndoGrouping()
        }
        func verify(_ target: CanvasController) throws {
            XCTAssertTrue(target.ready)
            XCTAssertEqual(target.blocks.map(\.id), [separate.id, lower.id, upper.id])
            let a = try XCTUnwrap(target.blocks.first { $0.id == lower.id })
            let b = try XCTUnwrap(target.blocks.first { $0.id == upper.id })
            XCTAssertEqual(a.frame, lowerFrame)
            XCTAssertEqual(b.frame, upperFrame)
            XCTAssertEqual(a.data, lowerSource)
            XCTAssertEqual(b.data, upperSource)
            XCTAssertEqual(a.markupInk?[2], prior)
            XCTAssertEqual(target.hit(exposed)?.id, a.id)
            XCTAssertEqual(target.hit(overlap)?.id, b.id)
            XCTAssertEqual(target.drawing.strokes.count, 1)
            XCTAssertTrue(BoardStore.hasPrefix(target.drawing.strokes, initialInk))
            let stacked = target.scene
            let aPDF = try Documents.document(Documents.annotatedPDF(a, drawing: stacked.drawing,
                                                                    above: Documents.blocksAbove(a.id, in: stacked.blocks)))
            let bPDF = try Documents.document(Documents.annotatedPDF(b, drawing: stacked.drawing,
                                                                    above: Documents.blocksAbove(b.id, in: stacked.blocks)))
            XCTAssertEqual(aPDF.pageCount, 3)
            XCTAssertEqual(bPDF.pageCount, 1)
            XCTAssertTrue(aPDF.page(at: 0)?.string?.contains("Lower student notes") == true)
            XCTAssertTrue(bPDF.page(at: 0)?.string?.contains("Upper student notes") == true)
            XCTAssertEqual(aPDF.page(at: 0)?.annotations.count, 0)
            XCTAssertEqual(aPDF.page(at: 1)?.annotations.count, 0)
            let retained = try XCTUnwrap(aPDF.page(at: 2)?.annotations.first)
            let overlapInk = try XCTUnwrap(bPDF.page(at: 0)?.annotations.first)
            XCTAssertEqual(aPDF.page(at: 2)?.annotations.count, 1)
            XCTAssertEqual(bPDF.page(at: 0)?.annotations.count, 1)
            XCTAssertEqual(retained.bounds.midX, priorPoint.x + 2.5, accuracy: 6)
            XCTAssertEqual(retained.bounds.midY, size.height - priorPoint.y, accuracy: 6)
            XCTAssertEqual(overlapInk.bounds.midX, overlap.x - upperFrame.minX + 2.5, accuracy: 6)
            XCTAssertEqual(overlapInk.bounds.midY, size.height - (overlap.y - upperFrame.minY), accuracy: 6)
        }

        try verify(controller)
        edit { controller.change(lower.id, to: nil) }
        XCTAssertEqual(controller.blocks.map(\.id), [separate.id, upper.id])
        XCTAssertNil(controller.hit(exposed))
        XCTAssertEqual(controller.hit(overlap)?.id, upper.id)
        controller.undo()
        try verify(controller)
        controller.redo()
        XCTAssertEqual(controller.blocks.map(\.id), [separate.id, upper.id])
        controller.undo()
        try verify(controller)

        edit { controller.change(separate.id, to: nil) }
        XCTAssertEqual(controller.blocks.map(\.id), [lower.id, upper.id])
        controller.undo()
        try verify(controller)
        let insertion = BoardBlock(kind: .text, frame: CGRect(x: 490, y: 300, width: 115, height: 44),
                                   text: "New independent object")
        edit { controller.change(insertion.id, to: insertion) }
        XCTAssertEqual(controller.blocks.map(\.id), [separate.id, lower.id, upper.id, insertion.id])
        controller.undo()
        controller.redo()
        XCTAssertEqual(controller.blocks.map(\.id), [separate.id, lower.id, upper.id, insertion.id])
        controller.undo()

        controller.save()
        XCTAssertEqual(controller.status, .saved)
        XCTAssertEqual(try store.load().blocks.map(\.id), [separate.id, lower.id, upper.id])
        let reopened = makeBoard(url)
        try verify(reopened)
    }

    @MainActor
    func testRemovingEditedFocusRestoresLastSavedPictureBeforeUndoingSession() throws {
        let frame = CGRect(x: 200, y: 180, width: 240, height: 180)
        let bounds = CGRect(x: 0, y: 0, width: 64, height: 48)
        // XCTest's asynchronous invocation aborted in XCTSwiftErrorObservation
        // on iOS 27.3. Confine the two PaperKit encodes to a separate task.
        let ready = XCTestExpectation(description: "Original and edited picture archives")
        var pictures: Result<(BoardBlock, BoardBlock), Error>?
        let preparation = Task { @MainActor in
            defer { ready.fulfill() }
            do {
                let old = try await Self.focusPicture(.blue, id: UUID().uuidString, frame: frame, bounds: bounds)
                try Task.checkCancellation()
                let edited = try await Self.focusPicture(.red, id: old.id, frame: frame, bounds: bounds)
                pictures = .success((old, edited))
            } catch {
                pictures = .failure(error)
            }
        }
        let result = XCTWaiter.wait(for: [ready], timeout: 30)
        guard result == .completed else {
            preparation.cancel()
            return XCTFail("Preparing focus picture archives failed: \(result)")
        }
        let (old, edited) = try XCTUnwrap(pictures).get()
        try verifyFocusRemoval(old: old, edited: edited, bounds: bounds)
    }

    @MainActor
    private static func focusPicture(_ color: UIColor, id: String, frame: CGRect, bounds: CGRect) async throws -> BoardBlock {
        let image = UIGraphicsImageRenderer(bounds: bounds).image { context in
            color.setFill()
            context.fill(bounds)
        }
        var block = BoardBlock(id: id, kind: .image, frame: frame, data: try XCTUnwrap(image.pngData()))
        if #available(iOS 26, *) {
            var page = PaperMarkup(bounds: bounds)
            page.insertNewImage(try XCTUnwrap(image.cgImage), frame: bounds, rotation: 0)
            block.milesPaper = try await page.dataRepresentation()
        }
        return block
    }

    // No suspension between editing, undoing, redoing and reopening the board.
    @MainActor
    private func verifyFocusRemoval(old: BoardBlock, edited: BoardBlock, bounds: CGRect) throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = BoardStore(url: directory.appending(path: "picture.mwpk"))
        let frame = old.frame
        XCTAssertNotEqual(edited.data, old.data)
        if #available(iOS 26, *) { XCTAssertNotEqual(edited.milesPaper, old.milesPaper) }
        let below = BoardBlock(kind: .text, frame: frame.offsetBy(dx: -260, dy: 0), text: "Below")
        let above = BoardBlock(kind: .text, frame: frame.offsetBy(dx: 260, dy: 0), text: "Above")
        let hidden = mark(above.focusCenter, PKInk(.pen, color: .black), seed: 11)
        var previous = below
        previous.text = "Before focus"
        try store.save(Board(drawing: PKDrawing(strokes: [hidden]), center: old.focusCenter, blocks: [previous, old, above]))
        // PencilKit can discard the random seed of a non-textured pen when
        // archiving. Check visible ink and its order after every transition.
        func assertInk(_ drawing: PKDrawing, edited: Bool = true,
                       file: StaticString = #filePath, line: UInt = #line) {
            let starts = drawing.strokes.compactMap { stroke in
                stroke.path.first?.location.applying(stroke.transform)
            }
            XCTAssertEqual(drawing.strokes.count, edited ? 2 : 1, file: file, line: line)
            XCTAssertEqual(starts, edited ? [above.focusCenter, old.focusCenter] : [above.focusCenter],
                           file: file, line: line)
            XCTAssertEqual(drawing.strokes.map { $0.ink.color.inkHex },
                           edited ? ["#000000", "#0000FF"] : ["#000000"], file: file, line: line)
        }
        let board = makeBoard(store.url)
        XCTAssertTrue(board.ready)
        // Model an earlier edit without closing a group owned by the run loop.
        let history = board.history
        history.groupsByEvent = false
        history.beginUndoGrouping()
        board.change(previous.id, to: below)
        history.endUndoGrouping()
        history.groupsByEvent = true
        XCTAssertEqual(history.groupingLevel, 0)
        board.enterFocus(old)
        XCTAssertTrue(board.isFocused)
        XCTAssertTrue(board.drawing.strokes.isEmpty)
        board.apply(edited, centerNew: false)
        board.appendInk(mark(old.focusCenter, PKInk(.pen, color: .blue), seed: 12))
        board.save()
        XCTAssertEqual(board.status, .saved)
        let saved = try store.load()
        XCTAssertEqual(saved.blocks, [below, edited, above])
        assertInk(saved.drawing)

        // One Remove event exits focus and deletes the edited picture.
        board.change(old.id, to: nil)
        XCTAssertFalse(board.isFocused)
        XCTAssertTrue(board.history === history)
        XCTAssertTrue(history.groupsByEvent)
        XCTAssertEqual(history.groupingLevel, 1, "The event still owns its pending close")
        XCTAssertEqual(board.blocks, [below, above])
        board.save()
        let removed = try store.load()
        XCTAssertEqual(removed.blocks, [below, above])
        assertInk(removed.drawing)
        board.undo()
        XCTAssertFalse(board.isFocused)
        XCTAssertEqual(board.blocks, saved.blocks)
        assertInk(board.drawing)
        board.undo()
        XCTAssertEqual(board.blocks, [below, old, above])
        assertInk(board.drawing, edited: false)
        XCTAssertTrue(board.history.canUndo)
        board.undo()
        XCTAssertEqual(board.blocks, [previous, old, above])
        assertInk(board.drawing, edited: false)
        XCTAssertFalse(board.history.canUndo)
        board.redo()
        XCTAssertEqual(board.blocks, [below, old, above])
        assertInk(board.drawing, edited: false)
        board.redo()
        XCTAssertEqual(board.blocks, saved.blocks)
        assertInk(board.drawing)
        board.redo()
        XCTAssertEqual(board.blocks, [below, above])
        assertInk(board.drawing)
        board.undo()
        board.save()
        XCTAssertEqual(board.status, .saved)
        let reopened = makeBoard(store.url)
        XCTAssertTrue(reopened.ready)
        XCTAssertEqual(reopened.blocks, saved.blocks)
        assertInk(reopened.drawing)
        if #available(iOS 26, *) {
            let layer = try XCTUnwrap(reopened.blocks.first { $0.id == old.id }?.milesPaper)
            XCTAssertEqual(try PaperMarkup(dataRepresentation: layer).bounds, bounds)
        }

        // Entering and leaving an unedited focus must not add an empty undo.
        reopened.enterFocus(edited)
        XCTAssertTrue(reopened.isFocused)
        reopened.change(edited.id, to: nil)
        XCTAssertFalse(reopened.isFocused)
        XCTAssertEqual(reopened.blocks, [below, above])
        reopened.undo()
        XCTAssertEqual(reopened.blocks, saved.blocks)
        XCTAssertFalse(reopened.history.canUndo)
        reopened.save()
        XCTAssertEqual(reopened.status, .saved)
    }

    @MainActor
    func testHistoryBarriersPreserveIndependentUndoAndRedoEdges() {
        let state = CanvasInkControlState()
        state.updateHistory(undo: true, redo: true)
        for barrier: CanvasInkControlState.HistoryBarrier in [.zoom, .object, .transaction] {
            state.updateLayoutBarrier(barrier)
            XCTAssertEqual(state.historyBarrier, barrier)
            XCTAssertFalse(state.canUndo); XCTAssertFalse(state.canRedo)
        }
        state.updateBusy(true); state.updateRecordingLock(true)
        XCTAssertEqual(state.historyBarrier, .ink)
        state.updateBusy(false); XCTAssertEqual(state.historyBarrier, .recording)
        state.updateLayoutBarrier(nil); state.updateRecordingLock(false)
        XCTAssertTrue(state.canUndo); XCTAssertTrue(state.canRedo)
    }

    @MainActor
    func testBackupAvailabilityTracksOnlyActualRecordingLockChanges() {
        let c = CanvasController(store: BoardStore(url: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)))
        var edges = [Bool]()
        let subscription = c.voice.lockChanges.sink { edges.append($0) }
        defer { subscription.cancel() }

        XCTAssertFalse(c.inkControls.recordingLocked)
        c.voice.caption = "Partial"
        c.voice.preparing = true
        XCTAssertTrue(c.inkControls.recordingLocked)
        c.voice.busy = "Transcribing"
        c.voice.preparing = false
        c.voice.busy = "More work"
        XCTAssertTrue(c.inkControls.recordingLocked)
        c.voice.caption = "Final"
        c.voice.busy = ""
        XCTAssertFalse(c.inkControls.recordingLocked)
        XCTAssertEqual(edges, [false, true, false])
    }
}

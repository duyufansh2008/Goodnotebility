import Combine
import Observation
import os
import PDFKit
import PencilKit
import UIKit
import XCTest
@testable import MilesWrite

final class PencilTests: XCTestCase {
    @MainActor
    private func makeBoard(_ url: URL) -> CanvasController {
        let c = CanvasController(store: BoardStore(url: url))
        c.view.frame = CGRect(x: 0, y: 0, width: 1366, height: 1024)
        c.view.layoutIfNeeded()
        if !c.ready { c.restore() }
        return c
    }

    private func mark(_ point: CGPoint, _ ink: PKInk, date: Date = Date(), seed: UInt32 = 7) -> PKStroke {
        let controls = [point, CGPoint(x: point.x + 5, y: point.y)].enumerated().map { i, p in
            PKStrokePoint(location: p, timeOffset: Double(i) * 0.01, size: CGSize(width: 4, height: 4),
                          opacity: 1, force: 0.7, azimuth: 0, altitude: 1)
        }
        return PKStroke(ink: ink, path: PKStrokePath(controlPoints: controls, creationDate: date),
                        transform: .identity, mask: nil, randomSeed: seed)
    }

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

    func testCorrectionIdentityTracksPartialErasureButNotPageTranslation() {
        var stroke = mark(CGPoint(x: 20, y: 20), PKInk(.pen, color: .black))
        let original = InkCorrections.key(nil, [stroke])
        stroke.mask = UIBezierPath(rect: CGRect(x: 18, y: 18, width: 5, height: 6))
        let erased = InkCorrections.key(nil, [stroke])
        XCTAssertNotEqual(original, erased)
        stroke.transform = CGAffineTransform(translationX: 0, y: 1104)
        XCTAssertEqual(erased, InkCorrections.key(nil, [stroke]))
        stroke.mask = UIBezierPath(rect: CGRect(x: 18, y: 18, width: 4, height: 6))
        XCTAssertNotEqual(erased, InkCorrections.key(nil, [stroke]))
    }

    @MainActor
    private func write(_ c: CanvasController, at point: CGPoint, delayNotification: Bool = false) throws {
        let pen = try XCTUnwrap(c.canvas.tool as? PKInkingTool)
        c.canvasViewDidBeginUsingTool(c.canvas)
        let local = CGPoint(x: point.x + c.inkOrigin.x, y: point.y + c.inkOrigin.y)
        var next = c.canvas.drawing
        next.strokes.append(mark(local, PKInk(pen.inkType, color: pen.color)))
        if delayNotification { c.canvasViewDidEndUsingTool(c.canvas) }
        c.canvas.drawing = next
        if !delayNotification {
            c.canvasViewDrawingDidChange(c.canvas)
            c.canvasViewDidEndUsingTool(c.canvas)
        }
    }

    func testRealSamplesOnlyAcceptMatchingPendingCorrections() {
        let first = InkSample(point: .zero, time: 1, force: 0.2, altitude: 1, azimuth: 0, roll: 0)
        let corrected = InkSample(point: .zero, time: 1, force: 0.7, altitude: 0.9, azimuth: 2, roll: 1.4)
        var trace = StrokeTrace()
        trace.append(first, estimate: 40)
        trace.revise(corrected, estimate: 41, final: true)
        XCTAssertEqual(trace.samples, [first])
        XCTAssertNil(trace.dirtyIndex)
        trace.revise(corrected, estimate: 40, final: true)
        trace.revise(first, estimate: 40, final: true)
        XCTAssertEqual(trace.samples, [corrected])
    }
}

extension PencilTests {
    func testGridRejectsOffscreenInkAtOneHundredThousandStrokes() {
        var grid = InkGrid()
        for n in 0..<100_000 {
            grid.insert(CGRect(x: (n % 500) * 64 - 16000, y: (n / 500) * 64 - 6400, width: 50, height: 50))
        }
        let rect = CGRect(x: -384, y: -384, width: 768, height: 768)
        let visible = grid.visible(rect)
        XCTAssertEqual(visible.count, 144)
        XCTAssertEqual(visible.sorted(), visible)
        grid.insert(CGRect(x: -1e6, y: -1e6, width: 2e6, height: 2e6))
        XCTAssertEqual(grid.visible(rect).last, 100000)
        grid.pop()
        XCTAssertEqual(grid.visible(rect), visible)
    }

    @MainActor
    func testEqualDateAndSeedCannotDeleteAnotherStroke() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let c = makeBoard(url)
        let now = Date()
        let a = mark(CGPoint(x: 10, y: 10), PKInk(.pen, color: .black), date: now)
        let b = mark(CGPoint(x: 190, y: 190), PKInk(.pen, color: .black), date: now)
        c.replaceInk(PKDrawing(strokes: [a, b]))
        c.undoManager?.removeAllActions()
        c.selectInk([CGPoint.zero, CGPoint(x: 40, y: 0), CGPoint(x: 40, y: 40), CGPoint(x: 0, y: 40)].map {
            InkSample(point: $0, time: 0, force: 0.5, altitude: 1, azimuth: 0, roll: 0)
        })
        XCTAssertEqual(c.inkSelection?.strokes.count, 1)
        c.transformSelection(by: nil)
        XCTAssertEqual(c.drawing.strokes.count, 1)
        XCTAssertGreaterThan(c.drawing.bounds.minX, 100)
        c.undo()
        XCTAssertEqual(c.drawing.strokes.count, 2)
        c.redo()
        XCTAssertEqual(c.drawing.strokes.count, 1)
        c.instrument = .eraser
        c.tools.byStroke = true
        XCTAssertTrue(c.canvas.tool is PKEraserTool)
        c.save()
        XCTAssertEqual(try BoardStore(url: url).load().drawing.strokes.count, 1)
    }

    @MainActor
    func testQuickActionsPressureAndRealCanvasBinding() throws {
        for curve in PencilPressure.allCases {
            XCTAssertEqual(curve.convert(0), 0)
            XCTAssertEqual(curve.convert(1), 1)
        }
        XCTAssertGreaterThan(PencilPressure.soft.convert(0.3), PencilPressure.firm.convert(0.3))
        XCTAssertEqual(PencilChoice.system.resolved(.switchEraser, squeeze: false), .eraser)
        let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let c = CanvasController(store: BoardStore(url: path))
        c.view.frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        c.view.layoutIfNeeded()
        if !c.ready { c.restore() }
        c.squeezeChoice = .quick
        c.cursor.onAction?(.switchPrevious, CGPoint(x: 120, y: 120), true)
        XCTAssertNotNil(c.pencilMenu)
        var ink = InkModel(zoom: 1, size: 3, angle: 0, instrument: .pen)
        let point = c.boardCenter
        ink.update([InkSample(point: point, time: 0, force: 0.5, altitude: 1, azimuth: 0, roll: 0)])
        let stroke = try XCTUnwrap(ink.stroke(color: .black))
        c.appendInk(stroke)
        XCTAssertEqual(c.drawing.strokes.count, 1)
        XCTAssertEqual(c.canvas.drawing.strokes.count, 1)
        c.undo()
        XCTAssertTrue(c.drawing.strokes.isEmpty)
        c.redo()
        c.instrument = .eraser
        XCTAssertEqual(c.canvas.drawing.strokes.count, 1)
        XCTAssertEqual(c.drawing.strokes.count, 1)
        c.instrument = .pen
        c.save()
        let decoded = try BoardStore(url: path).load()
        let reopened = try XCTUnwrap(decoded.drawing.strokes.first)
        XCTAssertTrue(reopened.hasMilesFootprint, "seed=\(reopened.randomSeed) mask=\(reopened.mask != nil) pen=\(reopened.ink.inkType.rawValue) live=\(stroke.hasMilesFootprint) beforeSave=\(c.drawing.strokes.first?.hasMilesFootprint == true)")
        XCTAssertEqual(c.drawing.strokes.count, 1)
    }
}

extension PencilTests {
    @MainActor
    func testIndexedLassoTracksWorldOriginNativeMovesAndOriginalColors() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let c = makeBoard(url)
        XCTAssertNotEqual(c.inkOrigin, .zero)
        c.paper = .dark
        let ink = PKInk(.pen, color: .black)
        let source = (0..<260).map { n in
            mark(CGPoint(x: 1000 + n * 30, y: 200), n == 0 ? PKInk(.pen, color: .red) : ink,
                 date: Date(timeIntervalSinceReferenceDate: Double(n)), seed: UInt32(n))
        }
        let selectedSeed: UInt32 = 123
        let slot = Int(selectedSeed)
        var initial = source
        initial[slot].transform = CGAffineTransform(translationX: -1070 - CGFloat(slot * 30), y: -300)
        c.replaceInk(PKDrawing(strokes: initial))
        c.go(to: CGPoint(x: 100, y: 0), animated: false)
        let polygon = [CGPoint(x: -80, y: -110), CGPoint(x: -50, y: -110),
                       CGPoint(x: -50, y: -90), CGPoint(x: -80, y: -90)].map {
            InkSample(point: $0, time: 0, force: 1, altitude: 1, azimuth: 0, roll: 0)
        }
        c.selectInk(polygon)
        let found = try XCTUnwrap(c.inkSelection?.strokes.first)
        XCTAssertEqual(found.randomSeed, selectedSeed)
        XCTAssertEqual(found.ink.color.inkHex, "#000000")
        XCTAssertLessThan(found.renderBounds.maxX, 0)
        let original = c.drawing.strokes
        let display = c.canvas.drawing.strokes
        XCTAssertTrue(c.visible.intersects(found.renderBounds), "Capture the selected ink, not an empty viewport.")
        XCTAssertEqual(original[slot].ink.color.inkHex, "#000000")
        XCTAssertEqual(display[slot].ink.color.inkHex.lowercased(), "#ffffff")
        XCTAssertEqual(display.first?.ink.color.inkHex.lowercased(), "#ff0000")
        _ = c.snapshot()

        // The canonical getter creates a new PKDrawing wrapper each time.
        // Compare the ordered native stroke content in both coordinate spaces.
        func assertSameInk(_ before: [PKStroke], _ after: [PKStroke]) {
            XCTAssertEqual(before.count, after.count)
            for (old, new) in zip(before, after) {
                XCTAssertEqual(new.randomSeed, old.randomSeed)
                XCTAssertEqual(new.ink.inkType, old.ink.inkType)
                XCTAssertEqual(new.ink.color.inkHex, old.ink.color.inkHex)
                XCTAssertEqual(new.ink.color.cgColor.alpha, old.ink.color.cgColor.alpha, accuracy: 0.0001)
                XCTAssertEqual(new.transform, old.transform)
                XCTAssertEqual(new.renderBounds, old.renderBounds)
                XCTAssertEqual(new.maskedPathRanges, old.maskedPathRanges)
                XCTAssertEqual(new.path.creationDate, old.path.creationDate)
                XCTAssertEqual(new.path.map(\.location), old.path.map(\.location))
                XCTAssertEqual(new.path.map(\.timeOffset), old.path.map(\.timeOffset))
                XCTAssertEqual(new.path.map(\.size), old.path.map(\.size))
            }
        }
        assertSameInk(original, c.drawing.strokes)
        assertSameInk(display, c.canvas.drawing.strokes)

        // The number of strokes and their dates stay unchanged; only the
        // native placement changes. Don't rely on a save/delegate callback.
        var live = c.canvas.drawing
        var moved = live.strokes[slot]
        moved.transform = moved.transform.concatenating(CGAffineTransform(translationX: 500, y: 0))
        live.strokes[slot] = moved
        c.canvas.drawing = live
        c.selectInk(polygon)
        XCTAssertNil(c.inkSelection)
    }

    // Timestamp/seed collisions intentionally span disjoint regions. Only
    // writer-certified native slots are identities; dates just resolve the
    // legacy persisted group relation.
    func testEditedPackedIndexMatchesNativeSlotOrderAndGroupExpansion() {
        let ink = PKInk(.pen, color: .black)
        let sharedDate = Date(timeIntervalSinceReferenceDate: 1)
        // Spatial traversal and native slot order intentionally differ.
        // Each position is shared by two strokes with distinct slots.
        let original = (0..<300).map { i in
            mark(CGPoint(x: (i * 137 % 150) * 40, y: 0), ink,
                 date: (i == 5 || i == 295) ? sharedDate : Date(timeIntervalSinceReferenceDate: Double(i + 10)))
        }
        let groups = [original[5].groupKey: "group"]
        var live = PKDrawing(strokes: original)
        let index = CanvasInkSpatialIndex(live, groups: groups)
        let removed = IndexSet([2, 4, 61, 130])
        var next = PKDrawing(strokes: original.enumerated().compactMap { removed.contains($0.offset) ? nil : $0.element })
        XCTAssertTrue(index.advance(from: live, to: next, edit: .remove(removed), groups: groups))
        live = next
        var copy = live.strokes
        copy[3].transform = CGAffineTransform(translationX: 500, y: 900)
        next = PKDrawing(strokes: copy)
        XCTAssertTrue(index.advance(from: live, to: next, edit: .replace(IndexSet(integer: 3)), groups: groups))
        live = next
        copy.append(mark(CGPoint(x: 18, y: 900), ink, date: sharedDate))
        next = PKDrawing(strokes: copy)
        XCTAssertTrue(index.advance(from: live, to: next, edit: .append(1), groups: groups))
        for rect in [original[5].renderBounds, copy[3].renderBounds,
                     CGRect(x: 0, y: -3, width: 200, height: 10),
                     CGRect(x: -20, y: 800, width: 650, height: 250),
                     CGRect(x: -100, y: -100, width: 10000, height: 1200)] {
            XCTAssertEqual(index.candidates(in: rect), copy.indices.filter { copy[$0].renderBounds.intersects(rect) })
        }
        var expanded = IndexSet()
        index.addMembers(of: ["group"], to: &expanded)
        XCTAssertEqual(expanded, IndexSet(copy.indices.filter { copy[$0].groupKey == original[5].groupKey }))
        // Same native count is not evidence that an external replacement was ours.
        var unrelated = next
        unrelated.strokes[0] = mark(CGPoint(x: -100, y: 0), ink)
        XCTAssertFalse(index.advance(from: unrelated, to: next, edit: .replace(IndexSet(integer: 0)), groups: groups))
    }

    func testRejectedInkOverlayBudgetLeavesCurrentSnapshotUsable() {
        let ink = PKInk(.pen, color: .black)
        let source = (0..<300).map { mark(CGPoint(x: $0 * 20, y: 0), ink) }
        let live = PKDrawing(strokes: source)
        let index = CanvasInkSpatialIndex(live, groups: [:])
        var copy = source
        let warm = IndexSet(integersIn: 0..<127)
        for slot in warm { copy[slot].transform = CGAffineTransform(translationX: 0, y: 700) }
        let patch = PKDrawing(strokes: copy)
        XCTAssertTrue(index.advance(from: live, to: patch, edit: .replace(warm), groups: [:]))
        for slot in 127..<129 { copy[slot].transform = CGAffineTransform(translationX: 0, y: 700) }
        XCTAssertFalse(index.advance(from: patch, to: PKDrawing(strokes: copy),
                                     edit: .replace(IndexSet(integersIn: 127..<129)), groups: [:]))
        XCTAssertEqual(index.source, patch)
        for rect in [CGRect(x: 0, y: 690, width: 5000, height: 30),
                     CGRect(x: 2500, y: -10, width: 150, height: 30)] {
            XCTAssertEqual(index.candidates(in: rect), patch.strokes.indices.filter {
                patch.strokes[$0].renderBounds.intersects(rect)
            })
        }
    }

    @MainActor
    func testWarmLassoGroupFollowsMoveUndoRedoAndKeepsDrawOrder() {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let c = makeBoard(url)
        let ink = PKInk(.pen, color: .black)
        let original = (0..<300).map { slot in
            let point = slot == 4 ? CGPoint(x: 90, y: 160) :
                slot == 271 ? CGPoint(x: 890, y: 160) :
                CGPoint(x: 100 + slot * 13, y: 850)
            return mark(point, ink, date: Date(timeIntervalSinceReferenceDate: Double(slot + 1)),
                        seed: UInt32(slot))
        }
        c.replaceInk(PKDrawing(strokes: original))
        lassoRectangle(c, CGRect(x: 70, y: 145, width: 860, height: 30))
        XCTAssertEqual(c.inkSelection?.strokes.map(\.randomSeed), [4, 271])
        c.groupInk(true)
        c.undoManager?.removeAllActions()
        let old = CGRect(x: 75, y: 145, width: 35, height: 30)
        let moved = old.offsetBy(dx: 25, dy: 170)
        lassoRectangle(c, old)
        XCTAssertEqual(c.inkSelection?.strokes.map(\.randomSeed), [4, 271])
        c.transformSelection(by: CGAffineTransform(translationX: 25, y: 170))
        XCTAssertEqual(c.drawing.strokes.map(\.randomSeed), original.map(\.randomSeed))
        lassoRectangle(c, old)
        XCTAssertNil(c.inkSelection)
        lassoRectangle(c, moved)
        XCTAssertEqual(c.inkSelection?.strokes.map(\.randomSeed), [4, 271])
        c.undo()
        lassoRectangle(c, old)
        XCTAssertEqual(c.inkSelection?.strokes.map(\.randomSeed), [4, 271])
        c.redo()
        lassoRectangle(c, moved)
        XCTAssertEqual(c.inkSelection?.strokes.map(\.randomSeed), [4, 271])
    }

    @MainActor
    func testDragOriginalFollowsCommittedOrderAndLiveDraftAfterMutations() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "drag-slots.mwpk")
        let items = (0..<36).map { BoardBlock(id: "item-\($0)", kind: .text, text: "row \($0)") }
        _ = try BoardStore(url: url).save(Board(blocks: items))
        let board = makeBoard(url)
        let last = try XCTUnwrap(items.last)
        var draft = last
        draft.title = "live"
        board.showRecordingDraft(draft)
        XCTAssertEqual(board.dragOriginal(for: last.id), last)
        board.change(items[0].id, to: nil)
        XCTAssertEqual(board.dragOriginal(for: last.id), last) // its old slot shifted
        var replacement = last
        replacement.title = "edited"
        board.change(last.id, to: replacement)
        XCTAssertEqual(board.dragOriginal(for: last.id), replacement)
        board.change(last.id, to: nil)
        XCTAssertEqual(board.dragOriginal(for: last.id), draft)
        board.showRecordingDraft(nil)
        XCTAssertNil(board.dragOriginal(for: last.id))
        board.change(last.id, to: last)
        XCTAssertEqual(board.dragOriginal(for: last.id), last)
    }

    func testPackedSpatialIndexMatchesLinearScanIncludingOversizedBounds() {
        var boxes = [CGRect]()
        for n in 0..<10_000 {
            boxes.append(CGRect(x: (n % 100) * 75 - 4000, y: (n / 100) * 54 - 2000,
                                width: n % 149 + 1, height: n % 107 + 1))
        }
        boxes.append(CGRect(x: -1e6, y: -1e6, width: 2e6, height: 2e6))
        let index = CanvasSpatialIndex(boxes)
        for query in [CGRect(x: -1200, y: 86, width: 768, height: 1060),
                      CGRect(x: -38, y: -54, width: 1, height: 1),
                      CGRect(x: 95000, y: 9200, width: 5000, height: 5000),
                      CGRect(x: -1e5, y: -1e5, width: 2e5, height: 2e5)] {
            XCTAssertEqual(index.candidates(in: query), boxes.indices.filter { boxes[$0].intersects(query) })
        }
        XCTAssertTrue(CanvasSpatialIndex([]).candidates(in: .zero).isEmpty)
    }
}

extension PencilTests {
    // Feed the production UIKit action with deterministic finger positions, not
    // directly into beginBoardZoom (which would bypass object hit testing).
    @MainActor
    private final class FixturePinch: UIPinchGestureRecognizer {
        weak var surface: UIView?
        var center = CGPoint.zero
        var phase: UIGestureRecognizer.State = .possible
        override var state: UIGestureRecognizer.State {
            get { phase }
            set { phase = newValue }
        }
        override var numberOfTouches: Int { phase == .ended ? 0 : 2 }
        override func location(in view: UIView?) -> CGPoint {
            surface?.convert(center, to: view) ?? .zero
        }
        override func location(ofTouch i: Int, in view: UIView?) -> CGPoint {
            let p = CGPoint(x: center.x + (i == 0 ? -18 : 18), y: center.y)
            return surface?.convert(p, to: view) ?? .zero
        }
    }

    @MainActor
    private func fixtureImage() -> Data {
        let size = CGSize(width: 8, height: 8)
        return UIGraphicsImageRenderer(size: size).pngData {
            $0.cgContext.setFillColor(UIColor.blue.cgColor)
            $0.cgContext.fill(CGRect(origin: .zero, size: size))
        }
    }

    @MainActor
    private final class CancelledRotation: UIRotationGestureRecognizer {
        override var state: UIGestureRecognizer.State {
            get { .cancelled }
            set {}
        }
    }

    @MainActor
    func testPinchOverImageNavigatesWithoutEditingOrSelecting() throws {
        for paged in [false, true] {
            let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let path = root.appending(path: "pinch.mwpk")
            let store = BoardStore(url: path)
            let frame = CGRect(x: 220, y: 280, width: 300, height: 220)
            let item = BoardBlock(kind: .image, frame: frame, data: fixtureImage())
            _ = try store.save(Board(center: CGPoint(x: frame.midX, y: frame.midY),
                                     blocks: [item], pages: paged ? NotePages() : nil))
            let c = makeBoard(path)
            let gesture = FixturePinch()
            gesture.surface = c.view
            for (tool, selection, factor): (Instrument, String?, CGFloat) in [
                (.pen, nil, 1.5), (.move, nil, 0.85), (.pen, item.id, 1.2)
            ] {
                c.instrument = tool
                c.selected = selection
                let before = c.canvas.zoomScale
                gesture.center = c.canvas.convert(
                    CGPoint(x: (frame.midX + c.inkOrigin.x) * before,
                            y: (frame.midY + c.inkOrigin.y) * before), to: c.view)
                gesture.phase = .began
                c.magnify(gesture)
                gesture.scale = factor
                gesture.phase = .changed
                c.magnify(gesture)
                gesture.phase = .ended
                c.magnify(gesture)
                XCTAssertEqual(c.canvas.zoomScale, before * factor, accuracy: 0.001)
                XCTAssertEqual(c.selected, selection)
                XCTAssertEqual(c.blocks, [item])
                XCTAssertFalse(c.undoManager?.canUndo ?? false)
                XCTAssertTrue(c.canvas.panGestureRecognizer.isEnabled)
            }
            c.save()
            XCTAssertEqual(try store.load().blocks, [item])
        }
    }

    @MainActor
    func testPinchOnSelectedImageResizesOnlyImageAndUndoesOnce() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appending(path: "selected.mwpk")
        let c = makeBoard(path)
        c.apply(BoardBlock(kind: .image, data: fixtureImage()))
        let item = try XCTUnwrap(c.activeBlock)
        c.undoManager?.removeAllActions()
        let zoom = c.canvas.zoomScale
        let offset = c.canvas.contentOffset
        let gesture = FixturePinch()
        gesture.surface = c.view
        gesture.center = c.canvas.convert(
            CGPoint(x: (item.frame.midX + c.inkOrigin.x) * zoom,
                    y: (item.frame.midY + c.inkOrigin.y) * zoom), to: c.view)
        gesture.phase = .began
        c.magnify(gesture)
        gesture.scale = 1.5
        gesture.phase = .changed
        c.magnify(gesture)
        c.turnObject(CancelledRotation()) // A secondary recognizer cannot discard the primary edit.
        gesture.phase = .ended
        c.magnify(gesture)
        XCTAssertEqual(c.canvas.zoomScale, zoom)
        XCTAssertEqual(c.canvas.contentOffset, offset)
        XCTAssertEqual(c.activeBlock?.id, item.id)
        let resized = try XCTUnwrap(c.activeBlock)
        XCTAssertEqual(resized.frame.width, item.frame.width * 1.5, accuracy: 0.001)
        XCTAssertEqual(resized.frame.height, item.frame.height * 1.5, accuracy: 0.001)
        c.undo()
        XCTAssertEqual(c.blocks, [item])
        XCTAssertFalse(c.undoManager?.canUndo ?? false)
    }

    @MainActor
    private final class InitialObjectDrag: UIPanGestureRecognizer {
        weak var surface: UIView?
        var center = CGPoint.zero
        var offset = CGPoint.zero
        override func translation(in view: UIView?) -> CGPoint { offset }
        var phase: UIGestureRecognizer.State = .began
        override var state: UIGestureRecognizer.State {
            get { phase }
            set { phase = newValue }
        }
        override func location(in view: UIView?) -> CGPoint { surface?.convert(center, to: view) ?? .zero }
    }

    @MainActor
    private final class FirstRotation: UIRotationGestureRecognizer {
        weak var surface: UIView?
        var center = CGPoint.zero
        var phase: UIGestureRecognizer.State = .began
        override var state: UIGestureRecognizer.State {
            get { phase }
            set { phase = newValue }
        }
        override var numberOfTouches: Int { phase == .ended ? 0 : 2 }
        override func location(in view: UIView?) -> CGPoint { surface?.convert(center, to: view) ?? .zero }
        override func location(ofTouch i: Int, in view: UIView?) -> CGPoint {
            surface?.convert(CGPoint(x: center.x + (i == 0 ? -18 : 18), y: center.y), to: view) ?? .zero
        }
    }

    @MainActor
    func testFirstRotationDoesNotSelectAndCompletedOneFingerTextDragStillUndoesWithoutResurrection() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let c = makeBoard(url)
        c.apply(BoardBlock(kind: .text, text: "Lesson"))
        let item = try XCTUnwrap(c.activeBlock)
        let z = c.canvas.zoomScale
        let centre = c.canvas.convert(CGPoint(x: (item.frame.midX + c.inkOrigin.x) * z,
                                               y: (item.frame.midY + c.inkOrigin.y) * z), to: c.view)
        c.selected = nil
        c.undoManager?.removeAllActions()
        let turn = FirstRotation()
        turn.surface = c.view; turn.center = centre
        c.turnObject(turn)
        turn.rotation = .pi / 6
        turn.phase = .changed; c.turnObject(turn)
        turn.phase = .ended; c.turnObject(turn)
        XCTAssertEqual(c.blocks, [item]); XCTAssertNil(c.selected)
        XCTAssertFalse(c.undoManager?.canUndo ?? true)
        let drag = InitialObjectDrag()
        drag.surface = c.view; drag.center = centre
        c.dragBlock(drag)
        drag.offset = CGPoint(x: 24, y: 10); drag.phase = .changed; c.dragBlock(drag)
        drag.phase = .ended; c.dragBlock(drag)
        let moved = try XCTUnwrap(c.activeBlock)
        XCTAssertEqual(moved.id, item.id)
        XCTAssertEqual(moved.frame.minX, item.frame.minX + 24 / z, accuracy: 0.001)
        c.undo()
        XCTAssertEqual(c.blocks, [item])
        XCTAssertFalse(c.undoManager?.canUndo ?? true)
        c.selected = nil
        drag.phase = .began; c.dragBlock(drag)
        c.change(item.id, to: nil)
        drag.phase = .ended; c.dragBlock(drag)
        XCTAssertTrue(c.blocks.isEmpty)
        XCTAssertNil(c.selected)
    }

    @MainActor
    func testPinchAfterFirstFingerOnTextOrTableNavigatesWithoutSelectingOrSavingAnEdit() throws {
        let frame = CGRect(x: 220, y: 280, width: 300, height: 220)
        for item in [BoardBlock(kind: .text, frame: frame, text: "Class notes"),
                     BoardBlock(kind: .sheet, frame: frame, rows: [["A", "B"]])] {
            let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: url) }
            let store = BoardStore(url: url)
            try store.save(Board(center: CGPoint(x: frame.midX, y: frame.midY), blocks: [item]))
            let c = makeBoard(url)
            c.instrument = .move
            c.selected = nil
            c.undoManager?.removeAllActions()
            let before = try XCTUnwrap(c.blocks.first)
            let z = c.canvas.zoomScale
            let centre = c.canvas.convert(CGPoint(x: (frame.midX + c.inkOrigin.x) * z,
                                                  y: (frame.midY + c.inkOrigin.y) * z), to: c.view)
            let first = InitialObjectDrag()
            first.surface = c.view
            first.center = centre
            c.dragBlock(first)
            XCTAssertNil(c.selected)
            let pinch = FixturePinch()
            pinch.surface = c.view
            pinch.center = centre
            pinch.phase = .began; c.magnify(pinch)
            pinch.scale = 1.3
            pinch.phase = .changed; c.magnify(pinch)
            pinch.phase = .ended; c.magnify(pinch)
            first.phase = .ended; c.dragBlock(first)
            XCTAssertEqual(c.canvas.zoomScale, z * 1.3, accuracy: 0.001)
            XCTAssertNil(c.selected)
            XCTAssertEqual(c.blocks, [before])
            XCTAssertFalse(c.undoManager?.canUndo ?? true)
            c.save()
            XCTAssertEqual(try store.load().blocks, [before])
        }
    }

    @MainActor
    func testPinchOverPDFPreservesContinuousPaperAndRequiresSelectionForFlipPage() throws {
        let size = CGSize(width: 300, height: 350)
        let pdf = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: size)).pdfData { context in context.beginPage() }
        for (mode, select, edit) in [("single", true, false), ("flip", false, false), ("flip", true, true)] {
            let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: url) }
            let c = makeBoard(url)
            c.apply(BoardBlock(kind: .pdf, data: pdf, mode: mode, pdfSizes: [size]))
            let item = try XCTUnwrap(c.activeBlock)
            c.selected = select ? item.id : nil
            c.undoManager?.removeAllActions()
            let z = c.canvas.zoomScale
            let pinch = FixturePinch()
            pinch.surface = c.view
            pinch.center = c.canvas.convert(CGPoint(x: (item.frame.midX + c.inkOrigin.x) * z,
                                                    y: (item.frame.midY + c.inkOrigin.y) * z), to: c.view)
            pinch.phase = .began; c.magnify(pinch)
            pinch.scale = 1.2
            pinch.phase = .changed; c.magnify(pinch)
            pinch.phase = .ended; c.magnify(pinch)
            XCTAssertEqual(c.selected, select ? item.id : nil)
            XCTAssertEqual(c.canvas.zoomScale, edit ? z : z * 1.2, accuracy: 0.001)
            let after = try XCTUnwrap(c.blocks.first)
            XCTAssertEqual(after.frame.width, item.frame.width * (edit ? 1.2 : 1), accuracy: 0.001)
            XCTAssertEqual(after.data, pdf)
            XCTAssertEqual(c.undoManager?.canUndo, edit)
            if edit { c.undo(); XCTAssertEqual(c.blocks, [item]) }
        }
    }

    @MainActor
    func testPinchOnExplicitlySelectedTextResizesOnlyTheTextAndUndoesOnce() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let c = makeBoard(url)
        c.apply(BoardBlock(kind: .text, text: "Class notes"))
        let item = try XCTUnwrap(c.activeBlock)
        XCTAssertEqual(c.instrument, .move)
        let z = c.canvas.zoomScale
        let pinch = FixturePinch()
        pinch.surface = c.view
        pinch.center = c.canvas.convert(CGPoint(x: (item.frame.midX + c.inkOrigin.x) * z,
                                                y: (item.frame.midY + c.inkOrigin.y) * z), to: c.view)
        c.undoManager?.removeAllActions()
        pinch.phase = .began; c.magnify(pinch)
        pinch.scale = 1.2
        pinch.phase = .changed; c.magnify(pinch)
        pinch.phase = .ended; c.magnify(pinch)
        XCTAssertEqual(c.canvas.zoomScale, z)
        let resized = try XCTUnwrap(c.activeBlock)
        XCTAssertEqual(resized.id, item.id)
        XCTAssertEqual(resized.frame.width, item.frame.width * 1.2, accuracy: 0.001)
        XCTAssertEqual(resized.text, item.text)
        c.undo()
        XCTAssertEqual(c.blocks, [item])
        XCTAssertFalse(c.undoManager?.canUndo ?? true)
    }

    @MainActor
    func testPinchKeepsLastTwoTouchViewportOnLift() {
        let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let c = CanvasController(store: BoardStore(url: path))
        c.view.frame = CGRect(x: 0, y: 0, width: 1024, height: 768)
        c.view.layoutIfNeeded()
        if !c.ready { c.restore() }
        c.go(to: CGPoint(x: -1350, y: 370), animated: false)
        for scale: CGFloat in [1.8, 0.45, 14, 0.01, 8] {
            let focus = CGPoint(x: 223, y: 164)
            let end = CGPoint(x: 301, y: 211)
            let before = c.canvas.contentOffset
            let world = CGPoint(x: (before.x + focus.x) / c.canvas.zoomScale,
                                y: (before.y + focus.y) / c.canvas.zoomScale)
            c.beginBoardZoom(at: focus)
            c.updateBoardZoom(scale: scale, at: end, touches: 2)
            let offset = c.canvas.contentOffset
            let zoom = c.canvas.zoomScale
            XCTAssertEqual(world.x * zoom - offset.x, end.x, accuracy: 1)
            XCTAssertEqual(world.y * zoom - offset.y, end.y, accuracy: 1)
            c.updateBoardZoom(scale: .nan, at: focus, touches: 2)
            c.updateBoardZoom(scale: 0.1, at: .zero, touches: 1)
            c.endBoardZoom()
            XCTAssertEqual(c.canvas.contentOffset, offset)
            XCTAssertEqual(c.canvas.zoomScale, zoom)
            XCTAssertTrue(c.canvas.panGestureRecognizer.isEnabled)
            c.view.layoutIfNeeded()
            XCTAssertEqual(c.canvas.contentOffset, offset)
        }
    }

    @MainActor
    func testUnchangedBoardPinchPreservesTheSavedRevisionAndAnyPendingInk() throws {
        for pageLayout in [nil, NotePages()] as [NotePages?] {
            let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let path = root.appending(path: "unchanged-pinch.mwpk")
            let store = BoardStore(url: path)
            let ink = PKInk(.pen, color: .black)
            let original = mark(CGPoint(x: 90, y: 125), ink)
            _ = try store.save(Board(drawing: PKDrawing(strokes: [original]), zoom: 1.5,
                                     center: CGPoint(x: 280, y: 650), pages: pageLayout))
            let c = makeBoard(path)
            XCTAssertTrue(c.ready)
            XCTAssertEqual(c.status, .saved)
            let before = try store.journalFiles()
            let bytes = try Data(contentsOf: path)
            let beforeCenter = c.boardCenter, beforeZoom = c.canvas.zoomScale
            let gesture = FixturePinch()
            gesture.surface = c.view
            gesture.center = CGPoint(x: c.view.bounds.midX, y: c.view.bounds.midY)

            func stationaryPinch(_ terminal: UIGestureRecognizer.State) {
                gesture.phase = .began
                c.magnify(gesture)
                // UIKit can notify scrolling while the pan recognizer is being replaced.
                c.scrollViewDidScroll(c.canvas)
                gesture.phase = terminal
                c.magnify(gesture)
                c.scrollViewDidScroll(c.canvas)
                c.scrollViewDidZoom(c.canvas)
                XCTAssertEqual(c.boardCenter, beforeCenter)
                XCTAssertEqual(c.canvas.zoomScale, beforeZoom)
                XCTAssertTrue(c.canvas.panGestureRecognizer.isEnabled)
            }

            stationaryPinch(.cancelled)
            stationaryPinch(.ended)
            XCTAssertEqual(c.status, .saved)
            c.save()
            XCTAssertEqual(try store.journalFiles(), before)
            XCTAssertEqual(try Data(contentsOf: path), bytes)

            let more = mark(CGPoint(x: 140, y: 155), ink, seed: 9)
            c.replaceInk(PKDrawing(strokes: [original, more]))
            XCTAssertEqual(c.status, .pending)
            stationaryPinch(.cancelled)
            XCTAssertEqual(c.status, .pending, "An equal viewport must not clear the earlier content change")
            XCTAssertTrue(c.undoManager?.canUndo ?? false)
            c.save()
            XCTAssertNotEqual(try store.journalFiles(), before)
            XCTAssertEqual(try store.load().drawing.strokes.count, 2)
        }
    }

    @MainActor
    func testBoardPinchSavesRealClampingLateOffsetsAndAViewportSavedBeforeLift() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appending(path: "moving-pinch.mwpk")
        let store = BoardStore(url: path)
        _ = try store.save(Board(zoom: 1.25, center: CGPoint(x: 610, y: 725)))
        let c = makeBoard(path)
        XCTAssertTrue(c.ready)
        let gesture = FixturePinch()
        gesture.surface = c.view
        gesture.center = CGPoint(x: 280, y: 210)
        let initial = try store.journalFiles()
        let startingZoom = c.canvas.zoomScale
        gesture.phase = .began
        c.magnify(gesture)
        gesture.phase = .changed
        gesture.scale = 100
        c.magnify(gesture)
        XCTAssertNotEqual(c.canvas.zoomScale, startingZoom)
        gesture.phase = .ended
        c.magnify(gesture)
        let landedCenter = c.boardCenter, landedZoom = c.canvas.zoomScale
        XCTAssertEqual(landedZoom, Board.magnification.upperBound)
        c.save()
        let landed = try store.journalFiles()
        XCTAssertNotEqual(landed, initial)
        let saved = try store.load()
        XCTAssertEqual(saved.center, landedCenter)
        XCTAssertEqual(saved.zoom, landedZoom)

        // Equal terminal callbacks don't write again, but an actual late UIKit
        // coordinate change does. Verify the final geometry after PencilKit applies it.
        c.scrollViewDidScroll(c.canvas)
        c.scrollViewDidZoom(c.canvas)
        XCTAssertEqual(c.boardCenter, landedCenter)
        XCTAssertEqual(c.canvas.zoomScale, landedZoom)
        XCTAssertEqual(c.status, .saved)

        // At the exact maximum, further scaling cannot change zoom, but a
        // moving two-finger center is still real paper navigation and must save.
        gesture.phase = .began
        c.magnify(gesture)
        gesture.center = CGPoint(x: 355, y: 257)
        gesture.phase = .changed
        gesture.scale = 2
        c.magnify(gesture)
        gesture.phase = .ended
        c.magnify(gesture)
        let movedAtLimit = c.boardCenter
        XCTAssertEqual(c.canvas.zoomScale, landedZoom)
        XCTAssertNotEqual(movedAtLimit, landedCenter)
        c.save()
        XCTAssertEqual(try store.load().center, movedAtLimit)

        let offset = c.canvas.contentOffset
        c.canvas.setContentOffset(CGPoint(x: offset.x + 48, y: offset.y + 32), animated: false)
        c.scrollViewDidScroll(c.canvas)
        let lateCenter = c.boardCenter
        XCTAssertNotEqual(lateCenter, movedAtLimit)
        XCTAssertEqual(c.status, .pending)
        c.save()
        XCTAssertEqual(try store.load().center, lateCenter)

        gesture.phase = .began
        c.magnify(gesture)
        gesture.phase = .changed
        gesture.scale = 0.5
        c.magnify(gesture)
        let earlyCenter = c.boardCenter, earlyZoom = c.canvas.zoomScale
        XCTAssertNotEqual(earlyZoom, landedZoom)
        XCTAssertEqual(c.status, .saved)
        c.save()  // leaving or locking can synchronize before UIKit ends the gesture
        XCTAssertEqual(try store.load().center, earlyCenter)
        XCTAssertEqual(try store.load().zoom, earlyZoom)
        let beforeLift = try store.journalFiles()
        gesture.phase = .ended
        c.magnify(gesture)
        XCTAssertEqual(c.boardCenter, earlyCenter)
        XCTAssertEqual(c.canvas.zoomScale, earlyZoom)
        c.save()
        XCTAssertEqual(try store.journalFiles(), beforeLift)

        // A clean notebook must also preserve a true move when the scene
        // goes inactive before UIKit's recognizer reaches its terminal phase.
        gesture.phase = .began
        c.magnify(gesture)
        gesture.phase = .changed
        gesture.scale = 0.75
        c.magnify(gesture)
        let inactiveCenter = c.boardCenter, inactiveZoom = c.canvas.zoomScale
        XCTAssertNotEqual(inactiveZoom, earlyZoom)
        XCTAssertEqual(c.status, .saved, "Only the real inactivity entry may checkpoint this active move")
        c.saveForInactivity()
        let start = ContinuousClock.now
        while c.status == .pending && start.duration(to: .now) < .seconds(8) {
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertEqual(c.status, .saved)
        XCTAssertEqual(try store.load().center, inactiveCenter)
        XCTAssertEqual(try store.load().zoom, inactiveZoom)
        let beforeInactiveLift = try store.journalFiles()
        gesture.phase = .ended
        c.magnify(gesture)
        XCTAssertEqual(c.boardCenter, inactiveCenter)
        XCTAssertEqual(c.canvas.zoomScale, inactiveZoom)
        c.save()
        XCTAssertEqual(try store.journalFiles(), beforeInactiveLift)
    }

    @MainActor
    func testPinchReturnToStartingViewportPreservesInkAfterAMidGestureAutosave() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appending(path: "pinch-over-ink-save.mwpk")
        let store = BoardStore(url: path)
        _ = try store.save(Board(zoom: 1.25, center: CGPoint(x: 610, y: 725)))
        let c = makeBoard(path)
        let center = c.boardCenter, zoom = c.canvas.zoomScale, offset = c.canvas.contentOffset
        let focus = CGPoint(x: 240, y: 215)

        c.replaceInk(PKDrawing(strokes: [mark(CGPoint(x: 180, y: 190), PKInk(.pen, color: .black))]))
        XCTAssertEqual(c.status, .pending)
        c.beginBoardZoom(at: focus)
        c.updateBoardZoom(scale: 1.6, at: focus, touches: 2)
        let middle = c.boardCenter, middleZoom = c.canvas.zoomScale
        XCTAssertNotEqual(middleZoom, zoom)

        let start = ContinuousClock.now
        while c.status == .pending && start.duration(to: .now) < .seconds(8) {
            try await Task.sleep(for: .milliseconds(30))
        }
        let written = try store.load()
        XCTAssertEqual(c.status, .saved)
        XCTAssertEqual(written.drawing.strokes.count, 1)
        XCTAssertEqual(written.center, middle)
        XCTAssertEqual(written.zoom, middleZoom)

        c.updateBoardZoom(scale: 1, at: focus, touches: 2)
        c.canvas.setContentOffset(offset, animated: false)
        XCTAssertEqual(c.boardCenter, center)
        XCTAssertEqual(c.canvas.zoomScale, zoom)
        c.endBoardZoom()
        XCTAssertEqual(c.status, .pending)
        c.save()
        let restored = try store.load()
        XCTAssertEqual(restored.drawing.strokes.count, 1)
        XCTAssertEqual(restored.center, center)
        XCTAssertEqual(restored.zoom, zoom)
    }

    @MainActor
    func testDiagramIsOneSelectableBlockAndSplitsAfterRotation() throws {
        let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let c = CanvasController(store: BoardStore(url: path))
        c.view.frame = CGRect(x: 0, y: 0, width: 1024, height: 768)
        c.view.layoutIfNeeded()
        if !c.ready { c.restore() }
        let diagram = try TutorDiagram.template(["layout": "geometry", "shape": "triangle", "label": "ABC"])
        let spec = try JSONSerialization.jsonObject(with: JSONEncoder().encode(diagram))
        let output = try Tutor.output(["kind": "diagram", "title": "ABC", "place": true, "diagram": spec], previous: nil)
        let turn = TutorTurn(question: "", answer: "", sources: [], output: output, diagram: diagram)
        c.addLesson(try turn.boardItem(), beside: nil)
        XCTAssertEqual(c.blocks.count, 1)
        XCTAssertEqual(c.hit(c.boardCenter)?.id, c.selected)
        var item = try XCTUnwrap(c.activeBlock)
        let center = c.boardCenter
        item.frame.size = CGSize(width: 320, height: 200)
        item.center(at: center)
        item.rotation = .pi / 2
        c.apply(item)
        let decoded = try PropertyListDecoder().decode(BoardBlock.self, from: PropertyListEncoder().encode(item))
        XCTAssertEqual(decoded.diagram, diagram)
        for chunked in [false, true] {
            let data = try WebBoard.export(c.scene, visible: c.visible, forceVersion5: chunked)
            let restored = try WebBoard.read(data, viewport: c.canvas.bounds.size)
            let synced = try XCTUnwrap(restored.blocks.first)
            XCTAssertEqual(synced.diagram, diagram)
            XCTAssertEqual(synced.rotation, item.rotation, accuracy: 0.0001)
            XCTAssertEqual(synced.data, item.data)
        }
        XCTAssertEqual(c.hit(CGPoint(x: center.x, y: center.y + 140))?.id, item.id)
        XCTAssertNil(c.hit(CGPoint(x: center.x + 140, y: center.y)))
        c.undoManager?.removeAllActions()
        try c.splitDiagram(item)
        XCTAssertEqual(c.drawing.strokes.count, 1)
        XCTAssertEqual(c.blocks.first?.text, "ABC")
        XCTAssertEqual(c.blocks.first?.size, 7.5)
        XCTAssertEqual(c.blocks.first?.rotation, item.rotation)
        c.undo()
        XCTAssertEqual(c.blocks, [item])
        XCTAssertTrue(c.drawing.strokes.isEmpty)
        item.frame.size = CGSize(width: 128, height: 80)
        item.center(at: center)
        c.apply(item)
        try c.splitDiagram(item)
        let caption = try XCTUnwrap(c.blocks.first)
        XCTAssertGreaterThan(caption.frame.height, 12 + caption.size)
        let inset = CGPoint(x: 6 - caption.frame.width / 2, y: 6 - caption.frame.height / 2)
            .applying(CGAffineTransform(rotationAngle: caption.rotation))
        let label = try XCTUnwrap(diagram.labels.first)
        XCTAssertEqual(caption.frame.midX + inset.x, center.x - (label.y - 10 - 200) * 0.2, accuracy: 0.01)
        XCTAssertEqual(caption.frame.midY + inset.y, center.y + (label.x - 320) * 0.2, accuracy: 0.01)
    }

    func testDeviceReportKeepsOnlyAppRelativeFrames() throws {
        let frame = #"{"callStacks":[{"threadAttributed":true,"callStackRootFrames":[{"binaryName":"UIKitCore","address":1234,"subFrames":[{"binaryName":"MilesWrite","offsetIntoBinaryTextSegment":42,"address":9999}]}]}]}"#
        let result = DiagnosticHistory.appFrames(Data(frame.utf8))
        XCTAssertNil(result.0)
        XCTAssertEqual(result.1, [42])
    }
}

extension PencilTests {
    @MainActor
    func testSaveDetectsSameCountEditBeforeDrawingChangeCallback() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let c = makeBoard(url)
        c.replaceInk(PKDrawing(strokes: [mark(CGPoint(x: 32, y: 68), PKInk(.pen, color: .black))]))
        c.save()
        c.canvasViewDidBeginUsingTool(c.canvas)
        XCTAssertFalse(c.mayReload)
        var moved = c.canvas.drawing
        let t = CGAffineTransform(translationX: 256, y: -150)
        let transform = moved.strokes[0].transform.concatenating(t)
        moved.strokes[0].transform = transform
        c.canvas.drawing = moved
        c.canvasViewDidEndUsingTool(c.canvas)
        c.save()
        let disk = try BoardStore(url: url).load()
        XCTAssertEqual(disk.drawing.strokes.count, 1)
        XCTAssertEqual(disk.drawing.bounds.midX, 290.5, accuracy: 4)
        XCTAssertEqual(disk.drawing.bounds.midY, -82, accuracy: 4)
    }

    @MainActor
    func testOriginIncludesDistantInkAndObjectsWhenOpeningAtHome() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let point = CGPoint(x: -90_000, y: 120)
        let stroke = mark(point, PKInk(.pen, color: .black))
        var note = BoardBlock(kind: .text, frame: CGRect(x: 0, y: -85_000, width: 240, height: 120))
        note.text = "North"
        let board = Board(drawing: PKDrawing(strokes: [stroke]), zoom: 0.125, blocks: [note])
        try BoardStore(url: url).save(board)
        let c = makeBoard(url)
        XCTAssertTrue(c.ready)
        XCTAssertGreaterThan(c.canvas.drawing.bounds.minX, 0)
        XCTAssertGreaterThan(c.inkOrigin.y + note.canvasBounds.minY, 0)
        for target in [point, note.frame.origin, board.center] {
            c.go(to: target, animated: false)
            XCTAssertEqual(c.boardCenter.x, target.x, accuracy: 4)
            XCTAssertEqual(c.boardCenter.y, target.y, accuracy: 4)
        }
        XCTAssertLessThan(c.drawing.bounds.minX, -89_990)
    }

    @MainActor
    func testAllBrushesStayNativeAtMinimumZoomAndAcrossRulerAutosave() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = BoardStore(url: url)
        var board = Board()
        board.zoom = 0.125
        try store.save(board)
        let c = makeBoard(url)
        XCTAssertEqual(c.zoomPercent, 13)
        XCTAssertLessThan(c.visible.minX, 0)
        XCTAssertGreaterThan(c.canvas.bounds.minX, 0)
        XCTAssertGreaterThan(c.canvas.contentSize.width, c.canvas.bounds.maxX)
        let types: [(String, PKInkingTool.InkType)] = [("毛笔", .fountainPen), ("单线", .monoline), ("铅笔", .pencil)]
        for (style, type) in types {
            c.tools.style = style
            XCTAssertEqual((c.canvas.tool as? PKInkingTool)?.inkType, type)
            if #available(iOS 18.0, *) { XCTAssertTrue(c.canvas.isDrawingEnabled) }
            else { XCTAssertTrue(c.canvas.drawingGestureRecognizer.isEnabled) }
        }
        c.save()
        c.canvas.isRulerActive = true
        c.configureTool()
        try write(c, at: CGPoint(x: -512, y: 50))
        XCTAssertFalse(c.mayReload)
        await Task.yield()
        c.canvas.isRulerActive = false
        c.configureTool()
        try write(c, at: CGPoint(x: 20, y: 100), delayNotification: true)
        for _ in 0..<120 {
            if c.status == .saved && !c.inkBusy { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(c.status, .saved)
        let disk = try store.load()
        XCTAssertEqual(disk.drawing.strokes.count, 2)
        XCTAssertLessThan(disk.drawing.bounds.minX, -500)
        XCTAssertGreaterThan(disk.drawing.bounds.maxX, 20)
        c.instrument = .marker
        XCTAssertEqual((c.canvas.tool as? PKInkingTool)?.inkType, .marker)
        try write(c, at: c.boardCenter, delayNotification: true)
        c.save()
        XCTAssertEqual(try store.load().drawing.strokes.count, 3)
        let reopened = makeBoard(url)
        for zoom: CGFloat in [1, 0.25, 0.125, 2, 1] {
            reopened.setZoom(zoom)
            XCTAssertEqual(reopened.canvas.drawing.strokes.count, 3)
            XCTAssertLessThan(reopened.drawing.bounds.minX, -500)
            XCTAssertEqual(reopened.boardCenter.x, board.center.x, accuracy: 4)
        }
    }

    @MainActor
    func testRepeatedShortStrokesAndDarkPaperRoundTrip() async throws {
        let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let c = CanvasController(store: BoardStore(url: path))
        c.view.frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        c.view.layoutIfNeeded()
        if !c.ready { c.restore() }
        c.paper = .dark
        XCTAssertTrue(c.darkPaper)
        XCTAssertTrue(Paper.dots.isDark(in: UITraitCollection(userInterfaceStyle: .dark)))
        XCTAssertFalse(Paper.warm.isDark(in: UITraitCollection(userInterfaceStyle: .dark)))
        XCTAssertEqual(c.cursor.color.inkHex, "#FFFFFF")
        for zoom: CGFloat in [0.22, 0.27] {
            c.setZoom(zoom)
            for i in 0..<12 {
                try write(c, at: c.boardCenter, delayNotification: i.isMultiple(of: 2))
                c.canvasViewDrawingDidChange(c.canvas)
            }
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertEqual(c.drawing.strokes.count, 24)
        c.instrument = .lasso
        XCTAssertEqual(c.canvas.drawing.strokes.first?.ink.color.inkHex, "#FFFFFF")
        let saved = try PKDrawing(data: c.drawing.dataRepresentation())
        XCTAssertEqual(saved.strokes.first?.ink.color.inkHex, "#000000")
        let exported = Paper.displayDrawing(saved, dark: true)
        XCTAssertEqual(exported.strokes.first?.ink.color.inkHex, "#FFFFFF")
        XCTAssertEqual(Paper.displayDrawing(saved, dark: false).strokes.first?.ink.color.inkHex, "#000000")
        c.paper = .plain
        XCTAssertEqual(c.canvas.drawing.strokes.first?.ink.color.inkHex, "#000000")
        let blue = UIColor(inkHex: "#265EBB")
        XCTAssertEqual(Paper.displayInk(blue, dark: true), blue)
        XCTAssertEqual(Paper.displayInk(.white, dark: true), .white)
    }
}

extension PencilTests {
    @MainActor
    func testAutomaticPaperRecolorsCommittedInkWithoutChangingTheArchive() async throws {
        let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let c = CanvasController(store: BoardStore(url: path))
        c.view.frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        c.view.layoutIfNeeded()
        c.paper = .dots
        let paper = try XCTUnwrap(c.view.subviews.compactMap { $0 as? PaperView }.first)
        @MainActor func switchPaper(_ style: UIUserInterfaceStyle) {
            paper.overrideUserInterfaceStyle = style
            paper.layoutIfNeeded()
            c.synchronizeAppearance()
        }
        switchPaper(.dark)
        XCTAssertTrue(c.darkPaper)
        try write(c, at: c.boardCenter)
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(c.drawing.strokes.first?.ink.color.inkHex, "#000000")
        XCTAssertEqual(c.canvas.drawing.strokes.first?.ink.color.inkHex, "#FFFFFF")
        switchPaper(.light)
        XCTAssertEqual(c.canvas.drawing.strokes.first?.ink.color.inkHex, "#000000")
        c.instrument = .lasso
        for style in [UIUserInterfaceStyle.dark, .light, .dark, .light] {
            switchPaper(style)
            XCTAssertEqual(c.canvas.drawing.strokes.first?.ink.color.inkHex, style == .dark ? "#FFFFFF" : "#000000")
            let saved = try PKDrawing(data: c.drawing.dataRepresentation())
            XCTAssertEqual(saved.strokes.first?.ink.color.inkHex, "#000000")
        }
        c.meter.stop()
    }

    @MainActor
    func testOnlyBlackIsAdaptedAndEqualDatesDoNotMixOriginalColors() throws {
        let point = PKStrokePoint(location: CGPoint(x: 12, y: 12), timeOffset: 0,
                                  size: CGSize(width: 4, height: 4), opacity: 1, force: 1, azimuth: 0, altitude: 1)
        let path = PKStrokePath(controlPoints: [point], creationDate: Date())
        let colors: [UIColor] = [.black, .white, UIColor(inkHex: "#265EBB")]
        let strokes = colors.enumerated().map { index, color in
            PKStroke(ink: PKInk(.pen, color: color), path: path, mask: nil, randomSeed: UInt32(index + 1))
        }
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let c = CanvasController(store: BoardStore(url: url))
        c.view.frame = CGRect(x: 0, y: 0, width: 600, height: 400)
        c.view.layoutIfNeeded()
        c.paper = .dark
        c.replaceInk(PKDrawing(strokes: strokes))
        XCTAssertEqual(c.canvas.drawing.strokes.map { $0.ink.color.inkHex }, ["#FFFFFF", "#FFFFFF", "#265EBB"])
        let source = ["#000000", "#FFFFFF", "#265EBB"]
        XCTAssertEqual(c.drawing.strokes.map { $0.ink.color.inkHex }, source)
        c.paper = .plain
        XCTAssertEqual(c.canvas.drawing.strokes.map { $0.ink.color.inkHex }, source)
    }
}

extension PencilTests {
    @MainActor
    func testNativePenCanSummonWithoutChangingInkOrLeavingHover() throws {
        let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let c = CanvasController(store: BoardStore(url: path))
        c.view.frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        c.view.layoutIfNeeded()
        if !c.ready { c.restore() }
        let standalone = PKCanvasView()
        let cursor = PencilCursor()
        cursor.attach(to: standalone)
        let tip = try XCTUnwrap(standalone.layer.sublayers?.last as? CAShapeLayer)
        tip.path = UIBezierPath(ovalIn: CGRect(x: 10, y: 20, width: 4, height: 4)).cgPath
        tip.shadowPath = tip.path
        cursor.inContact = true
        XCTAssertNil(tip.path)
        XCTAssertNil(tip.shadowPath)
        for style in ["单线", "毛笔"] {
            c.tools.style = style
            XCTAssertTrue(c.observesNativeKnot)
            c.trace.onContactChanged?(true)
            XCTAssertTrue(c.cursor.inContact)
            c.trace.onContactChanged?(false)
            XCTAssertFalse(c.cursor.inContact)
            c.askGesture = false
            XCTAssertFalse(c.observesNativeKnot)
            c.askGesture = true
        }
        for zoom: CGFloat in [0.36, 0.62, 1, 2] {
            c.setZoom(zoom)
            let center = CGPoint(x: 8400, y: 9600)
            c.go(to: center, animated: false)
            XCTAssertGreaterThan(c.canvas.contentSize.width, c.canvas.bounds.maxX)
            XCTAssertGreaterThan(c.canvas.contentSize.height, c.canvas.bounds.maxY)
            XCTAssertEqual(c.boardCenter.x, center.x, accuracy: 2)
            XCTAssertEqual(c.boardCenter.y, center.y, accuracy: 2)
            var samples = [InkSample]()
            for i in 0...48 {
                let t = CGFloat(i) * .pi / 12
                let point = CGPoint(x: center.x + cos(t) * 12 / zoom, y: center.y + sin(t) * 12 / zoom)
                samples.append(InkSample(point: point, time: Double(i) / 120, force: 0.5, altitude: 1, azimuth: 0, roll: 0))
            }
            let knot = try XCTUnwrap(InkModel.inkKnot(in: samples, zoom: zoom))
            XCTAssertEqual(knot.center.x, center.x, accuracy: 0.01)
            XCTAssertEqual(knot.center.y, center.y, accuracy: 0.01)
            XCTAssertNil(InkModel.inkKnot(in: Array(samples.prefix(5)), zoom: zoom))
        }
        c.instrument = .eraser
        XCTAssertFalse(c.observesNativeKnot)
        XCTAssertTrue(c.drawing.strokes.isEmpty)
        c.meter.stop()
    }

    @MainActor
    func testNativeDrawingTools() throws {
        let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let c = CanvasController(store: BoardStore(url: path))
        c.view.frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        c.view.layoutIfNeeded()
        if !c.ready { c.restore() }
        for style in ["铅笔", "钢笔", "单线", "毛笔", "蜡笔", "芦苇笔", "水彩"] {
            c.tools.style = style
            XCTAssertTrue(c.canvas.tool is PKInkingTool)
        }
        c.instrument = .marker
        XCTAssertEqual((c.canvas.tool as? PKInkingTool)?.inkType, .marker)
        c.instrument = .eraser
        XCTAssertTrue(c.canvas.tool is PKEraserTool)
    }

    @MainActor
    func testIdleMonitorStopsAndReactivates() async throws {
        let meter = FrameMonitor()
        meter.observePower()
        defer { meter.stop() }
        meter.tick(lowPower: false)
        XCTAssertTrue(meter.driving)
        let deadline = ContinuousClock.now + .seconds(3)
        while meter.driving && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(meter.driving)
        XCTAssertEqual(meter.fps, 0)
        meter.setActive(false)
        meter.tick(lowPower: false)
        XCTAssertFalse(meter.driving)
        meter.setActive(true)
        meter.tick(lowPower: false)
        XCTAssertTrue(meter.driving)
    }
}

extension PencilTests {
    @MainActor
    func testGraphCanBeSelectedEditedUndoneRedoneAndReopened() throws {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString).appending(path: "graph.mwpk")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let creator = makeBoard(url)
        let item = try MathGraph.market.block(BoardBlock(kind: .image, frame: .init(x: 0, y: 0, width: 560, height: 320)))
        creator.apply(item)
        creator.save()
        XCTAssertEqual(creator.status, .saved)
        // An insertion and an edit in the same run loop form one UndoManager group.
        // Select the saved object in a new editing session with its own undo stack.
        let editor = makeBoard(url)
        let placed = try XCTUnwrap(editor.blocks.first)
        XCTAssertEqual(placed.id, item.id)
        editor.selected = placed.id
        var graph = try XCTUnwrap(placed.mathGraph)
        let previous = graph.width
        graph.width = previous * 1.25
        editor.apply(try graph.block(placed), centerNew: false)
        XCTAssertEqual(editor.blocks.first?.mathGraph?.width, graph.width)
        editor.undo()
        XCTAssertEqual(editor.blocks.first?.mathGraph?.width, previous)
        editor.redo()
        editor.save()
        let reopened = makeBoard(url)
        XCTAssertEqual(reopened.blocks.map(\.id), [placed.id])
        XCTAssertEqual(reopened.blocks.first?.frame, placed.frame)
        XCTAssertEqual(reopened.blocks.first?.mathGraph, graph)
    }

    @MainActor func testEditableMathGraphSurvivesBothBoardFormatsAndPDF() throws {
        let graph = MathGraph.market
        let frame = CGRect(x: 220, y: 230, width: 540, height: 360)
        let item = try graph.block(BoardBlock(kind: .image, frame: frame))
        XCTAssertTrue(item.valid)
        XCTAssertNotNil(item.data.flatMap { UIImage(data: $0) })
        let scene = Board(blocks: [item])
        let copy = try BoardStore.decode(BoardStore.encode(scene))
        XCTAssertEqual(copy.blocks.first?.mathGraph, graph)
        for chunked in [false, true] {
            let file = try WebBoard.export(copy, visible: .zero, forceVersion5: chunked)
            let decoded = try WebBoard.read(file, viewport: frame.size)
            XCTAssertEqual(decoded.blocks.first?.mathGraph, graph)
        }
        let pdf = GraphDrawing(graph: graph, size: frame.size).pdf()
        XCTAssertTrue(pdf.starts(with: Data("%PDF".utf8)))
        let newer = try GraphArchive(raw: Data(#"{"version":2,"future":true}"#.utf8))
        XCTAssertNil(newer.graph)
        XCTAssertThrowsError(try GraphArchive(raw: Data(#"{"version":1}"#.utf8)))
    }
}

extension PencilTests {
    @MainActor
    func testFormulaBitmapEraserAndPenReuseTheOriginalPad() throws {
        let pad = PKCanvasView()
        let point = PKStrokePoint(location: CGPoint(x: 20, y: 20), timeOffset: 0,
                                  size: CGSize(width: 3, height: 3), opacity: 1, force: 1, azimuth: 0, altitude: 1)
        let path = PKStrokePath(controlPoints: [point], creationDate: Date())
        pad.drawing = PKDrawing(strokes: [PKStroke(ink: PKInk(.pen, color: .black), path: path)])
        GraphFormulaPad.selectTool(on: pad, erasing: true)
        let eraser = try XCTUnwrap(pad.tool as? PKEraserTool)
        // PKCanvasView may bridge a width-configured bitmap tool back as
        // fixedWidthBitmap. Both erase locally, unlike the vector tool.
        XCTAssertTrue(eraser.eraserType == .fixedWidthBitmap || eraser.eraserType == .bitmap)
        XCTAssertEqual(eraser.width, PKEraserTool(.bitmap, width: 16).width, accuracy: 0.01)
        GraphFormulaPad.selectTool(on: pad, erasing: false)
        let pen = try XCTUnwrap(pad.tool as? PKInkingTool)
        XCTAssertEqual(pen.inkType, .pen)
        XCTAssertEqual(pen.width, 3.5)
        XCTAssertEqual(pad.drawing.strokes.count, 1)
    }

    @MainActor
    func testSystemSketchPreservesCoordinatesAndColor() throws {
        let view = GraphViewport(MathGraph(), CGSize(width: 400, height: 300))
        var stroke = mark(CGPoint(x: 14, y: 17), PKInk(.monoline, color: .black))
        stroke.transform = CGAffineTransform(translationX: 36, y: 10)
        let item = try XCTUnwrap(view.sketch(stroke, color: 2))
        XCTAssertEqual(item.points, [view.math(CGPoint(x: 50, y: 27)), view.math(CGPoint(x: 55, y: 27))])
        XCTAssertEqual(item.color, 2)
    }

    @MainActor
    func testPlacedGraphUsesFullBackingThroughEveryZoomFrame() throws {
        let size = CGSize(width: 3200, height: 3430)
        var source = MathGraph()
        source.layers = [GraphLayer(kind: .formula, text: "x^2+y^2=9")]
        let block = try source.block(BoardBlock(kind: .image, frame: CGRect(origin: .zero, size: size)))
        let stored = try XCTUnwrap(block.mathGraph)
        let surface = BoardGraphImage.Surface(frame: block.frame)
        surface.display(stored, frameSize: size, dark: false)
        let original = try XCTUnwrap(surface.image)
        let backing = try XCTUnwrap(original.cgImage)
        XCTAssertEqual(max(backing.width, backing.height), 1400)
        let host = UIView()
        host.addSubview(surface)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        for zoom: CGFloat in [0.145, 0.15, 0.226, 0.3, 0.145] {
            host.bounds = CGRect(x: 0, y: 0, width: size.width * zoom, height: size.height * zoom)
            surface.center = CGPoint(x: host.bounds.midX, y: host.bounds.midY)
            surface.transform = CGAffineTransform(scaleX: zoom, y: zoom)
            surface.display(stored, frameSize: size, dark: false)
            XCTAssertTrue(surface.image === original)
            host.layoutIfNeeded()
            // Draw the first frame immediately. All four corners must be painted.
            let frame = UIGraphicsImageRenderer(size: host.bounds.size, format: format).image {
                host.layer.render(in: $0.cgContext)
            }
            let raster = try XCTUnwrap(frame.cgImage)
            for x in [12, raster.width - 13] {
                for y in [12, raster.height - 13] {
                    let pixel = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                        bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                    let corner = try XCTUnwrap(raster.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
                    pixel.draw(corner, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                    XCTAssertEqual(pixel.data?.load(fromByteOffset: 3, as: UInt8.self), 255)
                }
            }
        }
        surface.display(stored, frameSize: size, dark: true)
        XCTAssertFalse(surface.image === original)
        XCTAssertEqual(stored, source)
    }

    @MainActor
    func testLassoSketchModesPreserveSeparateTransformedInkAndEditableCircle() throws {
        let points = (0...96).map { i -> PKStrokePoint in
            let t = Double(i) * .pi / 48
            return PKStrokePoint(location: CGPoint(x: 200 + 80 * cos(t), y: 230 + 80 * sin(t)),
                timeOffset: Double(i) / 100, size: CGSize(width: 3, height: 3),
                opacity: 1, force: 1, azimuth: 0, altitude: 1)
        }
        let path = PKStrokePath(controlPoints: points, creationDate: Date())
        let first = PKStroke(ink: PKInk(.pen, color: .black), path: path)
        let second = PKStroke(ink: PKInk(.pen, color: .blue), path: path,
                              transform: CGAffineTransform(translationX: 190, y: 0), mask: nil)
        let ink = PKDrawing(strokes: [first, second])
        let graph = try XCTUnwrap(GraphSketch.selection(ink))
        let proposal = try GraphSketch.preview(graph, only: nil, count: nil)
        XCTAssertEqual(proposal.fits.map(\.shape), [.circle, .circle])
        XCTAssertLessThan(try XCTUnwrap(proposal.fits.first?.center).x, 0)
        XCTAssertGreaterThan(try XCTUnwrap(proposal.fits.last?.center).x, 0)
        let sampled = try GraphSketch.preview(graph, only: graph.layers[0].id, count: 24)
        XCTAssertEqual(sampled.fits.first?.layer.points.count, 24)
        XCTAssertEqual(sampled.graph.layers[1], graph.layers[1])
        XCTAssertEqual(ink.strokes.count, 2)
        let block = try proposal.graph.block(BoardBlock(kind: .image))
        XCTAssertEqual(try XCTUnwrap(block.mathGraph), proposal.graph)
    }

    func testImplicitHyperbolaKeepsOrderedBoundariesWithAndWithoutFill() throws {
        let graph = MathGraph()
        let view = GraphViewport(graph, CGSize(width: 160, height: 128))
        func paths(_ equation: String) throws -> (lines: [[GraphPoint]], fills: [[GraphPoint]]) {
            let curve = try XCTUnwrap(GraphFunction(GraphLayer(kind: .formula, text: equation), graph))
            var lines = [[GraphPoint]](), fills = [[GraphPoint]]()
            curve.contours(view) { points, shaded in
                if shaded { fills.append(points) } else { lines.append(points) }
            }
            return (lines, fills)
        }
        let line = try paths("x*y=1")
        let shaded = try paths("x*y<=1")
        XCTAssertFalse(line.lines.isEmpty)
        XCTAssertTrue(line.fills.isEmpty)
        XCTAssertEqual(line.lines, shaded.lines)
        XCTAssertTrue(line.lines.allSatisfy { $0.count == 2 })
        XCTAssertFalse(shaded.fills.isEmpty)
        XCTAssertTrue(shaded.fills.allSatisfy { (3...4).contains($0.count) })
        let pole = try paths("1/(x+y)=0")
        XCTAssertTrue(pole.lines.isEmpty)
        XCTAssertTrue(pole.fills.isEmpty)
    }

    func testGraphTutorKeepsEntireCurvesAndRespectsImplicitDomains() throws {
        var source = MathGraph()
        for count in [30, 128] {
            let points = (0..<count).map { GraphPoint(Double($0) / 5, Double($0)) }
            source.layers = [GraphLayer(kind: .spline, points: points)]
            let copy = try GraphProposal.read(GraphTutor.context(source), base: source).0
            XCTAssertEqual(copy.layers, source.layers)
        }
        for language in ["zh-Hans", "zh-Hant", "en"] {
            let graphPrompt = try TutorPrompts.text("native.graph", language: language)
            XCTAssertLessThan(graphPrompt.utf16.count, 1490, "Graph prompt in \(language)")
        }
        let half = GraphLayer(kind: .formula, text: "x^2+y^2=9", lower: 0, upper: 3)
        let circle = try XCTUnwrap(GraphFunction(half, source))
        let view = GraphViewport(source, CGSize(width: 640, height: 480))
        XCTAssertFalse(circle.hitsContour(GraphPoint(-3, 0), in: view))
        XCTAssertTrue(circle.hitsContour(GraphPoint(3, 0), in: view))
    }

    func testGraphTutorProposalsRequireAnExplicitRequestAndValidPoints() throws {
        XCTAssertTrue(GraphTutor.requestsGraph("帮我把手绘的线拉直", continuing: false))
        XCTAssertTrue(GraphTutor.requestsGraph("按草稿画一个椭圆", continuing: false))
        XCTAssertTrue(GraphTutor.requestsGraph("draw a circle", continuing: false))
        XCTAssertFalse(GraphTutor.requestsGraph("不要画圆，解释一下", continuing: false))
        XCTAssertTrue(GraphTutor.requestsGraph("画供需曲线", continuing: false))
        XCTAssertTrue(GraphTutor.requestsGraph("plot y=x²", continuing: false))
        XCTAssertTrue(GraphTutor.requestsGraph("右移两个单位", continuing: true))
        XCTAssertFalse(GraphTutor.requestsGraph("不要画图，只解释函数", continuing: false))
        XCTAssertFalse(GraphTutor.requestsGraph("求函数的定义域", continuing: false))
        XCTAssertFalse(GraphTutor.requestsGraph("解释画布里的供需曲线", continuing: false))
        XCTAssertFalse(GraphTutor.requestsGraph("Don't plot y=2x, just explain it", continuing: false))
        var privateGraph = MathGraph()
        privateGraph.layers = [GraphLayer(kind: .formula, text: "y=k*x", hidden: true)]
        privateGraph.reconcile()
        XCTAssertFalse(GraphTutor.context(privateGraph).contains("k"))
        var geometry = MathGraph()
        geometry.layers = [GraphTriangle.make(geometry)]
        let copy = try GraphProposal.read(GraphTutor.context(geometry), base: MathGraph()).0
        XCTAssertEqual(GraphTriangle(copy.layers[0])?.area, 6)
        var market = MathGraph.market
        market.unitTax = 1.2
        let taxed = try GraphProposal.read(GraphTutor.context(market), base: MathGraph()).0
        XCTAssertEqual(taxed.unitTax, 1.2)
        let sample = #"{"axes":["Q","P"],"series":[{"name":"需求","equation":"P=10-Q"},{"name":"供给","equation":"P=Q"}]}"#
        let (draft, _) = try GraphProposal.read(sample, base: MathGraph())
        XCTAssertTrue(draft.valid && draft.guides)
        XCTAssertThrowsError(try GraphProposal.read(#"{"series":[{"kind":"line","points":[[1,0]]}]}"#, base: draft))
    }
}

extension PencilTests {
    func testOfflineGraphManualFallbackAndAmbiguity() async throws {
        let g = try await OfflineGraph.preview("y=x²\ny=2x",base:MathGraph())
        XCTAssertTrue(g.layers.allSatisfy { $0.color == GraphLayer.black })
        let colored = try await OfflineGraph.preview("y=9", base: g, color: 2)
        XCTAssertEqual(colored.layers.map(\.color), [GraphLayer.black, GraphLayer.black, 2])
        XCTAssertEqual(g.layers.count,2)
        do {
            _ = try await OfflineGraph.preview("画一条过原点的直线",base:MathGraph())
            XCTFail("Missing slope should require clarification")
        } catch let failure as GraphError {
            XCTAssertEqual(failure.reason, "请补充直线的斜率或另一个点。")
        }
    }
}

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
}

extension PencilTests {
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
}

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
            c.transformSelection(by: nil)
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
    func testDarkPaperDoesNotOverwriteEqualDateAndSeedColors() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let c = makeBoard(url)
        c.paper = .dark
        let date = Date()
        let black = mark(CGPoint(x: 30, y: 60), PKInk(.pen, color: .black), date: date)
        let red = mark(CGPoint(x: 80, y: 60), PKInk(.pen, color: .red), date: date)
        let white = mark(CGPoint(x: 30, y: 60), PKInk(.pen, color: .white), date: date)
        let secondBlack = mark(CGPoint(x: 140, y: 60), PKInk(.pen, color: .black), date: date)
        c.replaceInk(PKDrawing(strokes: [black, red, white, secondBlack]))
        var live = c.canvas.drawing.strokes
        XCTAssertEqual(live.map { $0.ink.color.inkHex }, ["#000000", "#FF0000", "#FFFFFF", "#FFFFFF"])
        live[3].mask = UIBezierPath(rect: CGRect(x: 137, y: 57, width: 7, height: 6))
        c.canvas.drawing = PKDrawing(strokes: live)
        c.canvasViewDrawingDidChange(c.canvas)
        let expected = ["#000000", "#FF0000", "#FFFFFF", "#000000"]
        XCTAssertEqual(c.drawing.strokes.map { $0.ink.color.inkHex }, expected)
        c.paper = .plain
        c.save()
        let reopened = try BoardStore(url: url).load()
        XCTAssertEqual(reopened.drawing.strokes.map { $0.ink.color.inkHex }, expected)
        XCTAssertNotNil(reopened.drawing.strokes.last?.mask)
    }

    @MainActor
    func testTutorPlanUsesNativeInkAndPreservesLaterPencilWork() throws {
        let center = CGPoint(x:520,y:480)
        let initial = mark(center,PKInk(.pen,color:.black))
        var board = Board(drawing:PKDrawing(strokes:[initial]),center:center)
        let focus = try XCTUnwrap(TutorFocus(board.drawing))
        var planner = TutorPlanner(base:board,focus:focus,catalog:TutorCatalog([]),capture:nil,
            previous:nil,source:nil,alphabet:[:],accent:"#FF1122")
        let steps = [TutorStep(action:.highlight,target:"selection"),
                     TutorStep(action:.circle,target:"row:1",brush:"fountain"),
                     TutorStep(action:.handwriting,target:"new",brush:"pencil",value:"x=2")]
        let plan = try planner.build(id:UUID(),steps:steps,seed:MathGraph(),revise:false)
        let preview = try plan.result(board,count:2)
        XCTAssertEqual(preview.drawing.strokes[1].ink.inkType,.marker)
        XCTAssertEqual(preview.drawing.strokes[2].ink.inkType,.fountainPen)
        let applied = try plan.result(board,count:3)
        XCTAssertEqual(applied.drawing.strokes.last?.ink.inkType,.pencil)
        let receipt = TutorReceipt(before:board,after:applied,parts:plan.parts)
        var later = applied
        let extra = mark(CGPoint(x:610,y:800),PKInk(.pen,color:.purple))
        later.drawing = PKDrawing(strokes:later.drawing.strokes + [extra])
        let restored = try receipt.restoring(later)
        XCTAssertEqual(restored.drawing.strokes.map(\.groupKey),[initial.groupKey,extra.groupKey])
        board.drawing = PKDrawing(strokes:[extra])
        XCTAssertThrowsError(try plan.result(board,count:3))
        XCTAssertThrowsError(try receipt.restoring(board))
    }

    @MainActor
    func testTutorIllustrationSharedSpaceAndPageOrder() throws {
        var planner = TutorPlanner(base:Board.notebook(),focus:nil,catalog:TutorCatalog([]),capture:nil,
            previous:nil,source:nil,alphabet:[:],accent:"#2255FF")
        let plan = try planner.build(id:UUID(),steps:[
            TutorStep(action:.newPage,target:"new"),
            TutorStep(action:.rectangle,target:"new",box:[0,0,300,200]),
            TutorStep(action:.arrow,target:"new",box:[350,0,300,200])
        ],seed:MathGraph(),revise:false)
        XCTAssertEqual(plan.parts.last?.page?.sheets.count,2)
        XCTAssertEqual(plan.parts[1].bounds.midY,plan.parts[2].bounds.midY,accuracy:3)
        XCTAssertGreaterThan(plan.parts[2].bounds.minX,plan.parts[1].bounds.maxX)
        XCTAssertNotNil(GraphTutor.literal("请画出 y=x²"))
        XCTAssertNil(GraphTutor.literal("不要画 y=x²"))
        XCTAssertNil(GraphTutor.literal("画 y=x² 并右移两格"))
    }
}

extension PencilTests {
    @MainActor
    func testTutorUsesSignedWorldCoordinatesOnlyOnInfiniteBoards() throws {
        let point = CGPoint(x:-900,y:-760)
        let original = mark(point,PKInk(.pen,color:.black))
        let board = Board(drawing:PKDrawing(strokes:[original]),center:point)
        let focus = try XCTUnwrap(TutorFocus(board.drawing))
        var planner = TutorPlanner(base:board,focus:focus,catalog:TutorCatalog([]),capture:nil,
                                   previous:nil,source:nil,alphabet:[:],accent:"#3344DD")
        let draft = try planner.build(id:UUID(),steps:[
            TutorStep(action:.circle,target:"selection"),
            TutorStep(action:.move,target:"selection",value:"[-100,-80]"),
            TutorStep(action:.text,target:"new",value:"Notes")
        ],seed:MathGraph(),revise:false)
        XCTAssertTrue(draft.parts.allSatisfy { $0.bounds.maxX < 0 && $0.bounds.maxY < 0 })
        let applied = try draft.result(board,count:3)
        XCTAssertEqual(applied.drawing.strokes[0].renderBounds.midX, original.renderBounds.midX-100,accuracy:0.25)
        XCTAssertEqual(applied.drawing.strokes[0].renderBounds.midY, original.renderBounds.midY-80,accuracy:0.25)
        let restored = try TutorReceipt(before:board,after:applied,parts:draft.parts).restoring(applied)
        XCTAssertTrue(BoardStore.hasPrefix(restored.drawing.strokes,board.drawing))
        XCTAssertTrue(restored.blocks.isEmpty)

        for (scene,region) in [(Board.notebook(), CGRect(x:-120,y:-50,width:80,height:32)),
                               (Board(), CGRect(x:-1e8,y:0,width:80,height:32)),
                               (Board(), CGRect(x:0,y:1e8,width:80,height:32))] {
            var invalid = TutorPlanner(base:scene,focus:nil,catalog:TutorCatalog([]),capture:region,
                                       previous:nil,source:nil,alphabet:[:],accent:"#3344DD")
            XCTAssertThrowsError(try invalid.build(id:UUID(),steps:[
                TutorStep(action:.text,target:"view",box:[0,0,1000,1000],value:"x")
            ],seed:MathGraph(),revise:false))
        }
    }
}

extension PencilTests {
    @MainActor
    func testAssistMovementRetimesOriginalHoldAndPressureCanShortenIt() {
        let assist = InkAssist()
        let start = ProcessInfo.processInfo.systemUptime
        var holds = 0
        let timer = assist.schedule(.hold, at: start + 60) { _ in holds += 1 }
        let initial = timer.fireDate
        for move in 1...120 {
            XCTAssertTrue(assist.retimePendingHold(to: start + 60 + Double(move)))
        }
        XCTAssertEqual(timer.fireDate.timeIntervalSince(initial), 120, accuracy: 0.05)
        // A heavier press uses 0.50s rather than 0.72s. The new absolute
        // deadline may move backwards; use the same timer for that too.
        XCTAssertTrue(assist.retimePendingHold(to: start + 59.78))
        XCTAssertEqual(timer.fireDate.timeIntervalSince(initial), -0.22, accuracy: 0.05)
        timer.fire()
        timer.fire()
        XCTAssertEqual(holds, 1)
        XCTAssertFalse(assist.retimePendingHold(to: start + 61))
    }

    @MainActor
    func testAssistMovementAfterCueAndLiftNeverFireOldConfirmation() {
        let assist = InkAssist()
        let deadline = ProcessInfo.processInfo.systemUptime + 60
        var confirmation: Timer?
        var confirmations = 0
        let first = assist.schedule(.hold, at: deadline) { live in
            confirmation = live.schedule(.confirmation, at: deadline) { _ in confirmations += 1 }
        }
        first.fire()
        XCTAssertEqual(confirmation?.isValid, true)
        XCTAssertFalse(assist.retimePendingHold(to: deadline))
        let moved = assist.schedule(.hold, at: deadline) { _ in XCTFail("Lift cancelled this hold") }
        XCTAssertEqual(confirmation?.isValid, false)
        confirmation?.fire()
        assist.cancel()
        XCTAssertFalse(moved.isValid)
        moved.fire()
        XCTAssertEqual(confirmations, 0)
        XCTAssertFalse(assist.retimePendingHold(to: deadline))
    }
}


extension PencilTests {
    @MainActor
    func testHandoutPublishesOnceAndBecomesDurableOnlyAfterSave() throws {
        let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let c = makeBoard(path)
        let first = try Tutor.textBlock("First"), second = try Tutor.textBlock("Second")
        var counts: [Int] = []
        let observation = c.$blocks.dropFirst().sink { counts.append($0.count) }
        defer { observation.cancel() }
        c.undoManager?.removeAllActions()
        try c.addHandout([first, second], beside: nil)
        let receipt = try XCTUnwrap(c.lastNotebookEdit)
        XCTAssertEqual(counts, [2])
        XCTAssertEqual(c.blocks.map(\.id), [first.id, second.id])
        XCTAssertFalse(c.lastNotebookEditIsDurable)
        XCTAssertFalse(c.mayReload)
        c.save()
        XCTAssertTrue(c.lastNotebookEditIsDurable)
        XCTAssertEqual(try BoardStore(url: path).load().blocks, c.blocks)
        c.undo()
        XCTAssertTrue(c.blocks.isEmpty)
        XCTAssertEqual(c.lastNotebookEdit?.id, receipt.id)
        XCTAssertEqual(c.lastNotebookEdit?.revision, receipt.revision + 1)
        XCTAssertFalse(c.lastNotebookEditIsDurable)
        c.redo()
        XCTAssertEqual(c.blocks.map(\.id), [first.id, second.id])
        XCTAssertEqual(c.lastNotebookEdit?.id, receipt.id)
        XCTAssertEqual(counts, [2, 0, 2])
    }

    @MainActor
    func testInvalidLateObjectOrStaleRemovalCannotLeaveInkBehind() throws {
        let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let c = makeBoard(path)
        let first = try Tutor.textBlock("first")
        c.change(first.id, to: first)
        c.save()
        c.undoManager?.removeAllActions()
        let stroke = mark(CGPoint(x: 70, y: 80), PKInk(.pen, color: .red))
        let ok = try Tutor.textBlock("valid")
        var invalid = try Tutor.textBlock("invalid")
        invalid.id = "../bad"
        var stale = first
        stale.text = "no longer exact"
        XCTAssertThrowsError(try c.applyNotebookEdit(removing: first, adding: [ok, invalid], appending: [stroke]))
        XCTAssertThrowsError(try c.applyNotebookEdit(removing: stale, adding: [ok], appending: [stroke]))
        XCTAssertThrowsError(try c.applyNotebookEdit(adding: [ok, first], appending: [stroke]))
        XCTAssertEqual(c.blocks, [first])
        XCTAssertTrue(c.drawing.strokes.isEmpty)
        XCTAssertNil(c.lastNotebookEdit)
        XCTAssertEqual(c.status, .saved)
        XCTAssertFalse(c.undoManager?.canUndo == true)
    }

    @MainActor
    func testCompoundEditPromotesAndUndoesTheExactReserveSheetWithInk() throws {
        let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let store = BoardStore(url: path)
        _ = try store.save(Board.notebook())
        let c = makeBoard(path)
        let original = try XCTUnwrap(c.pages)
        let anchor = CGPoint(x: 95, y: original.frame(1).minY + 90)
        var text = try Tutor.textBlock("annotation")
        text.center(at: anchor)
        let stroke = mark(anchor, PKInk(.pen, color: .red))
        c.undoManager?.removeAllActions()
        try c.applyNotebookEdit(adding: [text], appending: [stroke])
        let promoted = try XCTUnwrap(c.pages)
        XCTAssertEqual(promoted.sheets.count, original.sheets.count + 1)
        c.undo()
        XCTAssertEqual(c.pages, original)
        XCTAssertTrue(c.blocks.isEmpty)
        XCTAssertTrue(c.drawing.strokes.isEmpty)
        c.redo()
        XCTAssertEqual(c.pages, promoted)
        XCTAssertEqual(c.blocks.map(\.id), [text.id])
        XCTAssertEqual(c.drawing.strokes.count, 1)
    }
}


extension PencilTests {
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

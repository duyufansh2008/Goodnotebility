import os
import XCTest
import PencilKit
import UIKit
@testable import MilesWrite

extension BoardTests {
    @MainActor
    func testAutosaveAndRecovery() async throws {
        let controller = openBoard()
        controller.canvas.drawing = sample()
        controller.canvas.zoomScale = 2
        controller.canvas.contentOffset = CGPoint(x: 500, y: 650)
        controller.canvasViewDrawingDidChange(controller.canvas)
        let start = ContinuousClock.now
        while controller.status == .pending && start.duration(to: .now) < .seconds(15) {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(controller.status, .saved)
        let restored = openBoard()
        XCTAssertEqual(restored.canvas.drawing.strokes.count, 1)
        XCTAssertEqual(restored.canvas.zoomScale, 2, accuracy: 0.01)
        XCTAssertEqual(restored.canvas.contentOffset.x, 500, accuracy: 1)
        XCTAssertEqual(restored.canvas.contentOffset.y, 650, accuracy: 1)
    }

    @MainActor
    func testSaveBeforeSwitchWinsAgainstQueuedSnapshot() async throws {
        let writes = OSAllocatedUnfairLock(initialState: 0)
        store.beforeWrite = { _ in writes.withLock { $0 += 1 } }
        let c = openBoard()
        c.canvas.drawing = sample()
        c.canvasViewDrawingDidChange(c.canvas)
        // The writer is serial. Keep MainActor occupied until the second save
        // commits so the first completion is guaranteed to arrive stale.
        c.saveForInactivity()
        c.canvas.drawing = PKDrawing()
        c.canvas.zoomScale = 1.5
        c.canvasViewDrawingDidChange(c.canvas)
        c.save()
        XCTAssertEqual(c.status, .saved)
        let file = try store.load()
        XCTAssertEqual(file.zoom, 1.5, accuracy: 0.01)
        XCTAssertTrue(file.drawing.strokes.isEmpty)
        XCTAssertEqual(writes.withLock { $0 }, 2)
        let committed = try store.journalFiles()
        await withCheckedContinuation { (next: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { next.resume() }
        }
        XCTAssertEqual(c.status, .saved)
        XCTAssertEqual(try store.journalFiles(), committed)
        XCTAssertEqual(try store.load().zoom, 1.5, accuracy: 0.01)
        XCTAssertTrue(try store.load().drawing.strokes.isEmpty)
    }

    @MainActor
    func testBrokenFileCannotBeOverwrittenByBackgroundSave() throws {
        try store.save(Board())
        let damaged = Data([1, 2, 3])
        try damaged.write(to: store.url)
        let controller = openBoard()
        XCTAssertEqual(controller.status, .unreadable)
        controller.save()
        XCTAssertEqual(try Data(contentsOf: store.url), damaged)
    }

    @MainActor
    func testInactivitySavePersistsLatestEditAcrossTransition() async throws {
        try store.save(Board())
        let controller = CanvasController(store: store)
        controller.view.frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        controller.view.layoutIfNeeded()
        if !controller.ready { controller.restore() }
        var block = BoardBlock(kind: .text, text: "before inactivity")
        controller.apply(block)
        controller.saveForInactivity()
        block.text = "latest after first save started"
        controller.apply(block, centerNew: false)
        controller.saveForInactivity()
        for _ in 0..<80 {
            if controller.status == .saved { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(controller.status, .saved)
        XCTAssertEqual(try store.load().blocks.map(\.text), [block.text])
    }

    @MainActor
    func testPendingAutosaveAndSynchronousSaveCannotAdoptAnExternalCheckpoint() throws {
        try store.save(Board())
        let controller = openBoard()
        if !controller.ready { controller.restore() }
        let local = BoardBlock(kind: .text, text: "uncommitted local edit")
        controller.apply(local)
        let external = BoardBlock(kind: .text, text: "external replacement")
        try store.save(Board(blocks: [external]))
        let externalFiles = try store.journalFiles()

        // Queue the stale autosave, then force a synchronous save before its
        // main-queue completion can run. Neither may adopt the external ticket.
        controller.saveForInactivity()
        controller.save()
        XCTAssertEqual(controller.status, .failed)
        XCTAssertEqual(controller.saveFailure, .conflict)
        XCTAssertEqual(try store.journalFiles(), externalFiles)
        XCTAssertEqual(try store.load().blocks.map(\.text), [external.text])
        XCTAssertEqual(controller.allBlocks.map(\.text), [local.text])
    }

    @MainActor
    func testAutosaveCheckpointsRestoredPageInkBeforeNewStrokes() async throws {
        let rect = CGRect(x: 0, y: 0, width: 240, height: 300)
        let pdf = UIGraphicsPDFRenderer(bounds: rect).pdfData { $0.beginPage() }
        var file = BoardBlock(kind: .pdf, frame: rect, data: pdf, pdfSizes: [rect.size])
        var note = sample().strokes[0]
        note.transform = CGAffineTransform(translationX: -4000, y: -4000)
        file.pageInk = [0: PKDrawing(strokes: [note]).dataRepresentation()]
        try store.save(Board(blocks: [file]))
        let c = CanvasController(store: store)
        c.view.frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        c.view.layoutIfNeeded()
        if !c.ready { c.restore() }
        XCTAssertEqual(c.drawing.strokes.count, 1)
        let point = CGPoint(x: c.drawing.bounds.midX, y: c.drawing.bounds.midY)
        var model = InkModel(zoom: 1, size: 4, angle: 0, instrument: .pen)
        model.update([InkSample(point: point, time: 0, force: 0.5, altitude: .pi / 2, azimuth: 0, roll: 0)], ending: true)
        c.appendInk(try XCTUnwrap(model.stroke(color: .blue)))
        for _ in 0..<100 {
            if c.status == .saved { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(c.status, .saved)
        let loaded = try store.load()
        XCTAssertNil(loaded.blocks.first?.pageInk)
        XCTAssertEqual(loaded.drawing.strokes.count, 2)
        XCTAssertTrue(loaded.drawing.strokes.last?.hasMilesFootprint == true)
    }

    func testNativeJournalRequiresUnchangedPrefix() throws {
        let old = sample()
        let addition = sample()
        var current = old
        current.strokes.append(contentsOf: addition.strokes)
        let suffix = try XCTUnwrap(BoardStore.verifiedAppend(current, after: old))
        XCTAssertEqual(suffix.count, 1)
        let base = try store.save(Board(drawing: old))
        try store.saveSuffix(suffix, zoom: 1, center: Board().center, base: base)
        XCTAssertEqual(try store.load().drawing.strokes.count, 2)
        current.strokes[0].transform = CGAffineTransform(translationX: 40, y: 0)
        XCTAssertNil(BoardStore.verifiedAppend(current, after: old))
        XCTAssertNil(BoardStore.verifiedAppend(old, after: current))
        XCTAssertNil(BoardStore.verifiedAppend(old, after: old))
    }

    @MainActor
    private func awaitAutosave(_ board: CanvasController) async throws {
        for _ in 0..<100 where board.status != .saved {
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertEqual(board.status, .saved)
    }

    @MainActor
    func testNativeAppendAndViewportAutosavesKeepCumulativeInk() async throws {
        let seed = sample()
        try store.save(Board(drawing: seed))
        let checkpoint = try Data(contentsOf: store.url)
        let board = openBoard()
        if !board.ready { board.restore() }

        for dx in [CGFloat(32), 64] {
            board.canvasViewDidBeginUsingTool(board.canvas)
            var live = board.canvas.drawing
            let nib = sample().transformed(using: CGAffineTransform(translationX: board.inkOrigin.x + dx,
                                                                    y: board.inkOrigin.y)).strokes[0]
            live.strokes.append(nib)
            board.canvas.drawing = live
            board.canvasViewDrawingDidChange(board.canvas)
            board.canvasViewDidEndUsingTool(board.canvas)
            try await awaitAutosave(board)
            XCTAssertEqual(try Data(contentsOf: store.url), checkpoint)
            let saved = try store.load()
            XCTAssertEqual(saved.drawing.strokes.count, dx == 32 ? 2 : 3)
            let stroke = try XCTUnwrap(saved.drawing.strokes.last)
            let first = try XCTUnwrap(stroke.path.first)
            XCTAssertEqual(first.location.applying(stroke.transform).x, 4080 + dx, accuracy: 0.01)
        }

        let revision = board.savedContentRevision
        board.setZoom(1.75)
        try await awaitAutosave(board)
        XCTAssertEqual(try Data(contentsOf: store.url), checkpoint)
        let afterPan = try store.load()
        XCTAssertEqual(afterPan.drawing.strokes.count, 3)
        XCTAssertEqual(afterPan.zoom, 1.75, accuracy: 0.01)
        XCTAssertEqual(board.savedContentRevision, revision)
    }

    @MainActor
    func testNativeAppendWithCorrectionInSavedTailWritesNewCheckpoint() async throws {
        try store.save(Board(drawing: sample()))
        let checkpoint = try Data(contentsOf: store.url)
        let board = openBoard()
        if !board.ready { board.restore() }

        board.canvasViewDidBeginUsingTool(board.canvas)
        var first = board.canvas.drawing
        first.strokes.append(sample().transformed(using: CGAffineTransform(
            translationX: board.inkOrigin.x, y: board.inkOrigin.y)).strokes[0])
        board.canvas.drawing = first
        board.canvasViewDrawingDidChange(board.canvas)
        board.canvasViewDidEndUsingTool(board.canvas)
        try await awaitAutosave(board)
        XCTAssertEqual(try Data(contentsOf: store.url), checkpoint)

        // Simulate a delayed correction on a previously journaled stroke
        // arriving in the same native transaction as an additional stroke.
        board.canvasViewDidBeginUsingTool(board.canvas)
        var corrected = board.canvas.drawing
        corrected.strokes[1].transform = corrected.strokes[1].transform.translatedBy(x: 25, y: 0)
        corrected.strokes.append(first.strokes[1])
        board.canvas.drawing = corrected
        board.canvasViewDrawingDidChange(board.canvas)
        board.canvasViewDidEndUsingTool(board.canvas)
        try await awaitAutosave(board)
        XCTAssertNotEqual(try Data(contentsOf: store.url), checkpoint)
        XCTAssertTrue(store.journalStamp.isEmpty)
        let loaded = try store.load()
        XCTAssertEqual(loaded.drawing.strokes.count, 3)
        let changed = loaded.drawing.strokes[1]
        XCTAssertEqual(try XCTUnwrap(changed.path.first).location.applying(changed.transform).x, 4105, accuracy: 0.01)
    }

    @MainActor
    func testViewportReusesExactCommittedInkAndRejectsStaleArchive() throws {
        let base = try store.save(Board())
        var brush = InkModel(zoom: 1, size: 4, angle: 0, instrument: .pen)
        brush.update([InkSample(point: .zero, time: 0, force: 0.5, altitude: .pi / 2, azimuth: 0, roll: 0)],
                     ending: true)
        let solid = try XCTUnwrap(brush.stroke(color: .blue))
        XCTAssertTrue(solid.hasMilesFootprint)
        let suffix = BoardStore.InkSuffix(sample().strokes + [solid])
        let first = try store.saveInkSuffix(suffix, zoom: 1, center: .zero, base: base,
                                            expected: store.journalFiles())
        let journal = store.url.appendingPathExtension("ink")
        func envelope() throws -> [String: Any] {
            let raw = try Data(contentsOf: journal)
            let header = Data(base.uuidString.utf8)
            XCTAssertTrue(raw.starts(with: header))
            let plist = try PropertyListSerialization.propertyList(from: Data(raw.dropFirst(header.count)),
                                                                    options: [], format: nil)
            return try XCTUnwrap(plist as? [String: Any])
        }
        let before = try envelope()
        let center = CGPoint(x: 75, y: 132)
        let moved = try store.saveInkSuffix(first.suffix, zoom: 2, center: center, base: base, expected: first.files)
        let after = try envelope()
        XCTAssertEqual(try XCTUnwrap(before["strokes"] as? Data), try XCTUnwrap(after["strokes"] as? Data))
        XCTAssertEqual(before["solidIndices"] as? [Int], [1])
        XCTAssertEqual(after["solidIndices"] as? [Int], [1])
        let board = try store.load()
        XCTAssertEqual(board.center, center)
        XCTAssertEqual(board.zoom, 2)
        XCTAssertEqual(board.drawing.strokes.count, suffix.strokes.count)
        // Neither the old receipt nor pairing an old ticket with a newer receipt may overwrite the new journal.
        for receipt in [first.files, moved.files] {
            XCTAssertThrowsError(try store.saveInkSuffix(first.suffix, zoom: 3, center: .zero, base: base,
                                                         expected: receipt)) { XCTAssertTrue($0 is BoardStore.SaveConflict) }
        }
        XCTAssertThrowsError(try store.saveInkSuffix(moved.suffix, zoom: 3, center: .zero, base: UUID(),
                                                     expected: moved.files))
        var otherBook = try XCTUnwrap(store)
        otherBook.bookID = UUID()
        XCTAssertThrowsError(try otherBook.saveInkSuffix(moved.suffix, zoom: 3, center: .zero, base: base,
                                                         expected: moved.files))
        XCTAssertEqual(try store.journalFiles(), moved.files)
    }

    func testJournalLimitIncludesExistingTailAndRejectsOldTicket() throws {
        let ink = sample()
        let base = try store.save(Board(drawing: ink))
        let oldTicket = try store.journalFiles()
        var larger = ink
        larger.strokes.append(contentsOf: ink.strokes)
        let last = try XCTUnwrap(ink.strokes.last)
        XCTAssertEqual(BoardStore.cumulativeSuffix(larger, after: ink,
                                                     keeping: Array(repeating: last, count: 127), origin: .zero)?.count, 128)
        XCTAssertNil(BoardStore.cumulativeSuffix(larger, after: ink,
                                                  keeping: Array(repeating: last, count: 128), origin: .zero))
        try store.saveSuffix(ink.strokes, zoom: 2, center: .zero, base: base, expected: oldTicket)
        XCTAssertThrowsError(try store.saveSuffix([], zoom: 3, center: .zero, base: base, expected: oldTicket))
        XCTAssertEqual(try store.load().drawing.strokes.count, 2)
        XCTAssertEqual(try store.load().zoom, 2)
        let previous = try store.journalFiles()
        _ = try store.save(Board(drawing: larger, zoom: 4))
        XCTAssertThrowsError(try store.saveSuffix([], zoom: 5, center: .zero, base: base, expected: previous))
        XCTAssertThrowsError(try store.save(Board(drawing: ink, zoom: 5), expected: previous)) {
            XCTAssertTrue($0 is BoardStore.SaveConflict)
        }
        XCTAssertEqual(try store.load().zoom, 4)
    }

    @MainActor
    func testReopenedJournalCompactsBeforeAnotherSave() async throws {
        let base = try store.save(Board(drawing: sample()))
        try store.saveSuffix(sample().strokes, zoom: 2, center: CGPoint(x: 4080, y: 4100), base: base)
        XCTAssertNil(try store.load().baseline)
        let reopened = openBoard()
        if !reopened.ready { reopened.restore() }
        reopened.setZoom(2.5)
        try await awaitAutosave(reopened)
        let saved = try store.load()
        XCTAssertEqual(saved.drawing.strokes.count, 2)
        XCTAssertEqual(saved.zoom, 2.5, accuracy: 0.01)
        XCTAssertTrue(store.journalStamp.isEmpty)
    }

    @MainActor
    func testViewportSaveDoesNotHidePendingContentOrTriggerIndexing() async throws {
        try store.save(Board())
        let board = openBoard()
        if !board.ready { board.restore() }
        for level in 1...20 { board.setZoom(1 + CGFloat(level) / 20) }
        board.save()
        XCTAssertEqual(board.savedContentRevision, 0)
        XCTAssertEqual(try store.load().zoom, 2, accuracy: 0.01)
        board.replaceInk(sample())
        board.setZoom(1.5)
        let start = ContinuousClock.now
        while board.status == .pending && start.duration(to: .now) < .seconds(8) {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(board.status, .saved)
        XCTAssertGreaterThan(board.savedContentRevision, 0)
        let saved = try store.load()
        XCTAssertEqual(saved.drawing.strokes.count, 1)
        XCTAssertEqual(saved.zoom, 1.5, accuracy: 0.01)
    }
}

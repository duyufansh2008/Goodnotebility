import Combine
import os
import PencilKit
import UIKit
import XCTest
@testable import MilesWrite

extension BoardTests {
    @MainActor
    private func journalPDF() -> BoardBlock {
        let frame = CGRect(x: 3900, y: 3500, width: 400, height: 600)
        let bytes = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: frame.size)).pdfData {
            $0.beginPage()
            $0.beginPage()
        }
        return BoardBlock(kind: .pdf, frame: frame, data: bytes, pdfSizes: [frame.size, frame.size])
    }

    @MainActor
    private func commitReadingChange(_ board: CanvasController, expectDiskFull: Bool = false) async throws {
        XCTAssertTrue(board.status == .pending || board.status == .failed)
        let terminal = XCTestExpectation(description: "Reading change acknowledged")
        // A retry starts at .failed. Wait for the new receipt.
        let observer = board.$status.dropFirst().first { $0 == .saved || $0 == .failed }.sink { _ in terminal.fulfill() }
        defer { observer.cancel() }
        board.saveForInactivity()
        let result = await XCTWaiter.fulfillment(of: [terminal], timeout: 10)
        XCTAssertEqual(result, .completed)
        if expectDiskFull {
            XCTAssertEqual(board.status, .failed)
            XCTAssertEqual(board.saveFailure, .space)
        } else if board.status != .saved {
            XCTFail("Reading change failed: \(board.status)")
            throw CocoaError(.fileWriteUnknown)
        }
    }

    @MainActor
    func testPageScopeTracksLastCommittedTailAcrossPanInkAndReturn() async throws {
        let key = CanvasController.lightweightReadingPositionKey
        let original = UserDefaults.standard.object(forKey: key)
        UserDefaults.standard.set(true, forKey: key)
        defer { UserDefaults.standard.set(original, forKey: key) }

        let book = shelfBook()
        store.bookID = book.id
        var pdf = journalPDF()
        try store.save(Board(center: pdf.focusCenter, blocks: [pdf], paper: .plain))
        let checkpoint = try store.journalFiles().base
        let board = openBoard()
        if !board.ready { board.restore() }
        XCTAssertTrue(board.ready)
        func navigate(to page: Int, dx: CGFloat = 0) {
            pdf.page = page
            var target = pdf.focusCenter
            target.x += dx
            board.go(to: target, animated: false)
            board.scrollViewDidEndDragging(board.canvas, willDecelerate: false)
            XCTAssertEqual(board.blocks.first?.page, page)
        }

        // The first receipt starts a new chain and is always conservative.
        navigate(to: 1)
        try await commitReadingChange(board)
        let turned = try store.journalFiles()
        XCTAssertEqual(turned.base, checkpoint)
        XCTAssertNotNil(turned.suffix)
        XCTAssertEqual(try store.load().blocks.first?.page, 1)
        navigate(to: 1, dx: 20)
        try await commitReadingChange(board)
        let panned = try store.journalFiles()
        let pan = try XCTUnwrap(NotebookChangeSet.coverage(board.durableChanges, book: book, from: turned, through: panned))
        XCTAssertEqual(pan.scope, .viewport)
        XCTAssertTrue(NotebookChangeSet.preserves(.bodyRows, across: pan.scope))
        XCTAssertEqual(try store.load().center, board.boardCenter)

        board.canvasViewDidBeginUsingTool(board.canvas)
        board.canvas.drawing = sample().transformed(using: CGAffineTransform(
            translationX: board.inkOrigin.x, y: board.inkOrigin.y))
        board.canvasViewDrawingDidChange(board.canvas)
        board.canvasViewDidEndUsingTool(board.canvas)
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { done.resume() }
        }
        XCTAssertFalse(board.inkBusy)
        try await commitReadingChange(board)
        let appended = try store.journalFiles()
        guard case .appendedInk = try XCTUnwrap(board.durableChanges.last?.commit.scope) else {
            return XCTFail("An unchanged reading override must not widen the append")
        }
        XCTAssertEqual(try store.load().blocks.first?.page, 1)

        navigate(to: 0)
        try await commitReadingChange(board)
        let returned = try store.journalFiles()
        let back = try XCTUnwrap(NotebookChangeSet.coverage(board.durableChanges, book: book, from: appended, through: returned))
        XCTAssertEqual(back.scope, .readingPage)
        XCTAssertFalse(NotebookChangeSet.preserves(.bodyRows, across: back.scope))
        XCTAssertEqual(returned.base, checkpoint)
        let loaded = try store.load()
        XCTAssertEqual(loaded.blocks.first?.page, 0)
        XCTAssertEqual(loaded.center, board.boardCenter)
        XCTAssertEqual(loaded.drawing.strokes.count, 1)

        // A previously journaled stroke is still a reason to compact when
        // leaving. Both the new base and the previous pair must contain it.
        board.setZoom(1.5)
        board.saveBeforeNotebookDeparture()
        XCTAssertEqual(board.status, .saved)
        XCTAssertNotEqual(try store.journalFiles().base, checkpoint)
        XCTAssertEqual(try store.load().drawing.strokes.count, 1)
        XCTAssertEqual(try store.loadPrevious().drawing.strokes.count, 1)
    }

    @MainActor
    func testReadingOverridesAtCapacityUseJournalThenCheckpointWithoutDroppingPages() async throws {
        let key = CanvasController.lightweightReadingPositionKey
        let original = UserDefaults.standard.object(forKey: key)
        UserDefaults.standard.set(true, forKey: key)
        defer { UserDefaults.standard.set(original, forKey: key) }

        // Reuse two tiny pages off screen to exercise the real archive limit
        // without mounting a thousand page views.
        var pdf = journalPDF()
        pdf.frame.origin = .zero
        let limit = BoardStore.readingPageLimit
        let blocks = (0...limit).map { i in
            var copy = pdf
            copy.id = "reader-\(i)"
            return copy
        }
        try store.save(Board(drawing: sample(), blocks: blocks))
        let checkpoint = try store.journalFiles().base
        let diskFull = OSAllocatedUnfairLock(initialState: false)
        store.beforeWrite = { point in
            if case .checkpoint = point, diskFull.withLock({ $0 }) { throw CocoaError(.fileWriteOutOfSpace) }
        }
        let board = openBoard()
        if !board.ready { board.restore() }
        guard board.ready, board.blocks.count == blocks.count else { return XCTFail("Missing fixture PDFs") }
        for index in 0..<limit { board.setDocumentPage(1, at: index) }
        board.changed(.readingPage)
        try await commitReadingChange(board)
        let fullTail = try store.journalFiles()
        XCTAssertEqual(fullTail.base, checkpoint)
        XCTAssertNotNil(fullTail.suffix)
        XCTAssertEqual(try store.load().blocks.map(\.page), Array(repeating: 1, count: limit) + [0])

        board.setDocumentPage(1, at: limit)
        board.changed(.readingPage)
        diskFull.withLock { $0 = true }
        try await commitReadingChange(board, expectDiskFull: true)
        XCTAssertEqual(try store.journalFiles(), fullTail)
        XCTAssertEqual(try store.load().blocks.last?.page, 0)
        XCTAssertEqual(board.blocks.last?.page, 1)

        diskFull.withLock { $0 = false }
        try await commitReadingChange(board)
        let compacted = try store.journalFiles()
        XCTAssertNotEqual(compacted.base, checkpoint)
        let loaded = try store.load()
        XCTAssertNotNil(loaded.baseline)
        XCTAssertEqual(loaded.blocks.map(\.page), Array(repeating: 1, count: limit + 1))
        XCTAssertEqual(loaded.drawing.strokes.count, 1)
    }
}

extension BoardTests {
    @MainActor
    func testDeparturePreservesSavedTailOnDiskFullAndRefusesAnExternalReplacement() throws {
        let key = CanvasController.lightweightReadingPositionKey
        let original = UserDefaults.standard.object(forKey: key)
        UserDefaults.standard.set(true, forKey: key)
        defer { UserDefaults.standard.set(original, forKey: key) }

        let pdf = journalPDF()
        try store.save(Board(drawing: sample(), center: pdf.focusCenter, blocks: [pdf]))
        let fail = OSAllocatedUnfairLock(initialState: false)
        store.beforeWrite = { point in
            if case .journal = point, fail.withLock({ $0 }) { throw CocoaError(.fileWriteOutOfSpace) }
        }
        let board = openBoard()
        if !board.ready { board.restore() }
        board.setZoom(1.5)
        board.saveBeforeNotebookDeparture()
        let saved = try store.journalFiles()
        XCTAssertEqual(board.status, .saved)
        XCTAssertNotNil(saved.suffix)
        XCTAssertEqual(try store.load().zoom, 1.5)

        fail.withLock { $0 = true }
        board.setZoom(2)
        board.saveBeforeNotebookDeparture()
        XCTAssertEqual(board.status, .failed)
        XCTAssertEqual(board.saveFailure, .space)
        XCTAssertEqual(try store.journalFiles(), saved)
        XCTAssertEqual(try store.load().zoom, 1.5)
        XCTAssertEqual(board.canvas.zoomScale, 2)
        fail.withLock { $0 = false }
        board.saveBeforeNotebookDeparture()
        XCTAssertEqual(board.status, .saved)
        XCTAssertNotEqual(try store.journalFiles().base, saved.base)
        XCTAssertEqual(try store.load().zoom, 2)
        XCTAssertEqual(try store.loadPrevious().zoom, 1.5)
        XCTAssertEqual(try store.load().drawing.strokes.count, 1)

        board.setZoom(1)
        let replacement = BoardBlock(kind: .text, text: "Replacement")
        try store.save(Board(blocks: [replacement]))
        let external = try store.journalFiles()
        board.saveBeforeNotebookDeparture()
        XCTAssertEqual(board.status, .failed)
        XCTAssertEqual(board.saveFailure, .conflict)
        XCTAssertEqual(try store.journalFiles(), external)
        XCTAssertEqual(try store.load().blocks, [replacement])
        XCTAssertEqual(board.blocks.first?.id, pdf.id)
        XCTAssertEqual(board.drawing.strokes.count, 1)
    }

    @MainActor
    func testDepartureAndRetryRejectAnExternalInkAndPageTailOnTheSameCheckpoint() throws {
        let key = CanvasController.lightweightReadingPositionKey
        let original = UserDefaults.standard.object(forKey: key)
        UserDefaults.standard.set(true, forKey: key)
        defer { UserDefaults.standard.set(original, forKey: key) }

        let pdf = journalPDF()
        let base = try store.save(Board(drawing: sample(), center: pdf.focusCenter, blocks: [pdf]))
        let board = openBoard()
        if !board.ready { board.restore() }
        board.setZoom(1.5)
        board.saveBeforeNotebookDeparture()
        XCTAssertEqual(board.status, .saved)
        let local = try store.journalFiles()
        XCTAssertNotNil(local.suffix)
        let priorChanges = board.durableChanges.count

        // Simulate a second editor updating only the journal between exits.
        let suffix = BoardStore.InkSuffix(sample().strokes, readingPages: [pdf.id: 1])
        let external = try store.saveInkSuffix(suffix, zoom: 1.75, center: pdf.focusCenter,
                                               base: base, expected: local)
        XCTAssertEqual(external.files.base, local.base)
        XCTAssertNotEqual(external.files.suffix, local.suffix)
        board.setZoom(2)
        // The initial lightweight write and the subsequent full retry must
        // both compare the tail receipt, even though the base is unchanged.
        for _ in 0..<2 {
            board.saveBeforeNotebookDeparture()
            XCTAssertEqual(board.status, .failed)
            XCTAssertEqual(board.saveFailure, .conflict)
            XCTAssertEqual(board.durableChanges.count, priorChanges)
            XCTAssertEqual(board.canvas.zoomScale, 2)
            XCTAssertEqual(board.blocks.first?.page, 0)
            XCTAssertEqual(board.drawing.strokes.count, 1)
            XCTAssertEqual(try store.journalFiles(), external.files)
            let recovered = try store.load()
            XCTAssertEqual(recovered.zoom, 1.75)
            XCTAssertEqual(recovered.blocks.first?.page, 1)
            XCTAssertEqual(recovered.blocks.first?.data, pdf.data)
            XCTAssertEqual(recovered.drawing.strokes.count, 2)
        }
    }

    @MainActor
    func testDepartureCompactsInFlightSaveAndPendingInkThenPreservesUndoAndRedo() async throws {
        let key = CanvasController.lightweightReadingPositionKey
        let original = UserDefaults.standard.object(forKey: key)
        UserDefaults.standard.set(true, forKey: key)
        defer { UserDefaults.standard.set(original, forKey: key) }

        let pdf = journalPDF()
        try store.save(Board(center: pdf.focusCenter, blocks: [pdf], paper: .plain))
        let initial = try store.journalFiles()
        let board = openBoard()
        if !board.ready { board.restore() }
        board.setZoom(1.5)
        board.saveForInactivity()
        // Keep the main actor until the synchronous save returns, guaranteeing
        // that the older journal callback cannot run first.
        board.setZoom(2)
        board.saveBeforeNotebookDeparture()
        let second = try store.journalFiles()
        XCTAssertNotEqual(second.base, initial.base)
        XCTAssertEqual(try store.loadPrevious().zoom, 1.5)
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { done.resume() }
        }
        XCTAssertEqual(board.status, .saved)
        XCTAssertEqual(try store.journalFiles(), second)
        XCTAssertEqual(try store.load().zoom, 2)

        board.appendInk(try XCTUnwrap(sample().strokes.first))
        board.setZoom(1.5)
        board.saveBeforeNotebookDeparture()
        XCTAssertNotEqual(try store.journalFiles().base, second.base)
        XCTAssertEqual(try store.load().drawing.strokes.count, 1)
        board.undo()
        board.saveBeforeNotebookDeparture()
        XCTAssertTrue(try store.load().drawing.strokes.isEmpty)
        board.redo()
        board.saveBeforeNotebookDeparture()
        XCTAssertEqual(try store.load().drawing.strokes.count, 1)

        let edited = try store.journalFiles()
        UserDefaults.standard.set(false, forKey: key)
        board.setZoom(1)
        board.saveBeforeNotebookDeparture()
        XCTAssertNotEqual(try store.journalFiles().base, edited.base)
        XCTAssertEqual(try store.load().zoom, 1)
    }
}

import os
import PencilKit
import UIKit
import XCTest
@testable import MilesWrite

extension BoardTests {
    private func longPDF(pages: Int = 37, size: CGSize = CGSize(width: 300, height: 400)) -> BoardBlock {
        let rect = CGRect(origin: .zero, size: size)
        let bytes = UIGraphicsPDFRenderer(bounds: rect).pdfData { context in
            for _ in 0..<pages { context.beginPage() }
        }
        return BoardBlock(kind: .pdf, title: "Long.pdf", frame: rect, data: bytes,
                          pdfSizes: Array(repeating: size, count: pages))
    }

    private func restoreReadingFlag(_ value: Any?) {
        let key = CanvasController.lightweightReadingPositionKey
        if let flag = value as? Bool { UserDefaults.standard.set(flag, forKey: key) }
        else { UserDefaults.standard.removeObject(forKey: key) }
    }

    @MainActor
    private func awaitReadingSave(_ board: CanvasController, file: StaticString = #filePath, line: UInt = #line) async throws {
        let start = ContinuousClock.now
        while board.status != .saved && start.duration(to: .now) < .seconds(10) {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(board.status, .saved, file: file, line: line)
    }

    @MainActor
    private func scrollPDF(_ board: CanvasController, to point: CGPoint) {
        // Move the native viewport without using go(to:), which represents
        // an explicit jump and cancels tracking of the previous drag.
        let offset = board.canvas.contentOffset, center = board.boardCenter, zoom = board.canvas.zoomScale
        board.canvas.setContentOffset(CGPoint(x: offset.x + (point.x - center.x) * zoom,
                                              y: offset.y + (point.y - center.y) * zoom), animated: false)
        board.scrollViewDidScroll(board.canvas)
        XCTAssertEqual(board.boardCenter, point)
    }

    @MainActor
    func testInactivityDuringHeldPDFDragUpdatesPageAfterViewportAutosaveAndReopens() async throws {
        let key = CanvasController.lightweightReadingPositionKey
        let original = UserDefaults.standard.object(forKey: key)
        UserDefaults.standard.set(true, forKey: key)
        defer { restoreReadingFlag(original) }

        var pdf = longPDF(pages: 4)
        try store.save(Board(drawing: sample(), center: pdf.focusCenter, blocks: [pdf]))
        let base = try store.journalFiles().base
        let board = openBoard()
        if !board.ready { board.restore() }
        guard board.ready, board.blocks.first?.id == pdf.id else { return XCTFail("Missing reading fixture") }
        let revision = board.savedContentRevision
        board.scrollViewWillBeginDragging(board.canvas)
        pdf.page = 2
        scrollPDF(board, to: pdf.focusCenter)
        XCTAssertEqual(board.status, .pending)
        try await awaitReadingSave(board)
        let intermediate = try store.load()
        XCTAssertEqual(intermediate.center, pdf.focusCenter)
        XCTAssertEqual(intermediate.blocks.first?.page, 0)

        board.saveForInactivity()
        try await awaitReadingSave(board)
        let committed = try store.journalFiles()
        XCTAssertEqual(committed.base, base)
        XCTAssertNotNil(committed.suffix)
        XCTAssertEqual(board.savedContentRevision, revision)
        XCTAssertEqual(board.blocks.first?.page, 2)
        board.scrollViewDidEndDragging(board.canvas, willDecelerate: false)
        board.saveForInactivity()
        XCTAssertEqual(board.status, .saved)
        XCTAssertEqual(try store.journalFiles(), committed)
        let reopened = openBoard()
        if !reopened.ready { reopened.restore() }
        XCTAssertEqual(reopened.boardCenter, pdf.focusCenter)
        XCTAssertEqual(reopened.blocks.first?.page, 2)
        XCTAssertEqual(reopened.blocks.first?.data, pdf.data)
        XCTAssertEqual(reopened.drawing.strokes.count, 1)
    }

    @MainActor
    func testSynchronousSaveDuringPDFDecelerationKeepsPageForRetry() throws {
        var pdf = longPDF(pages: 4)
        try store.save(Board(center: pdf.focusCenter, blocks: [pdf]))
        let before = try store.journalFiles()
        let diskFull = OSAllocatedUnfairLock(initialState: true)
        store.beforeWrite = { _ in
            if diskFull.withLock({ $0 }) { throw CocoaError(.fileWriteOutOfSpace) }
        }
        let board = openBoard()
        if !board.ready { board.restore() }
        guard board.ready, board.blocks.first?.id == pdf.id else { return XCTFail("Missing reading fixture") }
        board.scrollViewWillBeginDragging(board.canvas)
        board.scrollViewDidEndDragging(board.canvas, willDecelerate: true)
        pdf.page = 3
        scrollPDF(board, to: pdf.focusCenter)
        board.save()
        XCTAssertEqual(board.status, .failed)
        XCTAssertEqual(board.saveFailure, .space)
        XCTAssertEqual(try store.journalFiles(), before)
        XCTAssertEqual(try store.load().blocks.first?.page, 0)
        XCTAssertEqual(board.blocks.first?.page, 3)
        diskFull.withLock { $0 = false }
        board.save()
        XCTAssertEqual(board.status, .saved)
        let restored = try store.load()
        XCTAssertEqual(restored.blocks.first?.page, 3)
        XCTAssertEqual(restored.center, pdf.focusCenter)
        XCTAssertEqual(try store.loadPrevious().blocks.first?.page, 0)
        board.scrollViewDidEndDecelerating(board.canvas)
        XCTAssertEqual(board.status, .saved)
    }

    @MainActor
    func testInterruptedPDFDragDoesNotReinterpretNavigationContactOrNativeWriting() throws {
        var pdf = longPDF(pages: 4)
        pdf.page = 1
        try store.save(Board(center: pdf.focusCenter, blocks: [pdf]))
        let board = openBoard()
        if !board.ready { board.restore() }
        guard board.ready, board.blocks.first?.id == pdf.id else { return XCTFail("Missing reading fixture") }
        pdf.page = 2
        board.scrollViewWillBeginDragging(board.canvas)
        scrollPDF(board, to: pdf.focusCenter)
        pdf.page = 3
        board.go(to: pdf.focusCenter, animated: false)
        board.save()
        XCTAssertEqual(try store.load().blocks.first?.page, 1)
        XCTAssertEqual(try store.load().center, pdf.focusCenter)

        // A new contact without motion must not reinterpret the jump.
        let before = try store.journalFiles()
        board.scrollViewWillBeginDragging(board.canvas)
        board.saveForInactivity()
        XCTAssertEqual(board.status, .saved)
        XCTAssertEqual(try store.journalFiles(), before)

        // A tap can select a different visible leaf without changing the center.
        board.scrollViewWillBeginDragging(board.canvas)
        pdf.page = 2
        scrollPDF(board, to: pdf.focusCenter)
        board.setDocumentPage(3, at: 0)
        board.changed(.readingPage)
        board.save()
        XCTAssertEqual(try store.load().blocks.first?.page, 3)

        board.scrollViewWillBeginDragging(board.canvas)
        pdf.page = 0
        scrollPDF(board, to: pdf.focusCenter)
        board.canvasViewDidBeginUsingTool(board.canvas)
        board.save()
        XCTAssertEqual(try store.load().blocks.first?.page, 3)
        board.canvas.drawing = sample().transformed(using: CGAffineTransform(
            translationX: board.inkOrigin.x, y: board.inkOrigin.y))
        board.save()
        board.canvasViewDidEndUsingTool(board.canvas)
        let written = try store.load()
        XCTAssertEqual(written.drawing.strokes.count, 1)
        XCTAssertEqual(written.blocks.first?.page, 3)
    }

    @MainActor
    func testInterruptedScrollKeepsRightPageInGutterAndIgnoresEmptyPaper() throws {
        var pdf = longPDF(pages: 4)
        pdf.mode = "double"
        pdf.page = 1
        pdf.updatePDFFrame()
        try store.save(Board(center: pdf.focusCenter, blocks: [pdf]))
        let board = openBoard()
        if !board.ready { board.restore() }
        guard board.ready, board.blocks.first?.id == pdf.id else { return XCTFail("Missing reading fixture") }
        board.scrollViewWillBeginDragging(board.canvas)
        scrollPDF(board, to: CGPoint(x: pdf.focusCenter.x, y: pdf.focusCenter.y + 20))
        XCTAssertEqual(board.hit(board.boardCenter, reading: true)?.page, 0)
        board.save()
        XCTAssertEqual(try store.load().blocks.first?.page, 1)
        board.scrollViewWillBeginDragging(board.canvas)
        scrollPDF(board, to: CGPoint(x: 2200, y: 3400))
        XCTAssertNil(board.hit(board.boardCenter, reading: true))
        board.save()
        XCTAssertEqual(try store.load().blocks.first?.page, 1)
        XCTAssertEqual(try store.load().center, board.boardCenter)
    }

    @MainActor
    func testContinuousPDFReadingPositionUsesJournalWithoutCheckpoints() async throws {
        let original = UserDefaults.standard.object(forKey: CanvasController.lightweightReadingPositionKey)
        UserDefaults.standard.set(true, forKey: CanvasController.lightweightReadingPositionKey)
        defer { restoreReadingFlag(original) }

        try store.save(Board(blocks: [longPDF()]))
        let checkpoint = try Data(contentsOf: store.url)
        let writes = OSAllocatedUnfairLock(initialState: (checkpoint: 0, journal: 0))
        store.beforeWrite = { point in
            writes.withLock { counts in
                switch point {
                case .checkpoint: counts.checkpoint += 1
                case .journal: counts.journal += 1
                }
            }
        }
        store.bookID = UUID()
        let board = openBoard()
        if !board.ready { board.restore() }
        XCTAssertTrue(board.ready)
        let revision = board.savedContentRevision

        for page in 1...30 {
            var item = try XCTUnwrap(board.blocks.first)
            item.page = page
            board.apply(item, centerNew: false)
            board.saveForInactivity()
            try await awaitReadingSave(board)
        }
        let counts = writes.withLock { $0 }
        XCTAssertEqual(counts.checkpoint, 0)
        XCTAssertGreaterThanOrEqual(counts.journal, 30)
        XCTAssertEqual(board.savedContentRevision, revision)
        XCTAssertEqual(try XCTUnwrap(board.durableChanges.last?.commit.scope),
                       NotebookChangeSet.Scope.readingPage)
        XCTAssertEqual(try Data(contentsOf: store.url), checkpoint)

        let loaded = try store.load()
        XCTAssertEqual(loaded.blocks.first?.page, 30)
        XCTAssertNil(loaded.baseline)
        XCTAssertTrue(loaded.drawing.strokes.isEmpty)

        let reopened = openBoard()
        if !reopened.ready { reopened.restore() }
        XCTAssertEqual(reopened.blocks.first?.page, 30)
    }

    @MainActor
    func testReadingPositionRollbackFlagWritesFullCheckpoint() async throws {
        let original = UserDefaults.standard.object(forKey: CanvasController.lightweightReadingPositionKey)
        UserDefaults.standard.set(false, forKey: CanvasController.lightweightReadingPositionKey)
        defer { restoreReadingFlag(original) }

        try store.save(Board(blocks: [longPDF()]))
        let checkpoint = try Data(contentsOf: store.url)
        let board = openBoard()
        if !board.ready { board.restore() }
        var item = try XCTUnwrap(board.blocks.first)
        item.page = 12
        board.apply(item, centerNew: false)
        board.saveForInactivity()
        try await awaitReadingSave(board)
        XCTAssertNotEqual(try Data(contentsOf: store.url), checkpoint)
        XCTAssertTrue(store.journalStamp.isEmpty)
        XCTAssertEqual(try store.load().blocks.first?.page, 12)
    }

    @MainActor
    func testReadingPositionCombinesWithAppendedInkInOneJournal() async throws {
        let original = UserDefaults.standard.object(forKey: CanvasController.lightweightReadingPositionKey)
        UserDefaults.standard.set(true, forKey: CanvasController.lightweightReadingPositionKey)
        defer { restoreReadingFlag(original) }

        try store.save(Board(blocks: [longPDF()]))
        let checkpoint = try Data(contentsOf: store.url)
        let writes = OSAllocatedUnfairLock(initialState: 0)
        store.beforeWrite = { point in
            if case .checkpoint = point { writes.withLock { $0 += 1 } }
        }
        store.bookID = UUID()
        let board = openBoard()
        if !board.ready { board.restore() }
        board.canvasViewDidBeginUsingTool(board.canvas)
        var live = board.canvas.drawing
        let nib = sample().transformed(using: CGAffineTransform(translationX: board.inkOrigin.x,
                                                                y: board.inkOrigin.y)).strokes[0]
        live.strokes.append(nib)
        board.canvas.drawing = live
        board.canvasViewDrawingDidChange(board.canvas)
        board.canvasViewDidEndUsingTool(board.canvas)
        // Let PencilKit tool-end settling finish before the journaled append.
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(board.inkBusy)
        var item = try XCTUnwrap(board.blocks.first)
        item.page = 8
        board.apply(item, centerNew: false)
        board.saveForInactivity()
        try await awaitReadingSave(board)

        XCTAssertEqual(writes.withLock { $0 }, 0)
        XCTAssertEqual(try Data(contentsOf: store.url), checkpoint)
        XCTAssertEqual(board.durableChanges.last?.commit.scope, NotebookChangeSet.Scope.all)
        let loaded = try store.load()
        XCTAssertEqual(loaded.blocks.first?.page, 8)
        XCTAssertEqual(loaded.drawing.strokes.count, 1)
    }

    func testReadingPositionSuffixRoundTripPanAndReturn() throws {
        let pdf = longPDF()
        let base = try store.save(Board(blocks: [pdf]))
        let suffix = BoardStore.InkSuffix([], readingPages: [pdf.id: 5])
        let first = try store.saveInkSuffix(suffix, zoom: 1.5, center: CGPoint(x: 20, y: 30),
                                            base: base, expected: store.journalFiles())
        var loaded = try store.load()
        XCTAssertEqual(loaded.blocks.first?.page, 5)
        XCTAssertEqual(loaded.zoom, 1.5, accuracy: 0.001)
        XCTAssertEqual(loaded.center, CGPoint(x: 20, y: 30))

        let panned = try store.saveInkSuffix(first.suffix, zoom: 1.75, center: CGPoint(x: 40, y: 60),
                                             base: base, expected: first.files)
        loaded = try store.load()
        XCTAssertEqual(loaded.blocks.first?.page, 5)
        XCTAssertEqual(loaded.zoom, 1.75, accuracy: 0.001)
        XCTAssertEqual(loaded.center, CGPoint(x: 40, y: 60))

        // Returning to the checkpoint page removes the override without replacing the base.
        let returned = try store.saveInkSuffix(panned.suffix.withReadingPages([:]), zoom: 2, center: .zero,
                                               base: base, expected: panned.files)
        loaded = try store.load()
        XCTAssertEqual(loaded.blocks.first?.page, 0)
        XCTAssertEqual(loaded.zoom, 2, accuracy: 0.001)
        XCTAssertEqual(returned.files.base, first.files.base)
        XCTAssertNotNil(returned.files.suffix)
    }

    func testMalformedReadingPageOverridesAreRejected() throws {
        let pdf = longPDF()
        let base = try store.save(Board(blocks: [pdf]))
        _ = try store.saveInkSuffix(BoardStore.InkSuffix([], readingPages: [pdf.id: 3]),
                                    zoom: 1, center: .zero, base: base, expected: store.journalFiles())
        let journal = store.url.appendingPathExtension("ink")
        let header = Data(base.uuidString.utf8)
        let raw = try Data(contentsOf: journal)
        XCTAssertTrue(raw.starts(with: header))
        let plist = try PropertyListSerialization.propertyList(from: Data(raw.dropFirst(header.count)),
                                                                options: [], format: nil)
        let file = try XCTUnwrap(plist as? [String: Any])
        func write(_ overrides: [String: Any]) throws {
            var copy = file
            copy["readingPages"] = overrides
            let data = try PropertyListSerialization.data(fromPropertyList: copy, format: .binary, options: 0)
            try (header + data).write(to: journal, options: .atomic)
        }
        for bad in [
            [pdf.id: 999],
            ["missing-id": 0],
            ["bad id": 0],
            [String(repeating: "a", count: 97): 0],
        ] {
            try write(bad)
            XCTAssertThrowsError(try store.load()) { error in
                XCTAssertEqual((error as NSError).domain, NSCocoaErrorDomain)
                XCTAssertEqual((error as NSError).code, CocoaError.Code.fileReadCorruptFile.rawValue)
            }
        }
        try write([pdf.id: 3])
        XCTAssertEqual(try store.load().blocks.first?.page, 3)
    }

    func testReadingPageOverrideRejectedForNonContinuousPDF() throws {
        var pdf = longPDF()
        pdf.mode = "flip"
        pdf.updatePDFFrame()
        let base = try store.save(Board(blocks: [pdf]))
        _ = try store.saveInkSuffix(BoardStore.InkSuffix([], readingPages: [pdf.id: 1]),
                                    zoom: 1, center: .zero, base: base, expected: store.journalFiles())
        XCTAssertThrowsError(try store.load()) { error in
            XCTAssertEqual((error as NSError).domain, NSCocoaErrorDomain)
            XCTAssertEqual((error as NSError).code, CocoaError.Code.fileReadCorruptFile.rawValue)
        }
    }

    @MainActor
    func testFailedReadingPositionJournalRetriesWithoutLosingPage() async throws {
        let original = UserDefaults.standard.object(forKey: CanvasController.lightweightReadingPositionKey)
        UserDefaults.standard.set(true, forKey: CanvasController.lightweightReadingPositionKey)
        defer { restoreReadingFlag(original) }

        try store.save(Board(blocks: [longPDF()]))
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        // BoardStore is a value type: install the interruption point before opening the board.
        store.beforeWrite = { point in
            guard case .journal = point else { return }
            let fail = attempts.withLock { value -> Bool in
                value += 1
                return value == 1
            }
            if fail { throw CocoaError(.fileWriteOutOfSpace) }
        }
        let board = openBoard()
        if !board.ready { board.restore() }
        var item = try XCTUnwrap(board.blocks.first)
        item.page = 7
        board.apply(item, centerNew: false)
        board.saveForInactivity()
        let start = ContinuousClock.now
        while board.status != .failed && start.duration(to: .now) < .seconds(8) {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(board.status, .failed)
        XCTAssertEqual(board.saveFailure, .space)
        XCTAssertEqual(try store.load().blocks.first?.page, 0)

        board.saveForInactivity()
        try await awaitReadingSave(board)
        XCTAssertEqual(try store.load().blocks.first?.page, 7)
    }

    @MainActor
    func testReadingPositionJournalConflictDoesNotOverwriteExternalCheckpoint() async throws {
        let original = UserDefaults.standard.object(forKey: CanvasController.lightweightReadingPositionKey)
        UserDefaults.standard.set(true, forKey: CanvasController.lightweightReadingPositionKey)
        defer { restoreReadingFlag(original) }

        try store.save(Board(blocks: [longPDF()]))
        let board = openBoard()
        if !board.ready { board.restore() }
        var item = try XCTUnwrap(board.blocks.first)
        item.page = 4
        board.apply(item, centerNew: false)
        let external = BoardBlock(kind: .text, text: "external")
        try store.save(Board(blocks: [external]))
        let externalFiles = try store.journalFiles()
        board.saveForInactivity()
        let start = ContinuousClock.now
        while board.status != .failed && start.duration(to: .now) < .seconds(8) {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(board.status, .failed)
        XCTAssertEqual(board.saveFailure, .conflict)
        XCTAssertEqual(try store.journalFiles(), externalFiles)
        XCTAssertEqual(try store.load().blocks.map(\.text), ["external"])
    }
}

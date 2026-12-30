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
    private func awaitReadingSave(_ board: CanvasController, file: StaticString = #fileID, line: UInt = #line) async throws {
        try await waitForTestState("reading position save", within: .seconds(10), every: .milliseconds(20),
            observed: "status=\(board.status), inkBusy=\(board.inkBusy)", file: file, line: line) { board.status == .saved }
        XCTAssertEqual(board.status, .saved, file: file, line: line)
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

        try store.save(Board(blocks: [longPDF()], paper: .plain))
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
        try await board.waitForInkIdle()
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
        try await waitForTestState("reading position write failure", within: .seconds(8), every: .milliseconds(20),
            observed: "status=\(board.status), error=\(board.saveFailure)") { board.status == .failed }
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
        try await waitForTestState("reading position write failure", within: .seconds(8), every: .milliseconds(20),
            observed: "status=\(board.status), error=\(board.saveFailure)") { board.status == .failed }
        XCTAssertEqual(board.status, .failed)
        XCTAssertEqual(board.saveFailure, .conflict)
        XCTAssertEqual(try store.journalFiles(), externalFiles)
        XCTAssertEqual(try store.load().blocks.map(\.text), ["external"])
    }
}

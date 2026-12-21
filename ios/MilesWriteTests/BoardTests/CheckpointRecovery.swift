import os
import XCTest
import PencilKit
import UIKit
@testable import MilesWrite

extension BoardTests {
    @MainActor
    func testLegacyRecoveryPairStillRestoresAsACopy() throws {
        let library = Library(root: store.url.deletingLastPathComponent())
        let book = library.current
        let checkpoint = try book.store.save(Board(drawing: sample()))
        try book.store.saveSuffix(sample().strokes, zoom: 2, center: .zero, base: checkpoint)
        let legacy = book.store.previousURL
        try FileManager.default.copyItem(at: book.store.url, to: legacy)
        try FileManager.default.copyItem(at: book.store.url.appendingPathExtension("ink"),
                                         to: legacy.appendingPathExtension("ink"))
        try library.recoverPrevious(book)
        XCTAssertNotEqual(book.id, library.current.id)
        XCTAssertEqual(try library.current.store.load().drawing.strokes.count, 2)
    }

    @MainActor
    func testUnpublishedRecoverySlotCannotReplaceCompletePriorRevision() throws {
        let library = Library(root: store.url.deletingLastPathComponent())
        let book = library.current
        let original = try book.store.save(Board(drawing: sample()))
        try book.store.saveSuffix(sample().strokes, zoom: 2, center: .zero, base: original)
        try book.store.save(Board(zoom: 3))
        let marker = book.store.previousURL.appendingPathExtension("slot")
        let published = try XCTUnwrap(Data(contentsOf: marker).first)
        XCTAssertEqual(published & 2, 2) // The published recovery generation requires its ink journal.
        let inactive = book.store.previousURL.appendingPathExtension((published & 1) == 0 ? "1" : "0")
        // Process killed after staging a base but before linking its tail and swapping the pointer.
        try FileManager.default.linkItem(at: book.store.url, to: inactive)
        XCTAssertEqual(try book.store.load().zoom, 3)
        // Even a fully prepared predecessor and manifest must not supersede
        // the old recovery pair when the corresponding live write never commits.
        try Data([((published & 1) == 0 ? 1 : 0)]).write(to: marker.appendingPathExtension("stage"), options: .atomic)
        try library.recoverPrevious(book)
        let copy = try library.current.store.load()
        XCTAssertEqual(copy.zoom, 2)
        XCTAssertEqual(copy.drawing.strokes.count, 2)
        XCTAssertEqual(try book.store.load().zoom, 3)
    }

    @MainActor
    func testPublishedRecoveryWithMissingRequiredInkFailsClosed() throws {
        let library = Library(root: store.url.deletingLastPathComponent())
        let book = library.current
        let id = try book.store.save(Board(drawing: sample()))
        try book.store.saveSuffix(sample().strokes, zoom: 2, center: .zero, base: id)
        try book.store.save(Board(zoom: 4))
        let bits = try XCTUnwrap(Data(contentsOf: book.store.previousURL.appendingPathExtension("slot")).first)
        let active = book.store.previousURL.appendingPathExtension(String(bits & 1))
        try FileManager.default.removeItem(at: active.appendingPathExtension("ink"))
        XCTAssertThrowsError(try library.recoverPrevious(book))
        XCTAssertEqual(library.current.id, book.id)
        XCTAssertEqual(try book.store.load().zoom, 4)
    }

    @MainActor
    func testLateDriveInstallCannotAcknowledgeOrOverwriteAChangedJournal() throws {
        let library = Library(root: store.url.deletingLastPathComponent())
        try library.activate(subject: "revision-fixture")
        let book = library.current
        let (base, before) = try book.store.saveRevision(Board(drawing: sample()))
        let local = try book.store.saveSuffix(sample().strokes, zoom: 3, center: .zero, base: base, expected: before)
        let canvasBefore = library.canvasID
        XCTAssertThrowsError(try library.installSync(Board(zoom: 5), title: "Stale", expected: book,
                                                     reason: "merge", replacing: before)) {
            XCTAssertTrue($0 is BoardStore.SaveConflict)
        }
        XCTAssertEqual(library.canvasID, canvasBefore)
        XCTAssertEqual(library.current.name, book.name)
        XCTAssertEqual(try book.store.journalFiles(), local)
        XCTAssertEqual(try book.store.load().drawing.strokes.count, 2)
        XCTAssertTrue(try library.revisions().isEmpty)
    }

    func testLateSaveReceiptNeverAdoptsAnotherWritersCheckpoint() throws {
        let old = try store.saveRevision(Board(zoom: 2))
        let next = try store.saveRevision(Board(zoom: 3), expected: old.files)
        XCTAssertNotEqual(old.files, next.files)
        XCTAssertThrowsError(try store.saveRevision(Board(zoom: 4), expected: old.files)) {
            XCTAssertTrue($0 is BoardStore.SaveConflict)
        }
        XCTAssertEqual(try store.journalFiles(), next.files)
        XCTAssertEqual(try store.load().zoom, 3)
    }

    func testTwoWritersFromOneObservedRevisionHaveOnlyOneWinner() async throws {
        let destination = try XCTUnwrap(store)
        let observed = try destination.saveRevision(Board()).files
        let winners = try await withThrowingTaskGroup(of: CGFloat?.self) { group in
            for zoom in [CGFloat(2), CGFloat(3)] {
                group.addTask {
                    do {
                        _ = try destination.saveRevision(Board(zoom: zoom), expected: observed)
                        return zoom
                    } catch is BoardStore.SaveConflict { return nil }
                }
            }
            var accepted: [CGFloat] = []
            for try await result in group { if let result { accepted.append(result) } }
            return accepted
        }
        XCTAssertEqual(winners.count, 1)
        XCTAssertEqual(try destination.load().zoom, try XCTUnwrap(winners.first))
    }

    func testJournalReplaysOnceAndCannotFollowANewerCheckpoint() throws {
        let id = try store.save(Board(drawing: sample()))
        let before = try Data(contentsOf: store.url)
        let tail = store.url.appendingPathExtension("ink")
        try store.saveSuffix(sample().strokes, zoom: 2, center: .zero, base: id)
        XCTAssertEqual(try Data(contentsOf: store.url), before)
        XCTAssertEqual(try store.load().drawing.strokes.count, 2)
        let interrupted = try Data(contentsOf: tail)
        try store.save(store.load())
        try interrupted.write(to: tail)
        XCTAssertEqual(try store.load().drawing.strokes.count, 2)
        XCTAssertEqual(try store.load().zoom, 2)
        XCTAssertThrowsError(try store.save(Board(zoom: .nan)))
        XCTAssertEqual(try store.load().drawing.strokes.count, 2)
    }

    @MainActor
    func testAutomaticHistoryBoundAndIsolation() throws {
        let library = Library(root: store.url.deletingLastPathComponent())
        let book = library.current
        try book.store.save(Board(drawing: sample()))
        try library.snapshotHistory(reason: "manual")
        for i in 0..<15 {
            try book.store.archiveAutosave(now: Date().addingTimeInterval(Double(i) * 301))
        }
        let history = try library.revisions()
        XCTAssertEqual(history.filter { $0.reason == "auto" }.count, 12)
        XCTAssertTrue(history.contains { $0.reason == "manual" })
        let entry = try XCTUnwrap(history.first)
        let copy = try library.restore(entry)
        XCTAssertEqual(try copy.store.load().drawing.strokes.count, 1)
        XCTAssertEqual(library.current.id, book.id)
        try library.activate(subject: "other")
        XCTAssertThrowsError(try library.restore(entry))
    }

    @MainActor
    func testHistoryFileSummaryDoesNotCountUnknownOrOverflowAsFreeSpace() {
        var summary = NotebookHistoryFileSummary()
        summary.include(bytes: 100, reason: "auto"); summary.include(bytes: 200, reason: "manual")
        summary.include(bytes: 40, reason: "conflict"); summary.include(bytes: 10, reason: "legacy")
        XCTAssertEqual(summary.bytes, 350)
        XCTAssertEqual([summary.automatic, summary.manual, summary.other], [1, 1, 2])
        summary.include(bytes: 0, reason: "auto")
        summary.include(bytes: 30, reason: "auto")
        XCTAssertNil(summary.bytes)
        var overflow = NotebookHistoryFileSummary()
        overflow.include(bytes: Int.max, reason: "manual")
        overflow.include(bytes: 1, reason: "cloud")
        XCTAssertNil(overflow.bytes)
    }

    @MainActor
    func testLocalHistoryListingDistinguishesReadFailureEmptyAndRestorableSnapshots() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(root: root), original = library.current
        let empty = NotebookHistoryListing { try library.revisions() }
        guard case .ready(let first, _) = empty, first.isEmpty else { return XCTFail("Expected verified empty listing") }
        // Use a real local directory error, not a mock or permission modes that
        // vary by simulator volume. A file at the history root is not "no versions".
        let historyRoot = original.directory.appending(path: "History")
        try FileManager.default.createDirectory(at: original.directory, withIntermediateDirectories: true)
        try Data([1]).write(to: historyRoot, options: .withoutOverwriting)
        let failure = NotebookHistoryListing { try library.revisions() }
        guard case .failed = failure else { return XCTFail("Read error must not appear as an empty history") }
        try FileManager.default.removeItem(at: historyRoot) // Only this test's one-byte sentinel.
        // A stale directory link must not be classified as a verified empty history.
        try FileManager.default.createSymbolicLink(at: historyRoot, withDestinationURL: root.appending(path: "absent-fixture"))
        XCTAssertThrowsError(try library.revisions())
        try FileManager.default.removeItem(at: historyRoot)
        try original.store.save(Board(blocks: [BoardBlock(kind: .text, text: "Original fixture")]))
        try library.snapshotHistory(reason: "manual")
        try library.snapshotHistory(reason: "conflict")
        let before = try library.revisions()
        let read = NotebookHistoryListing { try library.revisions() }
        guard case .ready(let rows, let summary) = read else { return XCTFail("Expected verified history") }
        XCTAssertEqual(Set(rows.map(\.id)), Set(before.map(\.id)))
        XCTAssertEqual(summary.bytes, rows.reduce(Int64(0)) { $0 + Int64($1.size) })
        XCTAssertEqual([summary.automatic, summary.manual, summary.other], [0, 1, 1])
        let copy = try library.restore(XCTUnwrap(rows.first { $0.reason == "conflict" }))
        XCTAssertNotEqual(copy.id, original.id)
        XCTAssertEqual(try copy.store.load().blocks.first?.text, "Original fixture")
        XCTAssertEqual(try original.store.load().blocks.first?.text, "Original fixture")
    }

    @MainActor
    func testFailedCheckpointOrJournalKeepsTheSavedCopyAndRetryCommitsOnce() async throws {
        for code in [CocoaError.Code.fileWriteOutOfSpace, .fileWriteNoPermission] {
            for point in [BoardStore.WritePoint.checkpoint, .journal] {
                store = BoardStore(url: store.url.deletingLastPathComponent().appending(path: UUID().uuidString))
                let block = BoardBlock(kind: .text, text: "before")
                let rect = CGRect(x: 0, y: 0, width: 240, height: 300)
                let data = UIGraphicsPDFRenderer(bounds: rect).pdfData { $0.beginPage() }
                let pdf = BoardBlock(kind: .pdf, frame: rect, data: data, pdfSizes: [rect.size])
                try store.save(Board(drawing: sample(), blocks: [block, pdf]))
                let old = try store.journalFiles()
                let fail = OSAllocatedUnfairLock(initialState: true)
                let attempts = OSAllocatedUnfairLock(initialState: 0)
                store.beforeWrite = { actual in
                    guard fail.withLock({ $0 }) else { return }
                    if attempts.withLock({ $0 }) == 0, actual != point { return }
                    attempts.withLock { $0 += 1 }
                    throw CocoaError(code)
                }
                let editor = openBoard()
                if !editor.ready { editor.restore() }
                if point == .checkpoint {
                    var edited = block
                    edited.text = "after"
                    editor.apply(edited)
                    editor.save()
                } else {
                    // Same append path as the native incremental drawing test.
                    editor.canvasViewDidBeginUsingTool(editor.canvas)
                    var drawing = editor.canvas.drawing
                    let origin = editor.inkOrigin
                    drawing.strokes.append(sample().transformed(using: .init(translationX: origin.x + 32,
                                                                              y: origin.y)).strokes[0])
                    editor.canvas.drawing = drawing
                    editor.canvasViewDrawingDidChange(editor.canvas)
                    editor.canvasViewDidEndUsingTool(editor.canvas)
                    let deadline = ContinuousClock.now + .seconds(5)
                    while editor.status == .pending && ContinuousClock.now < deadline {
                        try await Task.sleep(for: .milliseconds(20))
                    }
                }
                XCTAssertEqual(editor.status, .failed)
                XCTAssertEqual(attempts.withLock { $0 }, 1)
                XCTAssertEqual(try store.journalFiles(), old)
                XCTAssertEqual(try store.load().drawing.strokes.count, 1)
                XCTAssertEqual(try store.load().blocks.first?.text, "before")
                XCTAssertEqual(try store.load().blocks.last?.data, data)
                // Switching notebooks requires a synchronous checkpoint, even after a journal failure.
                editor.save()
                XCTAssertEqual(editor.status, .failed)
                XCTAssertEqual(attempts.withLock { $0 }, 2)
                XCTAssertEqual(try store.journalFiles(), old)
                editor.saveForInactivity()
                let limit = ContinuousClock.now + .seconds(5)
                while attempts.withLock({ $0 }) < 3 && ContinuousClock.now < limit {
                    try await Task.sleep(for: .milliseconds(20))
                }
                XCTAssertEqual(attempts.withLock { $0 }, 3)
                XCTAssertEqual(try store.journalFiles(), old)
                let text = point == .checkpoint ? "after" : "before"
                let count = point == .journal ? 2 : 1
                XCTAssertEqual(editor.blocks.first?.text, text)
                XCTAssertEqual(editor.drawing.strokes.count, count)
                fail.withLock { $0 = false }
                editor.save()
                XCTAssertEqual(editor.status, .saved)
                let saved = try store.load()
                XCTAssertEqual(saved.blocks.map(\.id), [block.id, pdf.id])
                XCTAssertEqual(saved.blocks.first?.text, text)
                XCTAssertEqual(saved.blocks.last?.data, data)
                XCTAssertEqual(saved.drawing.strokes.count, count)
            }
        }
    }
}

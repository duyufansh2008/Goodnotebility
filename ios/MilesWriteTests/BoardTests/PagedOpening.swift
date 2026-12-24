import CryptoKit
import XCTest
import PencilKit
import UIKit
@testable import MilesWrite

extension BoardTests {
    @MainActor
    func testStateWaitChecksImmediatelyAndReportsFinalObservationAtTimeout() async throws {
        var observations = 0
        try await waitForTestState("ready", within: .zero, observed: "checks=\(observations)") {
            observations += 1
            return true
        }
        XCTAssertEqual(observations, 1)
        do {
            try await waitForTestState("opening", within: .zero, observed: "checks=\(observations)",
                                       file: "PagedOpening.swift", line: 42) {
                observations += 1
                return false
            }
            XCTFail("A missing prerequisite must stop the test")
        } catch let failure as TestStateTimeout {
            XCTAssertTrue(failure.description.contains("PagedOpening.swift:42"))
            XCTAssertTrue(failure.description.contains("opening"))
            XCTAssertTrue(failure.description.contains("checks=2"))
        }
    }

    @MainActor
    func testOpeningWindowIsBoundedAndCannotReplaceTheCompleteNotebook() throws {
        var target = try XCTUnwrap(store)
        target.bookID = UUID()
        var pages = NotePages()
        pages.sheets = (0..<30).map { _ in NotePages.Sheet() }
        let objects = pages.sheets.indices.map { i in
            BoardBlock(kind: .text, frame: CGRect(x: 20, y: pages.frame(i).minY + 60, width: 180, height: 50),
                       text: "sheet-\(i)")
        }
        let book = Board(center: CGPoint(x: 384, y: pages.frame(12).midY), blocks: objects, pages: pages)
        let defaults = UserDefaults.standard, old = defaults.object(forKey: PagedOpening.flag)
        defer { if let old { defaults.set(old, forKey: PagedOpening.flag) }
                else { defaults.removeObject(forKey: PagedOpening.flag) } }
        defaults.set(true, forKey: PagedOpening.flag)
        let id = try target.save(book, sharePDF: false)
        let files = try target.journalFiles()
        let ticket = try XCTUnwrap(PagedOpening.ticket(store: target, files: files))
        let window = try PagedOpening.read(store: target, ticket: ticket, files: files)
        XCTAssertEqual(window.range, 11...13)
        let renderer = try XCTUnwrap(window.renderer())
        XCTAssertEqual(renderer.scene.blocks.map(\.id), [objects[11], objects[12], objects[13]].map(\.id))
        XCTAssertEqual(try target.load().blocks, objects)
        let portable = try BoardStore.encode(target.load())
        let dictionary = try XCTUnwrap(PropertyListSerialization.propertyList(from: portable, options: [], format: nil) as? [String: Any])
        XCTAssertNil(dictionary["openingPageWindow"])
        XCTAssertEqual(try BoardStore.readBackup(portable).blocks.map(\.id), objects.map(\.id))
        // A matching base plus a NEW viewport/ink suffix is a different revision.
        try target.saveSuffix([], zoom: 1, center: pages.frame(24).origin, base: id)
        XCTAssertNil(PagedOpening.ticket(store: target, files: try target.journalFiles()))
        XCTAssertThrowsError(try PagedOpening.read(store: target, ticket: ticket, files: files))
        XCTAssertEqual(try target.load().center, pages.frame(24).origin)
        XCTAssertNil(try PagedOpening.capture(Board()))
    }

    // A valid file receipt alone does not authorize a different owner, nor
    // can a partial/opening read be allowed to re-encode unrecognized fields.
    @MainActor
    func testOpeningReadPreservesOpaqueNonresidentDataAndRejectsOtherOwners() throws {
        var target = try XCTUnwrap(store)
        target.bookID = UUID()
        var pages = NotePages()
        pages.sheets = (0..<30).map { _ in .init() }
        let items = pages.sheets.indices.map { i in
            BoardBlock(kind: .text, frame: CGRect(x: 10, y: pages.frame(i).minY + 10, width: 100, height: 40),
                       text: String(i))
        }
        let defaults = UserDefaults.standard, old = defaults.object(forKey: PagedOpening.flag)
        defer {
            if let old { defaults.set(old, forKey: PagedOpening.flag) }
            else { defaults.removeObject(forKey: PagedOpening.flag) }
        }
        defaults.set(true, forKey: PagedOpening.flag)
        let id = try target.save(Board(center: CGPoint(x: 384, y: pages.frame(8).midY),
                                       blocks: items, pages: pages), sharePDF: false)
        let original = try Data(contentsOf: target.url)
        var root = try XCTUnwrap(PropertyListSerialization.propertyList(from: original, options: [], format: nil)
            as? [String: Any])
        var payloads = try XCTUnwrap(root["blocks"] as? [[String: Any]])
        let opaque = Data([0x69, 0xff, 0, 0x52])
        payloads[29]["futureBlockMetadata"] = opaque
        root["blocks"] = payloads
        root["futureNotebookMetadata"] = opaque
        let bytes = try PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0)
        try bytes.write(to: target.url, options: .atomic)
        PagedOpening.remember(store: target, checkpoint: id, files: try target.journalFiles())
        let files = try target.journalFiles()
        let ticket = try XCTUnwrap(PagedOpening.ticket(store: target, files: files))
        let selected = try PagedOpening.read(store: target, ticket: ticket, files: files)
        XCTAssertEqual(selected.range, 7...9)
        XCTAssertEqual(try Data(contentsOf: target.url), bytes)

        // Simulate two logical owners referencing the same inode. The read
        // entry point must reject a replayed ticket, not just the hint lookup.
        var other = target
        other.bookID = UUID()
        XCTAssertEqual(try other.journalFiles(), files)
        XCTAssertThrowsError(try PagedOpening.read(store: other, ticket: ticket, files: files))
        XCTAssertEqual(try Data(contentsOf: target.url), bytes)

        let corruptProjection = Data([0x44, 0x45, 0x41, 0x44])
        root["openingPageWindow"] = corruptProjection
        let damaged = try PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0)
        try damaged.write(to: target.url, options: .atomic)
        XCTAssertThrowsError(try PagedOpening.read(store: target, ticket: ticket, files: files))
        PagedOpening.remember(store: target, checkpoint: id, files: try target.journalFiles())
        let changed = try target.journalFiles()
        let current = try XCTUnwrap(PagedOpening.ticket(store: target, files: changed))
        XCTAssertThrowsError(try PagedOpening.read(store: target, ticket: current, files: changed))
        XCTAssertEqual(try target.load().blocks, items)  // canonical data remains readable
        XCTAssertEqual(try Data(contentsOf: target.url), damaged)
    }

    @MainActor
    func testLargeOpeningWaitsForWholeRevisionAndDiscardsCancelledOrLockedReads() async throws {
        var target = try XCTUnwrap(store)
        target.bookID = UUID()
        var pages = NotePages()
        pages.sheets = (0..<30).map { _ in .init() }
        let last = BoardBlock(kind: .text, frame: pages.frame(29).insetBy(dx: 100, dy: 400), text: "last")
        let base = try target.save(Board(center: pages.frame(0).origin, blocks: [last], pages: pages))
        var root = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: Data(contentsOf: target.url), options: [], format: nil) as? [String: Any])
        XCTAssertNil(root["openingPageWindow"])
        // Unknown archival content keeps this over budget without requiring a
        // huge native drawing or a media fixture. Opening must not rewrite it.
        root["opaque"] = Data(repeating: 0xad, count: 8 * 1024 * 1024)
        let original = try PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0)
        try original.write(to: target.url, options: .atomic)
        let files = try target.saveSuffix(sample().strokes, zoom: 1, center: CGPoint(x: 384, y: 4100), base: base)
        XCTAssertFalse(files.fitsInlineBudget)
        XCTAssertNil(PagedOpening.ticket(store: target, files: files))

        @MainActor final class Session { var generation: UInt64? = 1 }
        let session = Session()
        var offers = 0
        let editor = CanvasController(store: target, offerSavedWindow: { board, seen in
            XCTAssertEqual(seen, files)
            XCTAssertEqual(board.blocks.map(\.id), [last.id])
            XCTAssertEqual(board.drawing.strokes.count, 1)
            offers += 1
        }, openingOwnerGeneration: { session.generation })
        editor.view.frame = CGRect(x: 0, y: 0, width: 768, height: 1024)
        editor.restore()
        XCTAssertTrue(editor.openingReadOnly)
        XCTAssertFalse(editor.canvas.isUserInteractionEnabled)
        XCTAssertFalse(editor.ready)
        XCTAssertFalse(editor.canHandleQueuedOpen)
        editor.save()
        editor.cancelOpeningWindow()
        XCTAssertFalse(editor.openingReadOnly)
        editor.restore()
        session.generation = nil
        try await editor.waitForOpeningEnd(within: .seconds(2))
        XCTAssertFalse(editor.openingReadOnly)
        XCTAssertFalse(editor.ready)
        XCTAssertEqual(offers, 0)

        session.generation = 2
        editor.restore()
        try await editor.waitForOpeningEnd()
        XCTAssertTrue(editor.ready)
        XCTAssertTrue(editor.canvas.isUserInteractionEnabled)
        XCTAssertTrue(editor.canHandleQueuedOpen)
        XCTAssertEqual(offers, 1)
        XCTAssertEqual(editor.blocks.map(\.id), [last.id])
        XCTAssertEqual(editor.drawing.strokes.count, 1)
        XCTAssertEqual(try target.journalFiles(), files)
        XCTAssertEqual(try Data(contentsOf: target.url), original)
    }

    func testNewRevisionBetweenOpeningDecisionAndDecodeRejectsStaleReceipt() throws {
        try store.save(Board())
        let first = try store.journalFiles()
        XCTAssertTrue(first.fitsInlineBudget)
        let replacement = try store.save(Board(zoom: 2))
        XCTAssertThrowsError(try PagedOpening.complete(store, initial: first)) {
            XCTAssertTrue($0 is BoardStore.SaveConflict)
        }
        let (loaded, files) = try PagedOpening.complete(store)
        XCTAssertEqual(loaded.baseline, replacement)
        XCTAssertEqual(loaded.zoom, 2)
        XCTAssertEqual(files, try store.journalFiles())
    }

    func testOpeningSnapshotSeparatesRevisionChangeFromStableCorruptOrMissingData() throws {
        var revision = 1
        let snapshot = try PagedOpening.stableSnapshot(observe: { revision }, read: { "whole snapshot" })
        XCTAssertEqual(snapshot.0, "whole snapshot")
        XCTAssertEqual(snapshot.1, 1)

        XCTAssertThrowsError(try PagedOpening.stableSnapshot(observe: { revision }, read: {
            revision += 1
            return "too old to install"
        })) { XCTAssertTrue($0 is BoardStore.SaveConflict) }

        let corrupt = CocoaError(.fileReadCorruptFile), missing = CocoaError(.fileReadNoSuchFile)
        for error in [corrupt, missing] {
            XCTAssertThrowsError(try PagedOpening.stableSnapshot(observe: { revision }, read: { () throws -> String in
                throw error
            })) { XCTAssertEqual(($0 as? CocoaError)?.code, error.code) }
        }
        // If both happen, check the NEW snapshot, never the superseded one.
        // A real corruption error on the replacement will still be reported.
        XCTAssertThrowsError(try PagedOpening.stableSnapshot(observe: { revision }, read: { () throws -> String in
            revision += 1
            throw corrupt
        })) { XCTAssertTrue($0 is BoardStore.SaveConflict) }

        var budget = PagedOpening.CompleteReadBudget()
        XCTAssertFalse(budget.retry(after: corrupt))
        XCTAssertFalse(budget.retry(after: missing))
        XCTAssertFalse(budget.retry(after: CancellationError()))
        XCTAssertTrue(budget.retry(after: BoardStore.SaveConflict()))
        XCTAssertTrue(budget.retry(after: BoardStore.SaveConflict()))
        XCTAssertFalse(budget.retry(after: BoardStore.SaveConflict()))
    }

    func testOpeningWindowDoesNotPaintPartialViewportOrTreatReservedSheetAsWritable() {
        var pages = NotePages()
        pages.sheets = (0..<6).map { _ in .init() }
        let y = pages.frame(2).minY
        let inside = CGRect(x: 10, y: y + 30, width: 400, height: 500)
        XCTAssertEqual(pages.ownedSheetIndex(for: inside), 2)
        XCTAssertEqual(pages.coveredOpeningSheets(in: inside, resident: 1...3), [2])
        let wide = pages.frame(1).union(pages.frame(4))
        XCTAssertNil(pages.coveredOpeningSheets(in: wide, resident: 1...3))
        XCTAssertNil(pages.coveredOpeningSheets(in: wide, resident: 3...5))
        XCTAssertEqual(pages.coveredOpeningSheets(in: wide, resident: 1...4), [1, 2, 3, 4])
        let gutter = CGRect(x: 20, y: pages.frame(2).maxY + 2, width: 20, height: 4)
        XCTAssertNil(pages.ownedSheetIndex(for: gutter))
        XCTAssertNil(pages.coveredOpeningSheets(in: gutter, resident: 1...3))
        XCTAssertNil(pages.ownedSheetIndex(for: pages.frame(6).insetBy(dx: 40, dy: 40)))
        XCTAssertNil(pages.ownedSheetIndex(for: inside.offsetBy(dx: -11, dy: 0)))
    }

    @MainActor
    func testSharedV5AndColdPDFContinueThroughUntouchedCompleteEditorPath() throws {
        var target = try XCTUnwrap(store)
        target.bookID = UUID()
        let fm = FileManager.default
        try fm.createDirectory(at: target.assetFolder, withIntermediateDirectories: true)
        var pages = NotePages()
        pages.sheets = (0..<30).map { _ in .init() }
        let paper = CGRect(x: 0, y: 0, width: 200, height: 300)
        let data = UIGraphicsPDFRenderer(bounds: paper).pdfData { context in
            context.beginPage()
            ("cold PDF" as NSString).draw(at: CGPoint(x: 20, y: 20), withAttributes: [.font: UIFont.systemFont(ofSize: 16)])
        }
        let id = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let asset = target.assetFolder.appendingPathComponent(id)
        try data.write(to: asset, options: .atomic)
        let rect = paper.offsetBy(dx: 20, dy: pages.frame(29).minY + 40)
        let pdf = BoardBlock(kind: .pdf, frame: rect, data: data)
        let v4 = try BoardStore.encode(Board(center: CGPoint(x: 384, y: 500), blocks: [pdf], pages: pages))
        var v5 = try XCTUnwrap(PropertyListSerialization.propertyList(from: v4, options: [], format: nil)
            as? [String: Any])
        var blocks = try XCTUnwrap(v5["blocks"] as? [[String: Any]])
        blocks[0].removeValue(forKey: "data")
        v5["blocks"] = blocks
        v5["version"] = 5
        v5["assets"] = [pdf.id: id]
        let root = try PropertyListSerialization.data(fromPropertyList: v5, format: .binary, options: 0)
        try root.write(to: target.url, options: .atomic)

        let loaded = try target.load()
        XCTAssertTrue(loaded.hasSharedAssets)
        XCTAssertEqual(loaded.pages, pages)
        XCTAssertEqual(loaded.blocks.first?.id, pdf.id)
        XCTAssertEqual(loaded.blocks.first?.data, data)
        XCTAssertEqual(try BoardStore.readBackup(BoardStore.encode(loaded)).blocks.first?.data, data)
        XCTAssertEqual(try Data(contentsOf: target.url), root)
        XCTAssertEqual(try Data(contentsOf: asset), data)
    }
}

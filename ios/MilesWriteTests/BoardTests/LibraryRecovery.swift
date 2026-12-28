import XCTest
import PencilKit
import UIKit
@testable import MilesWrite

extension BoardTests {
    @MainActor
    func testMissingLibraryIndexDoesNotMaskOrphanedNotebooks() throws {
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root)
        try library.current.store.save(Board())
        try library.create(Board(zoom: 2), title: "Keep this notebook")
        let previous = library.current
        let index = root.appending(path: "Library.json")
        let backup = try Data(contentsOf: index)
        let notebook = try Data(contentsOf: previous.store.url)
        try FileManager.default.removeItem(at: index)

        let reopened = Library(root: root)
        XCTAssertTrue(reopened.books.isEmpty)
        XCTAssertNotNil(reopened.problem)
        XCTAssertFalse(FileManager.default.fileExists(atPath: index.path))
        XCTAssertEqual(try Data(contentsOf: previous.store.url), notebook)

        try backup.write(to: index)
        try reopened.activate(subject: "")
        XCTAssertEqual(reopened.current.id, previous.id)
        XCTAssertEqual(try reopened.current.store.load().zoom, 2)
    }

    @MainActor
    func testIndexlessRescueListsOnlyCanonicalLocalHistoryAndKeepsIdenticalNamesDistinct() async throws {
        let fm = FileManager.default, root = store.url.deletingLastPathComponent()
        let library = Library(root: root)
        let first = UUID(), second = UUID()
        let file = "123_manual_" + UUID().uuidString + ".mwpk"
        let history = root.appending(path: "History")
        let one = history.appending(path: first.uuidString), two = history.appending(path: second.uuidString)
        for dir in [one, two] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        let bytes1 = try BoardStore.encode(Board(zoom: 1.5)), bytes2 = try BoardStore.encode(Board(zoom: 2))
        try bytes1.write(to: one.appending(path: file))
        try bytes2.write(to: two.appending(path: file))
        try bytes1.write(to: root.appending(path: UUID().uuidString + ".mwpk"))
        try bytes1.write(to: one.appending(path: "999_tmp_" + UUID().uuidString + ".mwpk"))
        try fm.createSymbolicLink(at: history.appending(path: UUID().uuidString), withDestinationURL: two)
        try fm.createSymbolicLink(at: one.appending(path: "456_auto_" + UUID().uuidString + ".mwpk"),
                                  withDestinationURL: two.appending(path: file))

        // A real account can have history too; a guest rescue must not see it.
        try library.activate(subject: "other")
        try library.snapshotHistory(reason: "manual", scene: Board(zoom: 3))
        let index = root.appending(path: "Library.json")
        try fm.removeItem(at: index)
        let reopened = Library(root: root)
        let entries = try await reopened.recoveryEntries(for: "")
        XCTAssertEqual(Set(entries.map(\.book)), [first, second])
        XCTAssertEqual(Set(entries.map(\.id)).count, 2)
        let entry = try XCTUnwrap(entries.first { $0.book == second })
        let recovered = try await reopened.recoveryCopy(entry, for: "")
        XCTAssertEqual(recovered, bytes2)
        XCTAssertFalse(fm.fileExists(atPath: index.path))
        XCTAssertEqual(try Data(contentsOf: one.appending(path: file)), bytes1)
        XCTAssertEqual(try Data(contentsOf: two.appending(path: file)), bytes2)
        try reopened.activate(subject: "other")
        do { _ = try await reopened.recoveryCopy(entry, for: ""); XCTFail("Stale guest ticket") }
        catch { XCTAssertEqual((error as NSError).code, CocoaError.Code.fileReadNoPermission.rawValue) }
    }

    @MainActor
    func testCorruptAccountShelfRequiresItsOwnScopeAndAnIndependentlyReadableCopy() async throws {
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root)
        try library.activate(subject: "owner")
        let book = library.current
        try library.snapshotHistory(reason: "manual", scene: Board(zoom: 2, inkGroups: ["test": "group"]))
        let folder = book.directory.appending(path: "History").appending(path: book.id.uuidString)
        let bad = folder.appending(path: "1_auto_" + UUID().uuidString + ".mwpk")
        let corrupt = Data([0x42])
        try corrupt.write(to: bad)
        let index = book.directory.appending(path: "Library.json")
        try library.activate(subject: "")
        try corrupt.write(to: index)
        XCTAssertThrowsError(try library.activate(subject: "owner"))
        let owner = Library.key("owner")
        XCTAssertEqual(library.failedWorkspace, owner)
        do { _ = try await library.recoveryEntries(for: ""); XCTFail("Wrong workspace") }
        catch { XCTAssertEqual((error as NSError).code, CocoaError.Code.fileReadNoPermission.rawValue) }
        let entries = try await library.recoveryEntries(for: owner)
        XCTAssertEqual(entries.count, 2)
        let broken = try XCTUnwrap(entries.first { $0.date.timeIntervalSince1970 < 1 })
        do { _ = try await library.recoveryCopy(broken, for: owner); XCTFail("Unreadable backup") }
        catch { /* Kept for later; never exported or repaired in place. */ }
        let good = try XCTUnwrap(entries.first { $0.id != broken.id })
        let cancel = Task { @MainActor in try await library.recoveryCopy(good, for: owner) }
        cancel.cancel()
        do { _ = try await cancel.value; XCTFail("Cancelled selection") } catch is CancellationError { }
        let copy = try await library.recoveryCopy(good, for: owner)
        XCTAssertEqual(try BoardStore.readBackup(copy).inkGroups, ["test": "group"])
        XCTAssertEqual(try Data(contentsOf: index), corrupt)
        XCTAssertEqual(try Data(contentsOf: bad), corrupt)
        XCTAssertEqual(library.workspace, "")
        XCTAssertFalse(library.books.contains(book))
    }

    @MainActor
    func testNotabilityImportsEditableInkAndKeepsPreviousRevision() throws {
        // Same two-point curve as the web import test, wrapped in a .note ZIP.
        let data = try XCTUnwrap(Data(base64Encoded: "UEsDBBQAAAAAACZejV08LxatpQAAAKUAAAAWAAAAR2VvbWV0cnkvU2Vzc2lvbi5wbGlzdGJwbGlzdDAw0QECWCRvYmplY3RzoQPUBAUGBwgJCgtcY3VydmVzY29sb3JzXxAPY3VydmVzbnVtcG9pbnRzXGN1cnZlc3BvaW50c1tjdXJ2ZXN3aWR0aEQyHhT/RAIAAABPEBAAAEBBAACIQQAA4EEAAAxCRAAAQEAICxQWHyw+S1dcYXQAAAAAAAABAQAAAAAAAAAMAAAAAAAAAAAAAAAAAAAAeVBLAQIUAxQAAAAAACZejV08LxatpQAAAKUAAAAWAAAAAAAAAAAAAACAAQAAAABHZW9tZXRyeS9TZXNzaW9uLnBsaXN0UEsFBgAAAAABAAEARAAAANkAAAAAAA=="))
        let board = try Notability.board(data, name: "Geometry.NOTE")
        XCTAssertEqual(board.drawing.strokes.count, 1)
        XCTAssertEqual(board.drawing.strokes.first?.path.count, 2)
        XCTAssertThrowsError(try Notability.board(Data("broken".utf8), name: "Broken.note"))
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root)
        let first = library.current.id
        try library.importNote(board, title: "Geometry", source: "note:1")
        try library.importNote(board, title: "Geometry", source: "note:1")
        XCTAssertEqual(library.books.count, 2)
        XCTAssertEqual(library.current.id, first)
        let reopened = Library(root: root)
        try reopened.importNote(board, title: "Geometry", source: "note:1")
        try reopened.importNote(board, title: "Geometry", source: "note:2")
        XCTAssertEqual(reopened.books.count, 3)
        XCTAssertEqual(reopened.books.compactMap(\.notabilitySource).sorted(), ["note:1", "note:2"])
        let pdf = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 220, height: 320)).pdfData { $0.beginPage() }
        let document = try Notability.board(pdf, name: "Lecture.pdf")
        XCTAssertEqual(document.blocks.first?.data, pdf)
        XCTAssertEqual(document.blocks.first?.pdfSizes?.count, 1)
        var summary = NotabilityImportSummary()
        summary.include(board)
        summary.include(document)
        XCTAssertEqual(summary.pdfPages, 1)
        XCTAssertEqual(summary.strokes, 1)
    }

    @MainActor
    func testIndexedNotebookWithNoCheckpointStaysUnreadableUntilTheOriginalReturns() throws {
        let fm = FileManager.default
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root)
        let pdfFrame = CGRect(x: 0, y: 0, width: 240, height: 300)
        let pdf = UIGraphicsPDFRenderer(bounds: pdfFrame).pdfData { $0.beginPage() }
        let attachment = BoardBlock(kind: .pdf, frame: pdfFrame, data: pdf, pdfSizes: [pdfFrame.size])
        try library.create(Board(drawing: sample(), blocks: [attachment]), title: "Synthetic lesson")
        let original = library.current
        let destination = original.store.url
        XCTAssertEqual(destination.lastPathComponent, original.id.uuidString + ".mwpk")
        let originalBytes = try Data(contentsOf: destination)
        let index = root.appending(path: "Library.json")
        let indexBytes = try Data(contentsOf: index)
        let receipt = try original.store.journalFiles()
        XCTAssertNotNil(receipt.base)
        XCTAssertNil(receipt.suffix)
        XCTAssertFalse(original.store.hasPrevious)

        let held = root.appending(path: "HeldCheckpoint")
        try fm.moveItem(at: destination, to: held)
        let reopened = Library(root: root)
        XCTAssertEqual(reopened.current.id, original.id)
        XCTAssertThrowsError(try reopened.current.store.load()) { error in
            let code = (error as? CocoaError)?.code
            XCTAssertTrue(code == .fileReadNoSuchFile || code == .fileNoSuchFile)
        }
        let editor = CanvasController(store: reopened.current.store)
        editor.view.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        editor.view.setNeedsLayout()
        editor.view.layoutIfNeeded()
        editor.restore()
        XCTAssertEqual(editor.status, .unreadable)
        XCTAssertFalse(editor.ready)
        XCTAssertFalse(editor.canvas.isUserInteractionEnabled)

        let note = BoardBlock(kind: .text, text: "Do not write onto a missing notebook")
        editor.change(note.id, to: note)
        editor.saveForInactivity()
        editor.save()
        XCTAssertFalse(fm.fileExists(atPath: destination.path))
        let absent = try reopened.current.store.journalFiles()
        XCTAssertNil(absent.base)
        XCTAssertNil(absent.suffix)
        XCTAssertEqual(try Data(contentsOf: held), originalBytes)
        XCTAssertEqual(try Data(contentsOf: index), indexBytes)
        XCTAssertThrowsError(try reopened.snapshotHistory(reason: "manual"))
        XCTAssertTrue(try reopened.revisions().isEmpty)
        XCTAssertFalse(fm.fileExists(atPath: root.appending(path: "History").path))

        try fm.moveItem(at: held, to: destination)
        editor.restore()
        XCTAssertTrue(editor.ready)
        XCTAssertEqual(editor.status, .saved)
        XCTAssertTrue(editor.canvas.isUserInteractionEnabled)
        XCTAssertEqual(editor.drawing.strokes.first?.path.count, 12)
        XCTAssertEqual(editor.allBlocks.first(where: { $0.id == attachment.id })?.data, pdf)
        XCTAssertNil(editor.allBlocks.first(where: { $0.id == note.id }))
        XCTAssertEqual(reopened.current.id, original.id)
        XCTAssertEqual(try Data(contentsOf: destination), originalBytes)
        XCTAssertEqual(try Data(contentsOf: index), indexBytes)
        try reopened.snapshotHistory(reason: "manual")
        let history = try XCTUnwrap(reopened.revisions().first)
        let restored = try reopened.restore(history)
        XCTAssertNotEqual(restored.id, original.id)
        let copy = try restored.store.load()
        XCTAssertEqual(copy.drawing.strokes.count, 1)
        XCTAssertEqual(copy.blocks.first(where: { $0.id == attachment.id })?.data, pdf)
        XCTAssertEqual(reopened.current.id, original.id)
        XCTAssertEqual(try Data(contentsOf: destination), originalBytes)
    }

    @MainActor
    func testFreshLegacyDefaultAndARealEmptyCheckpointStillOpen() throws {
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root)
        let first = library.current
        XCTAssertEqual(first.filename, "Notebook.mwpk")
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.store.url.path))
        let new = try first.store.load()
        XCTAssertTrue(new.blocks.isEmpty && new.drawing.strokes.isEmpty)
        try library.snapshotHistory(reason: "manual")
        XCTAssertEqual(try library.revisions().count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.store.url.path))
        try first.store.save(Board(drawing: sample()))
        XCTAssertEqual(try first.store.load().drawing.strokes.count, 1)

        let detachedID = UUID()
        let detached = BoardStore(url: root.appending(path: detachedID.uuidString + ".mwpk"), bookID: detachedID)
        XCTAssertTrue(try detached.load().blocks.isEmpty)

        try library.create(.notebook(), title: "Empty saved notebook")
        let empty = library.current
        let reopened = Library(root: root)
        XCTAssertEqual(reopened.current.id, empty.id)
        XCTAssertNotNil(try reopened.current.store.journalFiles().base)
        let loaded = try reopened.current.store.load()
        XCTAssertTrue(loaded.blocks.isEmpty && loaded.drawing.strokes.isEmpty)
        XCTAssertNotNil(loaded.pages)
    }

    @MainActor
    func testMissingPrimaryIsNotAnEmptyNotebookAndRecoveryPreservesPDFAndInk() throws {
        let library = Library(root: store.url.deletingLastPathComponent())
        let book = library.current
        let page = CGRect(x: 0, y: 0, width: 240, height: 300)
        let pdf = UIGraphicsPDFRenderer(bounds: page).pdfData { $0.beginPage() }
        var file = BoardBlock(kind: .pdf, frame: page, data: pdf, pdfSizes: [page.size])
        let drawing = sample()
        var note = try XCTUnwrap(drawing.strokes.first)
        note.transform = CGAffineTransform(translationX: -4000, y: -4000)
        file.pageInk = [0: PKDrawing(strokes: [note]).dataRepresentation()]
        try book.store.save(Board(drawing: drawing, blocks: [file]))
        try book.store.save(Board())
        try FileManager.default.removeItem(at: book.store.url)

        XCTAssertThrowsError(try book.store.load()) { error in
            XCTAssertEqual((error as? CocoaError)?.code, .fileReadCorruptFile)
        }
        try library.recoverPrevious(book)
        XCTAssertNotEqual(library.current.id, book.id)
        let restored = try library.current.store.load()
        XCTAssertEqual(restored.drawing.strokes.first?.path.count, 12)
        let document = try XCTUnwrap(restored.blocks.first)
        XCTAssertEqual(document.id, file.id)
        XCTAssertEqual(document.data, pdf)
        let pageInk = try PKDrawing(data: XCTUnwrap(document.pageInk?[0]))
        XCTAssertEqual(pageInk.strokes.first?.path.count, 12)
        XCTAssertEqual(pageInk.strokes.first?.transform, note.transform)
        XCTAssertFalse(FileManager.default.fileExists(atPath: book.store.url.path))
    }

    @MainActor
    func testCorruptJournalRecoversPreviousBaseAndSuffixWithoutOverwriting() throws {
        let library = Library(root: store.url.deletingLastPathComponent())
        let book = library.current
        let base = try book.store.save(Board(drawing: sample()))
        try book.store.saveSuffix(sample().strokes, zoom: 3, center: .zero, base: base)
        let next = try book.store.save(Board(drawing: sample()))
        try book.store.saveSuffix([], zoom: 4, center: .zero, base: next)
        let current = try Data(contentsOf: book.store.url)
        let tail = book.store.url.appendingPathExtension("ink")
        let damaged = Data([1, 2])
        try damaged.write(to: tail, options: .atomic)
        XCTAssertThrowsError(try book.store.load())
        try library.recoverPrevious(book)
        XCTAssertNotEqual(library.current.id, book.id)
        let restored = try library.current.store.load()
        XCTAssertEqual(restored.zoom, 3)
        XCTAssertEqual(restored.drawing.strokes.count, 2)
        XCTAssertEqual(try Data(contentsOf: book.store.url), current)
        XCTAssertEqual(try Data(contentsOf: tail), damaged)
        XCTAssertThrowsError(try library.recoverPrevious(book))
    }
}

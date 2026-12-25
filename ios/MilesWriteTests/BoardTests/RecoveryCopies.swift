import os
import XCTest
import PencilKit
import UIKit
@testable import MilesWrite

extension BoardTests {
    func testLocalSaveFailureDoesNotGuessThatEveryErrorMeansFullDisk() {
        typealias Cause = CanvasController.SaveFailure
        XCTAssertEqual(Cause(CocoaError(.fileWriteOutOfSpace)), .space)
        XCTAssertEqual(Cause(CocoaError(.fileWriteNoPermission)), .access)
        XCTAssertEqual(Cause(NSError(domain: NSPOSIXErrorDomain, code: Int(EROFS))), .access)
        XCTAssertEqual(Cause(BoardStore.SaveConflict()), .conflict)
        XCTAssertEqual(Cause(CocoaError(.fileWriteUnknown)), .other)
    }

    @MainActor
    func testBlankPageFooterYieldsToRecoveryUntilTheAddedSheetIsSaved() throws {
        let notebook = Board.notebook()
        try store.save(notebook)
        let full = OSAllocatedUnfairLock(initialState: true)
        store.beforeWrite = { point in
            if case .checkpoint = point, full.withLock({ $0 }) { throw CocoaError(.fileWriteOutOfSpace) }
        }
        defer { store.beforeWrite = nil }
        let editor = openBoard()
        if !editor.ready { editor.restore() }
        XCTAssertFalse(editor.pageFooterShowsStatus)
        XCTAssertTrue(editor.applyPageListAction(.insertAfter(nil)))
        let edited = try XCTUnwrap(editor.pages)
        XCTAssertEqual(edited.sheets.count, 2)
        XCTAssertFalse(editor.pageFooterShowsStatus)

        editor.save()
        XCTAssertEqual(editor.status, .failed)
        XCTAssertEqual(editor.saveFailure, .space)
        XCTAssertTrue(editor.pageFooterShowsStatus)
        XCTAssertTrue(editor.showPageTools)
        XCTAssertEqual(editor.pages, edited)
        XCTAssertEqual(try store.load().pages, notebook.pages)

        full.withLock { $0 = false }
        editor.save()
        XCTAssertEqual(editor.status, .saved)
        XCTAssertFalse(editor.pageFooterShowsStatus)
        XCTAssertEqual(try store.load().pages, edited)
    }

    @MainActor
    func testUnsavedRecoveryOpensTheNewCopyAndNeverReplacesTheSourceFile() throws {
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root), source = library.current
        let onDisk = BoardBlock(kind: .text, text: "Original")
        let inMemory = BoardBlock(kind: .text, text: "Not saved to original")
        try source.store.save(Board())
        let editor = CanvasController(store: source.store)
        editor.view.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        editor.view.setNeedsLayout(); editor.view.layoutIfNeeded()
        if !editor.ready { editor.restore() }
        editor.apply(inMemory)
        try source.store.save(Board(blocks: [onDisk]))
        let original = try source.store.journalFiles()
        editor.save()
        XCTAssertEqual(editor.saveFailure, .conflict)
        let copy = try library.openRecoveryCopy(editor.recoveryScene(for: source), of: source,
                                                workspace: library.workspace)
        XCTAssertEqual(editor.status, .failed)
        XCTAssertEqual(editor.allBlocks.map(\.text), [inMemory.text])
        XCTAssertThrowsError(try editor.recoveryScene(for: copy))
        XCTAssertNotEqual(copy.id, source.id)
        XCTAssertEqual(library.current.id, copy.id)
        XCTAssertEqual(try source.store.journalFiles(), original)
        XCTAssertEqual(try source.store.load().blocks.map(\.text), [onDisk.text])
        XCTAssertEqual(try copy.store.load().blocks.map(\.text), [inMemory.text])
        let count = library.books.count
        XCTAssertThrowsError(try library.openRecoveryCopy(Board(), of: copy, workspace: "wrong-space"))
        XCTAssertThrowsError(try library.openRecoveryCopy(Board(), of: source, workspace: library.workspace))
        XCTAssertEqual(library.books.count, count)
    }

    @MainActor
    func testRecoveryCopyRollsBackOnlyItsNewAudioWhenShelfCannotCommit() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let library = Library(root: root), source = library.current
        let bytes = Data([0, 0, 0, 24]) + Data("ftypM4A ".utf8) + Data(repeating: 123, count: 2_048)
        let clip = Recording.Clip(duration: 1, audio: bytes)
        let recording = BoardBlock(kind: .recording, recording: Recording(clips: [clip]))
        let sheet = CGRect(x: 0, y: 0, width: 240, height: 300)
        let pdfBytes = UIGraphicsPDFRenderer(bounds: sheet).pdfData { renderer in
            renderer.beginPage()
            renderer.cgContext.fill(CGRect(x: 18, y: 27, width: 30, height: 18))
        }
        let pdf = BoardBlock(kind: .pdf, frame: sheet, data: pdfBytes, pdfSizes: [sheet.size])
        let original = Board(blocks: [recording, pdf, .init(kind: .text, text: "Original")])
        let stroke = try XCTUnwrap(sample().strokes.first)
        let edits = Board(drawing: PKDrawing(strokes: [
            stroke, try XCTUnwrap(sample().transformed(using: .init(translationX: 31, y: 0)).strokes.first)
        ]), blocks: [recording, pdf, .init(kind: .text, text: "Edited but not saved")])
        let checkpoint = try source.store.save(original, sharePDF: false)
        let checkpointReceipt = try source.store.journalFiles()
        let receipt = try source.store.saveSuffix([stroke], zoom: original.zoom, center: original.center,
                                                   base: checkpoint, expected: checkpointReceipt)
        XCTAssertNotNil(receipt.base)
        XCTAssertNotNil(receipt.suffix)
        let journal = source.store.url.appendingPathExtension("ink")
        let journalBytes = try Data(contentsOf: journal)
        let sourceAudio = source.store.url.appendingPathExtension("audio").appending(path: clip.digest + ".m4a")
        let shared = source.store.assetFolder
        try fm.createDirectory(at: shared, withIntermediateDirectories: true)
        let sentinel = shared.appending(path: "other-notebook-fixture")
        try Data([19, 20]).write(to: sentinel, options: .withoutOverwriting)
        let sourceBytes = try Data(contentsOf: source.store.url)

        // Make the final atomic manifest write fail on a real local directory,
        // not via chmod (which behaves differently on a simulator volume).
        let index = root.appending(path: "Library.json")
        let safeIndex = root.appending(path: "fixture-original-library.json")
        try fm.moveItem(at: index, to: safeIndex)
        try fm.createDirectory(at: index, withIntermediateDirectories: false)
        func entries() throws -> Set<String> { Set(try fm.contentsOfDirectory(atPath: root.path)) }
        let before = try entries()
        for _ in 0..<2 {
            XCTAssertThrowsError(try library.openRecoveryCopy(edits, of: source, workspace: library.workspace))
            XCTAssertEqual(try entries(), before, "A failed attempt must not leave a new notebook or its audio folder.")
            XCTAssertEqual(library.current.id, source.id)
            XCTAssertEqual(library.books.map(\.id), [source.id])
            XCTAssertEqual(try source.store.journalFiles(), receipt)
            XCTAssertEqual(try Data(contentsOf: source.store.url), sourceBytes)
            XCTAssertEqual(try Data(contentsOf: journal), journalBytes)
            XCTAssertEqual(try source.store.load().blocks.first(where: { $0.kind == .pdf })?.data, pdfBytes)
            XCTAssertEqual(try Data(contentsOf: sourceAudio), bytes)
            XCTAssertEqual(try Data(contentsOf: sentinel), Data([19, 20]))
        }
        try fm.removeItem(at: index) // only this fixture's own known empty directory
        try fm.moveItem(at: safeIndex, to: index)
        let copy = try library.openRecoveryCopy(edits, of: source, workspace: library.workspace)
        XCTAssertNotEqual(copy.id, source.id)
        let reopened = Library(root: root)
        XCTAssertEqual(reopened.current.id, copy.id)
        let saved = try reopened.current.store.load()
        XCTAssertEqual(saved.blocks.first?.recording?.clips.first?.audio, bytes)
        XCTAssertEqual(saved.blocks.first(where: { $0.kind == .pdf })?.data, pdfBytes)
        XCTAssertEqual(saved.blocks.last?.text, "Edited but not saved")
        XCTAssertEqual(saved.drawing.strokes.count, 2)
        XCTAssertEqual(try source.store.load().blocks.last?.text, "Original")
        XCTAssertEqual(try source.store.load().drawing.strokes.count, 1)
        XCTAssertEqual(try source.store.journalFiles(), receipt)
        XCTAssertEqual(try Data(contentsOf: source.store.url), sourceBytes)
        XCTAssertEqual(try Data(contentsOf: journal), journalBytes)
        XCTAssertEqual(try Data(contentsOf: sourceAudio), bytes)
    }

    func testRecoveryPublicationNeverUnlinksAReplacedOrPreexistingItem() throws {
        let fm = FileManager.default, root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let stagedFolder = root.appending(path: "private-staging")
        try fm.createDirectory(at: stagedFolder, withIntermediateDirectories: true)
        let id = UUID(), filename = id.uuidString + ".mwpk"
        let candidate = BoardStore(url: root.appending(path: filename), bookID: id)
        let staged = BoardStore(url: stagedFolder.appending(path: filename), bookID: id)
        let destAudio = candidate.url.appendingPathExtension("audio")
        let other = root.appending(path: "other")
        try fm.createDirectory(at: other, withIntermediateDirectories: false)
        let witness = other.appending(path: "do-not-touch")
        try Data([21]).write(to: witness, options: .withoutOverwriting)
        let bytes = Data([0, 0, 0, 24]) + Data("ftypM4A ".utf8) + Data(repeating: 2, count: 32)
        let clip = Recording.Clip(duration: 1, audio: bytes)
        let edited = Board(blocks: [.init(kind: .recording, recording: Recording(clips: [clip]))])
        try staged.save(edited, sharePDF: false)
        try fm.createSymbolicLink(at: destAudio, withDestinationURL: other)
        XCTAssertThrowsError(try candidate.publishFreshRecovery(from: staged, clipDigests: [clip.digest]) {
            XCTFail("Never adopt an existing link.")
        })
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: destAudio.path), other.path)
        try fm.removeItem(at: destAudio) // remove only the fixture's verified link
        // A pre-existing archive blocks the final name *after* publishing
        // the audio. Only the transaction's earlier links may be rolled back.
        try Data([23]).write(to: candidate.url, options: .withoutOverwriting)
        XCTAssertThrowsError(try candidate.publishFreshRecovery(from: staged, clipDigests: [clip.digest]) {
            XCTFail("Never replace an existing archive.")
        })
        XCTAssertEqual(try Data(contentsOf: candidate.url), Data([23]))
        XCTAssertFalse(fm.fileExists(atPath: destAudio.path))
        try fm.removeItem(at: candidate.url) // our [23] sentinel, in this temporary root only
        // Missing attachment: fail before publishing the main checkpoint or
        // invoking the shelf commit. The temporary donor remains a valid fixture.
        let stagedAudio = staged.url.appendingPathExtension("audio").appending(path: clip.digest + ".m4a")
        let unavailable = stagedFolder.appending(path: "unavailable-audio-fixture")
        try fm.moveItem(at: stagedAudio, to: unavailable)
        XCTAssertThrowsError(try candidate.publishFreshRecovery(from: staged, clipDigests: [clip.digest]) {
            XCTFail("Cannot publish an incomplete copy.")
        })
        XCTAssertFalse(fm.fileExists(atPath: destAudio.path))
        XCTAssertFalse(fm.fileExists(atPath: candidate.url.path))
        XCTAssertEqual(try Data(contentsOf: unavailable), bytes)
        try fm.moveItem(at: unavailable, to: stagedAudio)
        let unknown = destAudio.appending(path: "not-ours")
        let replaced = destAudio.appending(path: clip.digest + ".m4a")
        XCTAssertThrowsError(try candidate.publishFreshRecovery(from: staged, clipDigests: [clip.digest]) { () -> Void in
            // Simulate replacement after publication. A same-named regular file
            // is not proof of ownership. Also leave an unrelated item in the directory.
            try fm.removeItem(at: replaced)
            try Data([22]).write(to: replaced, options: .withoutOverwriting)
            try fm.createSymbolicLink(at: unknown, withDestinationURL: witness)
            throw CocoaError(.fileWriteUnknown)
        })
        XCTAssertEqual(try Data(contentsOf: replaced), Data([22]))
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: unknown.path), witness.path)
        XCTAssertEqual(try Data(contentsOf: witness), Data([21]))
        XCTAssertFalse(fm.fileExists(atPath: candidate.url.path))
        XCTAssertEqual(try staged.load().blocks.first?.recording?.clips.first?.audio, bytes)
    }
}

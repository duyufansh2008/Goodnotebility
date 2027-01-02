import CryptoKit
import PDFKit
import PencilKit
import XCTest
@testable import MilesWrite

extension DocsTests {
    @MainActor
    func testLegacyFilePickerImportGuidancePreservesSourceAndAllowsPDFRetry() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = BoardStore(url: folder.appending(path: "lesson.mwpk"))
        let original = BoardBlock(kind: .text, text: "unchanged")
        try store.save(Board(blocks: [original]))
        // Exercise an actual mounted editor across the asynchronous picker callbacks.
        // Use the same foreground-window arrangement as other canvas component tests
        // and restore the prior key window when the synthetic editor finishes.
        let board = CanvasController(store: store)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let prior = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = board
        window.makeKeyAndVisible()
        defer {
            board.cancelOpeningWindow()
            print("Legacy import guidance: hiding editor window")
            window.isHidden = true
            print("Legacy import guidance: editor window hidden")
            window.rootViewController = nil
            prior?.makeKey()
            print("Legacy import guidance: editor window released")
        }
        window.layoutIfNeeded()
        board.view.layoutIfNeeded()
        if !board.ready { board.restore() }
        XCTAssertTrue(board.ready)
        XCTAssertTrue(board.view.window === window)
        let originalFiles = try store.journalFiles()
        print("Legacy import guidance: mounted editor ready")
        let context = NotebookBackupTicket(book: UUID(), workspace: "guest", generation: 1)

        // Synthetic .note with one supported ink curve (same sample as the migration
        // test), not a user's archive. Its bytes also exercise the non-PDF suffix
        // routing for .goodnotes; no claim to parse/validate a Goodnotes package.
        let bytes = try XCTUnwrap(Data(base64Encoded: "UEsDBBQAAAAAACZejV08LxatpQAAAKUAAAAWAAAAR2VvbWV0cnkvU2Vzc2lvbi5wbGlzdGJwbGlzdDAw0QECWCRvYmplY3RzoQPUBAUGBwgJCgtcY3VydmVzY29sb3JzXxAPY3VydmVzbnVtcG9pbnRzXGN1cnZlc3BvaW50c1tjdXJ2ZXN3aWR0aEQyHhT/RAIAAABPEBAAAEBBAACIQQAA4EEAAAxCRAAAQEAICxQWHyw+S1dcYXQAAAAAAAABAQAAAAAAAAAMAAAAAAAAAAAAAAAAAAAAeVBLAQIUAxQAAAAAACZejV08LxatpQAAAKUAAAAWAAAAAAAAAAAAAACAAQAAAABHZW9tZXRyeS9TZXNzaW9uLnBsaXN0UEsFBgAAAAABAAEARAAAANkAAAAAAA=="))
        XCTAssertEqual(try Notability.board(bytes, name: "Geometry.note").drawing.strokes.count, 1)
        print("Legacy import guidance: migration parser assertion reached")
        let fixtureDigest = SHA256.hash(data: bytes)
        let cases: [(String, DocumentError)] = [
            ("goodnotes", .goodnotesFormat), ("GOODNOTES", .goodnotesFormat),
            ("note", .notabilityFormat), ("NOTE", .notabilityFormat), ("unknown", .unsupported)
        ]
        // Same-stem names that differ only by suffix case can alias on the host's
        // case-insensitive filesystem. Make every fixture independent and check
        // the real directory entry, not just the URL's requested spelling.
        for (index, (ext, expected)) in cases.enumerated() {
            let file = folder.appending(path: "old-\(index).\(ext)")
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
            print("Legacy import guidance: creating fixture \(index) with suffix \(ext)")
            do {
                try bytes.write(to: file, options: .withoutOverwriting)
            } catch {
                let reason = error as NSError
                // Capture the original file-write error before UIKit teardown;
                // XCTest may otherwise report a secondary lifecycle error.
                XCTFail("Creating fixture \(ext): \(reason.domain) code \(reason.code)")
                throw error
            }
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: folder.path)
                .contains(file.lastPathComponent), "Expected actual suffix spelling: " + ext)
            print("Legacy import guidance: created fixture \(index) with suffix \(ext)")
            for pickerOwned in [true, false] {
                var selection = DeskFileImportSelection(context: context, canvas: "lesson")
                XCTAssertTrue(selection.receive(file, id: selection.id))
                XCTAssertTrue(selection.ownsDestination(context, canvas: "lesson"))
                do {
                    let item = try await Documents.loadForPlacement(file, ownedTemporaryCopy: pickerOwned)
                    _ = board.placeStagedBlock(item.block, centerNew: true)
                    XCTFail("Unsupported notebook unexpectedly imported: " + ext)
                } catch {
                    XCTAssertEqual(error as? DocumentError, expected, ext)
                }
                XCTAssertEqual(SHA256.hash(data: try Data(contentsOf: file)), fixtureDigest)
                XCTAssertEqual(board.blocks, [original])
                XCTAssertEqual(try store.journalFiles(), originalFiles)
                XCTAssertFalse(board.undoManager?.canUndo == true)
                XCTAssertTrue(board.view.window === window)
                print("Legacy import guidance: finished checks for \(ext), picker owned \(pickerOwned)")
            }
        }
        // The normal retry uses the loader and controller, not the third-party parser.
        let pdf = folder.appending(path: "converted.PDF")
        let pdfBytes = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 200, height: 300))
            .pdfData { $0.beginPage(); $0.beginPage() }
        try pdfBytes.write(to: pdf)
        let item = try await Documents.loadForPlacement(pdf, ownedTemporaryCopy: true)
        print("Legacy import guidance: converted PDF loaded")
        XCTAssertEqual(Documents.pageCount(item.block), 2)
        XCTAssertTrue(board.placeStagedBlock(item.block, centerNew: true))
        XCTAssertEqual(board.blocks.map(\.id), [original.id, item.block.id])
        board.undo()
        board.save()
        XCTAssertEqual(try store.load().blocks, [original])
        XCTAssertEqual(try Data(contentsOf: pdf), pdfBytes)
        print("Legacy import guidance: placement, undo, save and reopen checks reached")
    }

    func testLegacyAdviceKeepsExistingValidationAndCancellationErrors() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let empty = folder.appending(path: "empty.note")
        try Data().write(to: empty)
        let large = folder.appending(path: "large.GOODNOTES")
        try Data([0]).write(to: large)
        let handle = try FileHandle(forWritingTo: large)
        try handle.truncate(atOffset: UInt64(Documents.maxBytes) + 1)
        try handle.close()
        for owned in [false, true] {
            for (url, expected) in [(empty, DocumentError.invalid), (large, .large)] {
                do {
                    _ = try await Documents.loadForPlacement(url, ownedTemporaryCopy: owned)
                    XCTFail("Invalid input accepted")
                } catch {
                    XCTAssertEqual(error as? DocumentError, expected)
                }
            }
        }

        var selection = DeskFileImportSelection(context: NotebookBackupTicket(
            book: UUID(), workspace: "guest", generation: 1), canvas: "lesson")
        XCTAssertTrue(selection.receive(nil, id: selection.id))
        XCTAssertNil(selection.url)
        // A valid picker-owned copy makes cancellation deterministic: the
        // worker may complete before cancellation propagates to it, but the
        // caller must still observe cancellation before reading the bytes.
        let cancelledCopy = folder.appending(path: "cancelled.note")
        try Data([1]).write(to: cancelledCopy)
        let cancelled = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                _ = try await Documents.loadForPlacement(cancelledCopy, ownedTemporaryCopy: true)
                return false
            } catch is CancellationError { return true }
            catch { return false }
        }.value
        XCTAssertTrue(cancelled)
    }

    func testLegacyImportMessagesAreLocalizedAndDriveHintIsAccountScoped() throws {
        for (language, goodAction, noteAction, drivePath) in [
            ("en", "Export a PDF in Goodnotes", "Export a PDF in Notability", "Settings > Account > Import from a Notability backup"),
            ("zh-Hant", "在 Goodnotes 匯出 PDF", "在 Notability 匯出 PDF", "設定 > 帳戶 > 從 Notability 備份匯入")
        ] {
            let url = try XCTUnwrap(Bundle.main.url(forResource: language, withExtension: "lproj"))
            let bundle = try XCTUnwrap(Bundle(url: url))
            let good = DocumentError.goodnotesFormat.message(in: bundle)
            let note = DocumentError.notabilityFormat.message(in: bundle)
            XCTAssertTrue(good.contains(goodAction), good)
            XCTAssertTrue(note.contains(noteAction), note)
            XCTAssertFalse(note.contains("Google Drive"))
            let drive = DocumentError.notabilityFormat.message(in: bundle, notabilityDriveAvailable: true)
            XCTAssertTrue(drive.hasPrefix(note))
            XCTAssertTrue(drive.contains(drivePath), drive)
            for error in DocumentError.allCases where error != .notabilityFormat {
                XCTAssertEqual(error.message(in: bundle, notabilityDriveAvailable: true), error.message(in: bundle))
            }
        }
        for error in [DocumentError.goodnotesFormat, .notabilityFormat] {
            XCTAssertEqual(error.localizedDescription, error.message(in: .main))
        }
    }
}

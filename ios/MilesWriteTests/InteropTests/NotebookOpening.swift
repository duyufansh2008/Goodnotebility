import AVFoundation
#if DEBUG && targetEnvironment(simulator)
import Dispatch
#endif
import XCTest
import PencilKit
@testable import MilesWrite

extension InteropTests {
    @MainActor
    func testPendingOpeningSessionNeverRetiresAReadyOrBlockedEditor() {
        var session = NotebookOpeningSession()
        let original = session.id
        XCTAssertFalse(session.retire(original, openingReadOnly: false, ready: false, permitted: true))
        XCTAssertFalse(session.retire(original, openingReadOnly: true, ready: true, permitted: true))
        XCTAssertFalse(session.retire(original, openingReadOnly: true, ready: false, permitted: false))
        XCTAssertEqual(session.id, original)
        XCTAssertTrue(session.retire(original, openingReadOnly: true, ready: false, permitted: true))
        XCTAssertFalse(session.owns(original))
        XCTAssertFalse(session.retire(original, openingReadOnly: true, ready: false, permitted: true))
    }

    @MainActor
    func testAbandonedOpeningCannotReadmitAfterAnotherNotebookSavesAndOriginalCanReopen() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let a = BoardStore(url: root.appending(path: "a.mwpk"), bookID: UUID())
        let b = BoardStore(url: root.appending(path: "b.mwpk"), bookID: UUID())
        let original = BoardBlock(kind: .text, text: "synthetic A")
        let checkpoint = try a.save(Board(blocks: [original]))
        var persisted = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: Data(contentsOf: a.url), options: [], format: nil) as? [String: Any])
        persisted["opaque"] = Data(repeating: 0xAD, count: 8 * 1024 * 1024)
        let originalBytes = try PropertyListSerialization.data(fromPropertyList: persisted, format: .binary, options: 0)
        try originalBytes.write(to: a.url, options: .atomic)
        let points = [CGPoint(x: 90, y: 130), CGPoint(x: 105, y: 138)].enumerated().map { i, point in
            PKStrokePoint(location: point, timeOffset: Double(i) / 120, size: CGSize(width: 3, height: 3),
                          opacity: 1, force: 0.6, azimuth: 1, altitude: .pi / 2)
        }
        let stroke = PKStroke(ink: PKInk(.pen, color: .black),
                              path: PKStrokePath(controlPoints: points, creationDate: Date()))
        let originalFiles = try a.saveSuffix([stroke], zoom: 1, center: CGPoint(x: 384, y: 4100), base: checkpoint)
        XCTAssertFalse(originalFiles.fitsInlineBudget)
        _ = try b.save(Board(blocks: [BoardBlock(kind: .text, text: "synthetic B")]))

        @MainActor final class SessionBox { var value = NotebookOpeningSession() }
        let session = SessionBox()
        let oldToken = session.value.id
        let originalOwner: @MainActor () -> UInt64? = { session.value.owns(oldToken) ? 1 : nil }
        var originalPublications = 0
        let waiting = CanvasController(store: a, offerSavedWindow: { _, _ in originalPublications += 1 },
                                       openingOwnerGeneration: originalOwner)
        // Delay a check of the old admission capability until B actually saves;
        // the real UIKit controller also enters the asynchronous open path below.
        let (entered, markEntered) = AsyncStream<Void>.makeStream()
        var completeLateAdmission: CheckedContinuation<Void, Never>?
        let late = Task {
            await withCheckedContinuation { continuation in
                completeLateAdmission = continuation
                markEntered.yield(())
                markEntered.finish()
            }
            return originalOwner()
        }
        for await _ in entered { break }
        defer { completeLateAdmission?.resume() }
        waiting.view.frame = CGRect(x: 0, y: 0, width: 768, height: 1024)
        waiting.restore()
        XCTAssertTrue(waiting.openingReadOnly)
        XCTAssertTrue(session.value.retire(oldToken, openingReadOnly: waiting.openingReadOnly,
                                           ready: waiting.ready, permitted: true))
        waiting.cancelOpeningWindow()
        waiting.restore() // a delayed layout of the replaced desk
        XCTAssertFalse(waiting.openingReadOnly)

        let freshToken = session.value.id
        let replacement = CanvasController(store: b, openingOwnerGeneration: { session.value.owns(freshToken) ? 2 : nil })
        XCTAssertTrue(replacement.canLeaveWithoutLoading)
        replacement.view.frame = CGRect(x: 0, y: 0, width: 768, height: 1024)
        replacement.restore()
        XCTAssertTrue(replacement.ready)
        replacement.apply(BoardBlock(kind: .text, text: "B only edit"), centerNew: false)
        replacement.save()
        completeLateAdmission?.resume()
        completeLateAdmission = nil
        let staleGeneration = await late.value
        XCTAssertNil(staleGeneration)
        XCTAssertEqual(originalPublications, 0)
        XCTAssertFalse(waiting.ready)
        XCTAssertEqual(Set(try b.load().blocks.map(\.text)), Set(["synthetic B", "B only edit"]))
        XCTAssertEqual(try Data(contentsOf: a.url), originalBytes)
        XCTAssertEqual(try a.journalFiles(), originalFiles)

        let reopenedToken = session.value.id
        let deliberateReopen = CanvasController(store: a,
            openingOwnerGeneration: { session.value.owns(reopenedToken) ? 2 : nil })
        deliberateReopen.view.frame = CGRect(x: 0, y: 0, width: 768, height: 1024)
        deliberateReopen.restore()
        for _ in 0..<500 where deliberateReopen.openingReadOnly { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(deliberateReopen.ready)
        XCTAssertEqual(deliberateReopen.blocks.map(\.id), [original.id])
        XCTAssertEqual(deliberateReopen.canvas.drawing.strokes.count, 1)
        XCTAssertEqual(try Data(contentsOf: a.url), originalBytes)
    }
}

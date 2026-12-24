#if DEBUG && targetEnvironment(simulator)
import Combine
import os
import PencilKit
import UIKit
import XCTest
@testable import MilesWrite

extension BoardTests {
    @MainActor
    func testOpeningInstallsOnlyTheReplacementAfterARevisionChanges() async throws {
        try await openDuringReplacement(.valid)
    }

    @MainActor
    func testOpeningKeepsCorruptReplacementAndRefusesEdits() async throws {
        try await openDuringReplacement(.corrupt)
    }

    @MainActor
    func testOpeningCountsInlineReadTowardRetryLimitAndWaitsForExplicitRetry() async throws {
        try await openDuringReplacement(.moving)
    }

    private enum Replacement { case valid, corrupt, moving }

    @MainActor
    private func openDuringReplacement(_ replacement: Replacement) async throws {
        // The local clip gives us a precise point inside the real decoder. No
        // playback is involved. A noncanonical filename starts with an inline
        // read, while the library filename and audio directory start off main.
        let id = UUID()
        let filename = replacement == .moving ? "inline.mwpk" : id.uuidString + ".mwpk"
        let url = store.url.deletingLastPathComponent().appending(path: filename)
        var source = BoardStore(url: url, bookID: id)
        let bytes = Data([0, 0, 0, 24]) + Data("ftypM4A ".utf8) + Data(repeating: 0, count: 12)
        let clip = Recording.Clip(duration: 1, audio: bytes)
        let audio = BoardBlock(kind: .recording, recording: Recording(clips: [clip]))
        try source.save(Board(blocks: [audio]))
        guard try source.journalFiles().fitsInlineBudget,
              source.hasLocalAudioDirectoryHint == (replacement != .moving),
              try source.load().blocks.first?.recording?.clips.first?.audio == bytes else {
            return XCTFail("The local audio fixture did not reproduce the intended opening path.")
        }

        let latest = BoardBlock(kind: .text, text: "replacement")
        let stable = try BoardStore.encode(Board(drawing: sample(), blocks: [latest]))
        let changed: Data
        switch replacement {
        case .valid: changed = stable
        case .corrupt: changed = Data([0xad])
        case .moving: changed = try Data(contentsOf: url) // atomic replacement changes file identity
        }
        let reads = OSAllocatedUnfairLock(initialState: 0)
        source.verifiedLocalAudioReadProbe = .init(expectedDigest: clip.digest) {
            let attempt = reads.withLock { count in
                count += 1
                return count
            }
            // Bound the fixture even if the editor loses its retry limit.
            guard attempt <= 3 else { return }
            do { try changed.write(to: url, options: .atomic) }
            catch { XCTFail("Could not change the checkpoint during read \(attempt)") }
        }

        var offers = [BoardStore.JournalFiles]()
        let editor = CanvasController(store: source, offerSavedWindow: { board, files in
            XCTAssertEqual(board.blocks.map(\.id), [latest.id])
            XCTAssertEqual(board.drawing.strokes.count, 1)
            offers.append(files)
        })
        defer { editor.cancelOpeningWindow() }
        let done = XCTestExpectation(description: "Opening settles after the file changes")
        let observation = editor.$openingReadOnly.dropFirst().first(where: { !$0 }).sink { _ in done.fulfill() }
        defer { observation.cancel() }
        editor.view.frame = CGRect(x: 0, y: 0, width: 768, height: 1024)
        editor.restore()
        guard editor.openingReadOnly else { return XCTFail("Expected an asynchronous read or retry.") }
        XCTAssertFalse(editor.canvas.isUserInteractionEnabled)
        let result = await XCTWaiter.fulfillment(of: [done], timeout: 5)
        guard result == .completed else {
            return XCTFail("Opening did not settle after \(reads.withLock { $0 }) clip reads")
        }
        XCTAssertEqual(reads.withLock { $0 }, replacement == .moving ? 3 : 1)
        XCTAssertEqual(try Data(contentsOf: url), changed)

        if replacement != .valid {
            XCTAssertEqual(editor.status, replacement == .moving ? .openingChanged : .unreadable)
            XCTAssertFalse(editor.ready)
            XCTAssertFalse(editor.canvas.isUserInteractionEnabled)
            XCTAssertTrue(editor.canLeaveAfterLoad)
            XCTAssertEqual(editor.canHandleQueuedOpen, replacement == .corrupt)
            XCTAssertTrue(offers.isEmpty)
            let files = try source.journalFiles()
            editor.save()
            XCTAssertEqual(try source.journalFiles(), files)
            XCTAssertEqual(try Data(contentsOf: url), changed)
            guard replacement == .moving else { return }
            try stable.write(to: url, options: .atomic)
            editor.restoreIfNeeded()
            XCTAssertFalse(editor.ready)
            XCTAssertTrue(offers.isEmpty)
            editor.restore() // explicit retry reads the now-stable inline revision
        }

        XCTAssertTrue(editor.ready)
        XCTAssertTrue(editor.canvas.isUserInteractionEnabled)
        XCTAssertEqual(editor.status, .saved)
        XCTAssertEqual(offers, [try source.journalFiles()])
        XCTAssertEqual(editor.blocks.map(\.id), [latest.id])
        XCTAssertEqual(editor.drawing.strokes.count, 1)
        XCTAssertEqual(try Data(contentsOf: url), stable)
    }
}
#endif

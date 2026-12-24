import UIKit
import XCTest
@testable import MilesWrite

extension BoardTests {
    @MainActor
    func testBackgroundAudioModePreservesExistingProcessingTasks() throws {
        let modes = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String])
        XCTAssertTrue(modes.contains("audio"))
        XCTAssertTrue(modes.contains("processing"))
    }

    #if DEBUG && targetEnvironment(simulator)
    @MainActor
    func testBackgroundChoiceCannotTransferToAnotherTakeOrSurviveInterruption() throws {
        try store.save(Board())
        let board = openBoard()
        if !board.ready { board.restore() }
        XCTAssertTrue(board.ready)
        let voice = board.voice
        let bytes = Data("interrupted-aac".utf8)
        try voice.stageCaptureForTesting(bytes: bytes)
        let take = try XCTUnwrap(voice.activeTakeForControls)
        XCTAssertFalse(voice.permitsBackgroundCapture)
        voice.setBackgroundCapture(true, for: "stale")
        XCTAssertNil(voice.backgroundTake)
        voice.setBackgroundCapture(true, for: take)
        XCTAssertTrue(voice.permitsBackgroundCapture)
        voice.sceneBecameInactive(ownsNotebook: true)
        XCTAssertEqual(voice.backgroundTake, take)
        XCTAssertTrue(voice.capturing)
        voice.setBackgroundCapture(false, for: take)
        XCTAssertFalse(voice.permitsBackgroundCapture)
        voice.setBackgroundCapture(true, for: take)
        voice.sceneBecameInactive(ownsNotebook: false)
        XCTAssertNil(voice.backgroundTake)
        voice.paused = true
        voice.setBackgroundCapture(true, for: take)
        XCTAssertNil(voice.backgroundTake)
        voice.paused = false
        voice.setBackgroundCapture(true, for: take)
        XCTAssertTrue(voice.permitsBackgroundCapture)
        voice.interrupt()
        XCTAssertNil(voice.backgroundTake)
        voice.interruptedTake = take
        voice.setBackgroundCapture(true, for: take)
        XCTAssertFalse(voice.permitsBackgroundCapture)
        voice.interruptedTake = nil
        voice.setBackgroundCapture(true, for: take)
        XCTAssertTrue(voice.permitsBackgroundCapture)
        // This synthetic take has no playable container. Stop must revoke
        // consent and preserve the actual bytes even when the commit fails.
        XCTAssertFalse(voice.finish())
        XCTAssertNil(voice.backgroundTake)
        XCTAssertEqual(try voice.interruptedFiles.map { try Data(contentsOf: $0) }, [bytes])
        XCTAssertTrue(try store.load().blocks.isEmpty)
        try voice.stageCaptureForTesting(bytes: bytes)
        let next = try XCTUnwrap(voice.activeTakeForControls)
        XCTAssertNotEqual(next, take)
        voice.setBackgroundCapture(true, for: take)
        XCTAssertFalse(voice.permitsBackgroundCapture)
        voice.setBackgroundCapture(true, for: next)
        voice.setBackgroundCapture(false, for: take)
        XCTAssertEqual(voice.backgroundTake, next)
        voice.leave()
        XCTAssertNil(voice.backgroundTake)
        XCTAssertFalse(voice.capturing)
        XCTAssertEqual(try voice.interruptedFiles.map { try Data(contentsOf: $0) }, [bytes, bytes])
    }
    #endif
}

import AVFoundation
import Combine
import CryptoKit
import Observation
import os
import XCTest
import PencilKit
import UIKit
import SQLite3
@testable import MilesWrite

final class BoardTests: XCTestCase {
    var store: BoardStore!

    override func setUp() {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        store = BoardStore(url: directory.appending(path: "test.mwpk"))
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: store.url.deletingLastPathComponent())
    }

    func sample() -> PKDrawing {
        let points = (0..<12).map { index in
            PKStrokePoint(location: CGPoint(x: 4080 + index, y: 4100),
                          timeOffset: Double(index) / 120, size: CGSize(width: 3, height: 3),
                          opacity: 1, force: 0.6, azimuth: 0, altitude: .pi / 2)
        }
        let path = PKStrokePath(controlPoints: points, creationDate: Date())
        return PKDrawing(strokes: [PKStroke(ink: PKInk(.pen, color: .black), path: path)])
    }

    func testFirstOpenThenSaveAndReopen() throws {
        XCTAssertTrue(try store.load().drawing.strokes.isEmpty)
        try store.save(Board(drawing: sample(), zoom: 2, center: CGPoint(x: 2048, y: 2000)))
        let loaded = try store.load()
        XCTAssertEqual(loaded.drawing.strokes.count, 1)
        XCTAssertEqual(loaded.drawing.strokes.first?.path.count, 12)
        XCTAssertEqual(loaded.zoom, 2)
        XCTAssertEqual(loaded.offset(in: CGSize(width: 800, height: 600)), CGPoint(x: 3696, y: 3700))
        try store.save(Board())
        XCTAssertTrue(try store.load().drawing.strokes.isEmpty)
    }
}

extension BoardTests {
    @MainActor
    func openBoard() -> CanvasController {
        let controller = CanvasController(store: store)
        controller.view.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        return controller
    }
}

extension BoardTests {
    @MainActor
    func testSystemNavigationWaitsForLoadButCanLeaveDamagedBoard() throws {
        try FileManager.default.createDirectory(at: store.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([0]).write(to: store.url)
        let c = CanvasController(store: store)
        XCTAssertFalse(c.isViewLoaded)
        XCTAssertTrue(c.canLeaveWithoutLoading)
        XCTAssertFalse(c.canLeaveAfterLoad)
        c.loadViewIfNeeded()
        XCTAssertFalse(c.canLeaveWithoutLoading)
        c.restore()
        XCTAssertFalse(c.ready)
        XCTAssertTrue(c.canLeaveAfterLoad)
        XCTAssertEqual(try Data(contentsOf: store.url), Data([0]))
    }
}

extension BoardTests {
    @MainActor
    func testAccessibleRecordingCommandsBindToTheTakeAndAdvertisedAction() {
        let one = "synthetic-take-one", two = "synthetic-take-two"
        for action: RecordingSession.ActiveCommand in [.pause, .resume, .mark, .finish] {
            XCTAssertFalse(RecordingSession.accepts(action, for: one, active: nil, paused: false))
            XCTAssertFalse(RecordingSession.accepts(action, for: one, active: two, paused: true))
        }
        XCTAssertTrue(RecordingSession.accepts(.mark, for: one, active: one, paused: true))
        XCTAssertTrue(RecordingSession.accepts(.finish, for: one, active: one, paused: false))
        XCTAssertTrue(RecordingSession.accepts(.pause, for: one, active: one, paused: false))
        XCTAssertFalse(RecordingSession.accepts(.pause, for: one, active: one, paused: true))
        XCTAssertTrue(RecordingSession.accepts(.resume, for: one, active: one, paused: true))
        XCTAssertFalse(RecordingSession.accepts(.resume, for: one, active: one, paused: false))
    }
}

extension BoardTests {
    func testRecordingSearchPeekOnlyLocatesExistingVisibleSourceInCurrentBook() {
        let box = CGRect(x: 1, y: 4, width: 40, height: 20)
        let item = BoardBlock(kind: .text, frame: box, text: "Sample")
        let plain = Destination(point: .zero, block: item.id, page: nil, bounds: box)
        XCTAssertEqual(LiveRecordingSearchRoute.resolve(plain, block: item, focused: false),
                       .point(CGPoint(x: box.midX, y: box.midY), box))
        XCTAssertEqual(LiveRecordingSearchRoute.resolve(plain, block: nil, focused: false), .missing)
        XCTAssertEqual(LiveRecordingSearchRoute.resolve(plain, block: item, focused: true), .needsFullNavigation)
        let playback = Destination(point: .zero, block: item.id, page: nil, reviewInk: true)
        XCTAssertEqual(LiveRecordingSearchRoute.resolve(playback, block: item, focused: false), .needsFullNavigation)
        let page = Destination(point: .zero, block: item.id, page: 1)
        XCTAssertEqual(LiveRecordingSearchRoute.resolve(page, block: item, focused: false), .needsFullNavigation)
        XCTAssertFalse(LiveRecordingSearchRoute.targetStillExists(plain, block: nil))
        XCTAssertFalse(LiveRecordingSearchRoute.targetStillExists(page, block: item))
        let missingAudio = Destination(point: .zero, block: item.id, page: nil,
                                      recording: RecordingLocation(time: 12, summary: false))
        XCTAssertFalse(LiveRecordingSearchRoute.targetStillExists(missingAudio, block: item))
        XCTAssertTrue(LiveRecordingSearchRoute.targetStillExists(plain, block: item))
    }

    func testEndingRecordingForNavigationNeverAppliesAnOldTakeOrAccountDecision() {
        let book = UUID(), source = NotebookBackupTicket(book: book, workspace: "example", generation: 5)
        let request = LiveRecordingNavigation(source: source, take: "one", open: {})
        XCTAssertTrue(request.matches(book: book, workspace: "example", generation: 5, take: "one"))
        XCTAssertFalse(request.matches(book: book, workspace: "example", generation: 5, take: "two"))
        XCTAssertFalse(request.matches(book: book, workspace: "example", generation: 6, take: "one"))
        XCTAssertFalse(request.matches(book: UUID(), workspace: "example", generation: 5, take: "one"))
        XCTAssertFalse(request.matches(book: book, workspace: "other", generation: 5, take: "one"))
        XCTAssertFalse(request.matches(book: book, workspace: "example", generation: 5, take: nil))
    }
}

extension BoardTests {
    @MainActor
    func testOrdinaryEditorsRemainExclusiveAndRequireAnExplicitHandoff() {
        let ownership = EditorOwnership()
        var primary: EditorClaim? = EditorClaim(ownership: ownership)
        weak var previous = primary
        XCTAssertTrue(primary?.owns == true)
        XCTAssertTrue(ownership.occupied)

        let second = EditorClaim(ownership: ownership)
        XCTAssertFalse(second.owns)
        XCTAssertFalse(second.acquire())
        var other: EditorClaim? = EditorClaim(ownership: ownership)
        XCTAssertFalse(other?.owns == true)
        other = nil
        XCTAssertTrue(ownership.occupied)
        XCTAssertFalse(second.acquire(), "Closing a non-writer must not release the writer")

        primary = nil
        XCTAssertNil(previous)
        XCTAssertFalse(ownership.occupied)
        XCTAssertFalse(second.owns, "Releasing the writer cannot automatically transfer another window")
        XCTAssertTrue(second.acquire())
        XCTAssertTrue(second.acquire(), "The same window can retain its own exclusive claim")
        XCTAssertTrue(ownership.occupied)
        let later = EditorClaim(ownership: ownership)
        XCTAssertFalse(later.owns)
        XCTAssertFalse(later.acquire())
    }

    @MainActor
    func testOrdinaryWindowPublishesRealVacancyWithoutAcquiringForTheWaitingWindow() async {
        let ownership = EditorOwnership()
        let acquisition = XCTestExpectation(description: "initial writer was reported occupied")
        let vacancy = XCTestExpectation(description: "availability changed when the writer was released")
        var releasing = false
        let subscription = ownership.objectWillChange.sink {
            if releasing {
                if !ownership.occupied { vacancy.fulfill() }
            } else if ownership.occupied {
                acquisition.fulfill()
            }
        }
        defer { subscription.cancel() }

        var primary: EditorClaim? = EditorClaim(ownership: ownership)
        XCTAssertTrue(primary?.owns == true)
        let second = EditorClaim(ownership: ownership)
        let acquired = await XCTWaiter.fulfillment(of: [acquisition], timeout: 2)
        XCTAssertEqual(acquired, .completed)
        XCTAssertTrue(primary?.owns == true)
        XCTAssertTrue(ownership.occupied)
        // Drain the acquisition publication before testing the separate deinit event.
        releasing = true
        primary = nil
        let released = await XCTWaiter.fulfillment(of: [vacancy], timeout: 2)
        XCTAssertEqual(released, .completed)
        XCTAssertFalse(second.owns)
        XCTAssertTrue(second.acquire())
    }
}

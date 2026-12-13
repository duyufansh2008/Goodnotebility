import XCTest
import PencilKit
@testable import MilesWrite

final class BoardTests: XCTestCase {
    private var store: BoardStore!

    override func setUp() {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        store = BoardStore(url: directory.appending(path: "test.mwpk"))
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: store.url.deletingLastPathComponent())
    }

    private func sample() -> PKDrawing {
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

    func testClampAtBoardEdges() {
        let board = Board(zoom: 0.25, center: CGPoint(x: -500, y: 9000))
        XCTAssertEqual(board.offset(in: CGSize(width: 800, height: 600)), CGPoint(x: 0, y: 1448))
    }

    @MainActor
    private func openBoard() -> CanvasController {
        let controller = CanvasController(store: store)
        controller.view.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        return controller
    }

    @MainActor
    func testPencilPanAndFingerOptIn() {
        let controller = openBoard()
        controller.setFingerDrawing(false)
        XCTAssertEqual(controller.canvas.drawingPolicy, .pencilOnly)
        XCTAssertEqual(controller.canvas.panGestureRecognizer.minimumNumberOfTouches, 1)
        controller.setFingerDrawing(true)
        XCTAssertEqual(controller.canvas.drawingPolicy, .anyInput)
        XCTAssertEqual(controller.canvas.panGestureRecognizer.minimumNumberOfTouches, 2)
    }

    @MainActor
    func testAutosaveAndRecovery() async throws {
        let controller = openBoard()
        controller.canvas.drawing = sample()
        controller.canvas.zoomScale = 2
        controller.canvas.contentOffset = CGPoint(x: 500, y: 650)
        controller.canvasViewDrawingDidChange(controller.canvas)
        let start = ContinuousClock.now
        while controller.status == .pending && start.duration(to: .now) < .seconds(15) {
            try await Task.sleep(for: .milliseconds(50))
        }
        print("AUTOSAVE_ELAPSED", start.duration(to: .now))
        XCTAssertEqual(controller.status, .saved)
        let restored = openBoard()
        XCTAssertEqual(restored.canvas.drawing.strokes.count, 1)
        XCTAssertEqual(restored.canvas.zoomScale, 2, accuracy: 0.01)
        XCTAssertEqual(restored.canvas.contentOffset.x, 500, accuracy: 1)
        XCTAssertEqual(restored.canvas.contentOffset.y, 650, accuracy: 1)
    }

    @MainActor
    func testSaveBeforeSwitchWinsAgainstQueuedSnapshot() async throws {
        let c = openBoard()
        c.canvas.drawing = sample()
        c.canvasViewDrawingDidChange(c.canvas)
        try await Task.sleep(for: .milliseconds(470))
        c.canvas.drawing = PKDrawing()
        c.canvas.zoomScale = 1.5
        c.canvasViewDrawingDidChange(c.canvas)
        c.save()
        XCTAssertEqual(c.status, .saved)
        let file = try store.load()
        XCTAssertEqual(file.zoom, 1.5, accuracy: 0.01)
        XCTAssertTrue(file.drawing.strokes.isEmpty)
        try await Task.sleep(for: .milliseconds(550))
        XCTAssertTrue(try store.load().drawing.strokes.isEmpty)
    }

    @MainActor
    func testBrokenFileCannotBeOverwrittenByBackgroundSave() throws {
        try store.save(Board())
        let damaged = Data([1, 2, 3])
        try damaged.write(to: store.url)
        let controller = openBoard()
        XCTAssertEqual(controller.status, .unreadable)
        controller.save()
        XCTAssertEqual(try Data(contentsOf: store.url), damaged)
    }

    @MainActor
    func testHistoryKeepsEditsAndRedoAfterReplacingDrawing() throws {
        let controller = CanvasController(store: store)
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        controller.view.layoutIfNeeded()
        controller.restore()
        controller.replaceInk(sample())
        XCTAssertEqual(controller.canvas.drawing.strokes.count, 1)
        controller.undo()
        XCTAssertTrue(controller.canvas.drawing.strokes.isEmpty)
        controller.redo()
        XCTAssertEqual(controller.canvas.drawing.strokes.count, 1)
        controller.undo()
        controller.apply(BoardBlock(kind: .text, frame: CGRect(x: 0, y: 0, width: 180, height: 64), text: "test"))
        XCTAssertFalse(try XCTUnwrap(controller.undoManager).canRedo)
        controller.undo()
        XCTAssertTrue(controller.blocks.isEmpty)
        controller.redo()
        XCTAssertEqual(controller.blocks.first?.text, "test")
        controller.save()
    }
}

extension BoardTests {
    func testOptionalInkGroupTable() throws {
        var board = Board(drawing: sample())
        let old = try BoardStore.encode(board)
        XCTAssertTrue(try BoardStore.decode(old).inkGroups.isEmpty)
        board.inkGroups = ["1000.005": UUID().uuidString]
        XCTAssertEqual(try BoardStore.decode(BoardStore.encode(board)).inkGroups, board.inkGroups)
    }

    @MainActor
    func testAccountWorkspacesKeepGuestAndRemoteCopiesSeparate() throws {
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root)
        let guest = library.current
        XCTAssertEqual(guest.store.url, root.appending(path: "Notebook.mwpk"))
        try guest.store.save(Board(zoom: 2))
        let original = try Data(contentsOf: guest.store.url)
        try library.activate(subject: "account-a")
        XCTAssertNotEqual(library.current.store.url, guest.store.url)
        XCTAssertTrue(try library.current.store.load().drawing.strokes.isEmpty)
        try library.create(Board(zoom: 3), title: "private")
        let privateBoard = library.current
        let copy = try library.appendRemote(Board(zoom: 1.5), title: "remote")
        XCTAssertEqual(library.current, privateBoard)
        XCTAssertThrowsError(try library.open(guest))
        try library.activate(subject: "account-b")
        XCTAssertFalse(library.books.contains(copy))
        XCTAssertThrowsError(try library.open(privateBoard))
        XCTAssertThrowsError(try library.archive(privateBoard))
        XCTAssertEqual(library.books.count, 1)
        try library.activate(subject: "")
        XCTAssertEqual(guest, library.current)
        XCTAssertEqual(try Data(contentsOf: guest.store.url), original)
        let reopened = Library(root: root)
        try reopened.activate(subject: "account-a")
        XCTAssertEqual(reopened.current, privateBoard)
        XCTAssertEqual(try reopened.current.store.load().zoom, 3)
        XCTAssertEqual(reopened.books.last, copy)
        XCTAssertEqual(try copy.store.load().zoom, 1.5)
    }

    @MainActor
    func testCorruptWorkspaceDoesNotReplaceActiveLibrary() throws {
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root)
        let guest = library.current
        try library.activate(subject: "account")
        let index = library.current.directory.appending(path: "Library.json")
        try library.activate(subject: "")
        let invalid = Data("invalid".utf8)
        try invalid.write(to: index)
        XCTAssertThrowsError(try library.activate(subject: "account"))
        XCTAssertEqual(library.workspace, "")
        XCTAssertEqual(library.current, guest)
        XCTAssertEqual(try Data(contentsOf: index), invalid)
    }
}

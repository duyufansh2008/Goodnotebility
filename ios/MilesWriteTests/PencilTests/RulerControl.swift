import PencilKit
import XCTest
@testable import MilesWrite

extension PencilTests {
    @MainActor
    func testRulerUsesOneNativeStateForGestureAndExplicitControlWithoutChangingSelectedInk() async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = BoardStore(url: directory.appending(path: "Ruler.mwpk"))
        try store.save(Board())
        let board = CanvasController(store: store)
        board.view.frame = CGRect(x: 0, y: 0, width: 768, height: 600)
        board.view.layoutIfNeeded()
        if !board.ready { board.restore() }
        XCTAssertTrue(board.ready)
        board.instrument = .marker
        board.tools.markerColor = "#c84549"
        board.tools.marker = 11
        board.save()
        let before = try Data(contentsOf: store.url)
        XCTAssertFalse(board.canvas.isRulerActive)
        board.setRuler(true)
        XCTAssertTrue(board.canvas.isRulerActive)
        XCTAssertEqual(board.instrument, .marker)
        XCTAssertEqual(board.tools.markerColor, "#c84549")
        XCTAssertEqual(board.tools.marker, 11)
        board.setRuler(true)
        XCTAssertTrue(board.canvas.isRulerActive)
        board.toggleRuler()
        XCTAssertFalse(board.canvas.isRulerActive)
        board.toggleRuler()
        XCTAssertTrue(board.canvas.isRulerActive)
        board.setRuler(false)
        XCTAssertFalse(board.canvas.isRulerActive)

        // Exercise the actual PencilKit delegate edges rather than faking a busy flag.
        board.canvasViewDidBeginUsingTool(board.canvas)
        XCTAssertTrue(board.inkControls.busy)
        XCTAssertFalse(board.canToggleRuler)
        board.setRuler(true)
        board.toggleRuler()
        XCTAssertFalse(board.canvas.isRulerActive)
        board.canvasViewDidEndUsingTool(board.canvas)
        XCTAssertTrue(board.inkControls.busy, "The final drawing callback may still arrive.")
        XCTAssertFalse(board.canToggleRuler)
        board.setRuler(true)
        board.toggleRuler()
        XCTAssertFalse(board.canvas.isRulerActive)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertFalse(board.inkControls.busy)
        XCTAssertTrue(board.canToggleRuler)
        board.setRuler(true)
        XCTAssertTrue(board.canvas.isRulerActive)
        board.toggleRuler()
        XCTAssertFalse(board.canvas.isRulerActive)

        board.zoomingBoard = true
        XCTAssertFalse(board.canToggleRuler)
        board.setRuler(true)
        XCTAssertFalse(board.canvas.isRulerActive)
        board.toggleRuler()
        XCTAssertFalse(board.canvas.isRulerActive)
        board.zoomingBoard = false
        XCTAssertTrue(board.canToggleRuler)
        let unloaded = CanvasController(store: store)
        XCTAssertFalse(unloaded.canToggleRuler)
        unloaded.setRuler(true)
        XCTAssertFalse(unloaded.ready)

        XCTAssertTrue(board.drawing.strokes.isEmpty)
        board.save()
        XCTAssertEqual(try Data(contentsOf: store.url), before, "Ruler state is transient")
        board.instrument = .move
        board.toggleRuler()
        XCTAssertTrue(board.canvas.isRulerActive)
        XCTAssertEqual(board.instrument, .pen)
        board.toggleRuler()
        XCTAssertFalse(board.canvas.isRulerActive)
    }
}

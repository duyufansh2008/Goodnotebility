import PencilKit
import UIKit
import XCTest
@testable import MilesWrite

extension PencilTests {
    @MainActor
    func testCoveringMountedDeskHidesNativeSurfaceWithoutChangingPaper() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = BoardStore(url: url)
        let original = PKDrawing(strokes: [mark(CGPoint(x: 80, y: 140), PKInk(.pen, color: .blue))])
        try store.save(Board(drawing: original, center: CGPoint(x: 330, y: 400)))
        let c = makeBoard(url)
        XCTAssertTrue(c.ready)
        XCTAssertEqual(c.drawing.strokes.count, 1)
        XCTAssertTrue(BoardStore.hasPrefix(c.drawing.strokes, original))
        let view = try XCTUnwrap(c.view)
        let surface = c.canvas
        let revision = c.contentRevision
        let zoom = surface.zoomScale
        let offset = surface.contentOffset
        let editable = surface.isUserInteractionEnabled
        XCTAssertTrue(surface.isAccessibilityElement)
        XCTAssertFalse(surface.isHidden)
        XCTAssertFalse(surface.accessibilityElementsHidden)
        XCTAssertFalse(view.accessibilityElementsHidden)

        // Two cover/uncover round trips use the same loaded editor, and
        // hiding its native layer must never grant an unavailable editor access.
        for _ in 0..<2 {
            c.setReaderCover(true)
            XCTAssertTrue(surface.isHidden)
            XCTAssertFalse(surface.isAccessibilityElement)
            XCTAssertTrue(surface.accessibilityElementsHidden)
            XCTAssertTrue(view.accessibilityElementsHidden)
            XCTAssertEqual(surface.isUserInteractionEnabled, editable)
            c.setReaderCover(false)
            XCTAssertTrue(c.view === view)
            XCTAssertTrue(c.canvas === surface)
            XCTAssertFalse(surface.isHidden)
            XCTAssertTrue(surface.isAccessibilityElement)
            XCTAssertFalse(surface.accessibilityElementsHidden)
            XCTAssertFalse(view.accessibilityElementsHidden)
            XCTAssertEqual(surface.isUserInteractionEnabled, editable)
            XCTAssertEqual(c.contentRevision, revision)
            XCTAssertEqual(surface.zoomScale, zoom)
            XCTAssertEqual(surface.contentOffset, offset)
            XCTAssertEqual(c.drawing.strokes.count, 1)
            XCTAssertTrue(BoardStore.hasPrefix(c.drawing.strokes, original))
        }
        surface.isUserInteractionEnabled = false
        c.setReaderCover(true)
        c.setReaderCover(false)
        XCTAssertFalse(surface.isUserInteractionEnabled, "Uncovering does not grant an unavailable canvas input access.")
        XCTAssertEqual(c.contentRevision, revision)
        XCTAssertTrue(BoardStore.hasPrefix(c.drawing.strokes, original))
    }
}

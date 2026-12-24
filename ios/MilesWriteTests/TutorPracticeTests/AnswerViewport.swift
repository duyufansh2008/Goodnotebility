import PencilKit
import UIKit
import XCTest
@testable import MilesWrite

extension TutorPracticeTests {
    @MainActor
    func testNarrowReviewCanReachBothEndsWithoutScalingOrRewritingTheDraft() throws {
        let canvas = PKCanvasView()
        var viewport = QuestionScratchViewport()
        let wide = CGSize(width: 920, height: 210)
        let compact = CGSize(width: 240, height: 210)
        func resize(_ size: CGSize) {
            canvas.frame = CGRect(origin: .zero, size: size)
            viewport.fit(canvas, to: size)
        }
        func mark(_ x: CGFloat) -> PKStroke {
            let points = (0..<5).map {
                PKStrokePoint(location: CGPoint(x: x + CGFloat($0) * 10, y: 60), timeOffset: Double($0) / 60,
                              size: CGSize(width: 4, height: 4), opacity: 1, force: 1, azimuth: 0, altitude: 1)
            }
            return PKStroke(ink: PKInk(.pen, color: .black),
                            path: PKStrokePath(controlPoints: points, creationDate: Date(timeIntervalSince1970: 100)))
        }
        let left = mark(42), right = mark(810)
        let drawing = PKDrawing(strokes: [left, right])
        let original = drawing.dataRepresentation()
        canvas.drawing = drawing
        resize(wide)
        XCTAssertFalse(canvas.isScrollEnabled)
        resize(compact)
        XCTAssertTrue(canvas.isScrollEnabled)
        XCTAssertEqual(canvas.panGestureRecognizer.minimumNumberOfTouches, 2)
        XCTAssertTrue(canvas.bounds.contains(left.renderBounds))
        XCTAssertFalse(canvas.bounds.intersects(right.renderBounds))
        XCTAssertFalse(viewport.canMoveLeft)
        XCTAssertTrue(viewport.canMoveRight)
        for _ in 0..<4 {
            let previous = canvas.bounds
            viewport.move(canvas, right: true)
            XCTAssertTrue(previous.intersects(canvas.bounds))
        }
        XCTAssertTrue(canvas.bounds.contains(right.renderBounds))
        XCTAssertFalse(viewport.canMoveRight)
        XCTAssertTrue(viewport.canMoveLeft)
        XCTAssertEqual(canvas.zoomScale, 1)
        XCTAssertEqual(canvas.drawing.dataRepresentation(), original)
        canvas.contentOffset = .zero
        viewport.didPan(canvas)
        XCTAssertFalse(viewport.canMoveLeft)
        XCTAssertTrue(viewport.canMoveRight)

        // Clearing and undoing in a small window must reset and restore the
        // horizontal range. A lone stroke at the right must not reopen blank.
        viewport.move(canvas, right: true)
        canvas.drawing = PKDrawing()
        viewport.fit(canvas)
        XCTAssertFalse(viewport.canMoveLeft)
        XCTAssertFalse(viewport.canMoveRight)
        XCTAssertEqual(canvas.contentOffset, .zero)
        let restored = try PKDrawing(data: original)
        let restoredBytes = restored.dataRepresentation()
        canvas.drawing = restored
        viewport.fit(canvas)
        XCTAssertTrue(viewport.canMoveRight)
        resize(wide)
        XCTAssertFalse(canvas.isScrollEnabled)
        XCTAssertTrue(canvas.bounds.contains(canvas.drawing.bounds))
        XCTAssertEqual(canvas.drawing.strokes.map(\.renderBounds), drawing.strokes.map(\.renderBounds))
        XCTAssertEqual(canvas.drawing.dataRepresentation(), restoredBytes)
        canvas.drawing = PKDrawing(strokes: [right])
        resize(compact)
        XCTAssertTrue(canvas.bounds.contains(right.renderBounds))
        resize(wide)
        XCTAssertEqual(canvas.contentOffset, .zero)
        XCTAssertFalse(viewport.canMoveLeft)
        XCTAssertFalse(viewport.canMoveRight)
    }
}

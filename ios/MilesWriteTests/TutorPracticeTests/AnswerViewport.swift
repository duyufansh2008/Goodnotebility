import PencilKit
import UIKit
import XCTest
@testable import MilesWrite

extension TutorPracticeTests {
    @MainActor
    func testReviewInkSurvivesDepartureBeforeLayoutAndOnlyInstallsOnce() throws {
        let points = (0...4).map {
            PKStrokePoint(location: CGPoint(x: 390 + CGFloat($0) * 10, y: 70), timeOffset: Double($0) / 60,
                          size: CGSize(width: 4, height: 4), opacity: 1, force: 1, azimuth: 0, altitude: 1)
        }
        let stroke = PKStroke(ink: PKInk(.pen, color: .black),
                              path: PKStrokePath(controlPoints: points, creationDate: Date(timeIntervalSince1970: 100)))
        let bytes = PKDrawing(strokes: [stroke]).dataRepresentation()
        let pad = QuestionAnswerCanvas()
        pad.contentInsetAdjustmentBehavior = .never
        try pad.openDraft(bytes)
        XCTAssertTrue(pad.drawing.strokes.isEmpty)
        XCTAssertEqual(pad.draftInk, bytes, "Closing or typing before the row appears must keep the original ink")
        XCTAssertEqual(pad.answer.strokes.map(\.renderBounds), [stroke.renderBounds])
        let size = CGSize(width: 240, height: 210)
        pad.frame = CGRect(origin: .zero, size: size)
        var viewport = QuestionScratchViewport()
        viewport.fit(pad, to: size)
        pad.layoutIfNeeded()
        XCTAssertFalse(pad.point(inside: CGPoint(x: pad.bounds.midX, y: pad.bounds.midY), with: nil))
        XCTAssertTrue(pad.drawing.strokes.isEmpty)
        XCTAssertEqual(pad.draftInk, bytes)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = QuestionAnswerHost()
        host.view = pad
        window.addSubview(pad)
        host.beginAppearanceTransition(true, animated: false)
        pad.layoutIfNeeded()
        let presenting = expectation(description: "A laid-out row may still be entering the form")
        DispatchQueue.main.async { presenting.fulfill() }
        wait(for: [presenting], timeout: 3)
        XCTAssertTrue(pad.drawing.strokes.isEmpty)
        XCTAssertEqual(pad.draftInk, bytes)
        host.endAppearanceTransition()
        pad.layoutIfNeeded()
        let installed = expectation(description: "The first visible layout transfers the original drawing")
        DispatchQueue.main.async { installed.fulfill() }
        wait(for: [installed], timeout: 3)
        XCTAssertTrue(pad.bounds.contains(stroke.renderBounds))
        XCTAssertEqual(pad.drawing.strokes.map(\.renderBounds), [stroke.renderBounds])
        XCTAssertTrue(pad.point(inside: CGPoint(x: pad.bounds.midX, y: pad.bounds.midY), with: nil))
        let added = PKStroke(ink: stroke.ink, path: stroke.path,
                             transform: CGAffineTransform(translationX: 0, y: 36), mask: nil)
        pad.drawing = PKDrawing(strokes: pad.drawing.strokes + [added])
        let edited = pad.drawing.dataRepresentation()
        host.beginAppearanceTransition(false, animated: false)
        pad.removeFromSuperview()
        host.endAppearanceTransition()
        window.addSubview(pad)
        host.beginAppearanceTransition(true, animated: false)
        host.endAppearanceTransition()
        pad.setNeedsLayout()
        pad.layoutIfNeeded()
        XCTAssertEqual(pad.drawing.strokes.count, 2)
        XCTAssertTrue(try XCTUnwrap(pad.previewRect).contains(added.renderBounds))
        XCTAssertEqual(pad.draftInk, edited, "Reusing the form row must not replace a later edit")

        pad.answer = PKDrawing()
        XCTAssertNil(pad.previewRect)
        viewport.fit(pad)
        pad.restoreAfterLayout(PKDrawing(strokes: [stroke]))
        viewport.fit(pad)
        XCTAssertTrue(pad.drawing.strokes.isEmpty)
        XCTAssertEqual(pad.answer.strokes.count, 1)
        XCTAssertTrue(viewport.canMoveLeft)
        XCTAssertNotNil(pad.draftInk)
        pad.layoutIfNeeded()
        let restored = expectation(description: "Undo follows the restored scroll layout")
        DispatchQueue.main.async { restored.fulfill() }
        wait(for: [restored], timeout: 3)
        XCTAssertEqual(pad.drawing.strokes.map(\.renderBounds), [stroke.renderBounds])
        XCTAssertTrue(pad.bounds.contains(stroke.renderBounds))

        pad.layoutIfNeeded()
        XCTAssertTrue(try XCTUnwrap(pad.previewRect).contains(stroke.renderBounds))
        pad.removeFromSuperview()
        XCTAssertNil(pad.previewRect)

        // Revocation before the row mounts must discard the queued bytes.
        let locked = QuestionAnswerCanvas(frame: CGRect(origin: .zero, size: size))
        try locked.openDraft(bytes)
        locked.answer = PKDrawing()
        let lockedHost = QuestionAnswerHost()
        lockedHost.view = locked
        window.addSubview(locked)
        lockedHost.beginAppearanceTransition(true, animated: false)
        lockedHost.endAppearanceTransition()
        locked.layoutIfNeeded()
        XCTAssertTrue(locked.drawing.strokes.isEmpty)
        XCTAssertNil(locked.draftInk)

        // Also cover a lock between layout and the queued transfer.
        try locked.openDraft(bytes)
        locked.layoutIfNeeded()
        locked.answer = PKDrawing()
        let drained = expectation(description: "No delayed restoration after a lock")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 3)
        XCTAssertTrue(locked.drawing.strokes.isEmpty)
        XCTAssertNil(locked.draftInk)
    }

    @MainActor
    func testNarrowReviewCanReachBothEndsWithoutScalingOrRewritingTheDraft() throws {
        let canvas = QuestionAnswerCanvas()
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

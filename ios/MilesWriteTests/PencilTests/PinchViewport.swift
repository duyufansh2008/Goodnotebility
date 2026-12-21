import PDFKit
import PencilKit
import UIKit
import XCTest
@testable import MilesWrite

extension PencilTests {
    @MainActor
    func testPinchKeepsLastTwoTouchViewportOnLift() {
        let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let c = CanvasController(store: BoardStore(url: path))
        c.view.frame = CGRect(x: 0, y: 0, width: 1024, height: 768)
        c.view.layoutIfNeeded()
        if !c.ready { c.restore() }
        c.go(to: CGPoint(x: -1350, y: 370), animated: false)
        for scale: CGFloat in [1.8, 0.45, 14, 0.01, 8] {
            let focus = CGPoint(x: 223, y: 164)
            let end = CGPoint(x: 301, y: 211)
            let before = c.canvas.contentOffset
            let world = CGPoint(x: (before.x + focus.x) / c.canvas.zoomScale,
                                y: (before.y + focus.y) / c.canvas.zoomScale)
            c.beginBoardZoom(at: focus)
            c.updateBoardZoom(scale: scale, at: end, touches: 2)
            let offset = c.canvas.contentOffset
            let zoom = c.canvas.zoomScale
            XCTAssertEqual(world.x * zoom - offset.x, end.x, accuracy: 1)
            XCTAssertEqual(world.y * zoom - offset.y, end.y, accuracy: 1)
            c.updateBoardZoom(scale: .nan, at: focus, touches: 2)
            c.updateBoardZoom(scale: 0.1, at: .zero, touches: 1)
            c.endBoardZoom()
            XCTAssertEqual(c.canvas.contentOffset, offset)
            XCTAssertEqual(c.canvas.zoomScale, zoom)
            XCTAssertTrue(c.canvas.panGestureRecognizer.isEnabled)
            c.view.layoutIfNeeded()
            XCTAssertEqual(c.canvas.contentOffset, offset)
        }
    }

    @MainActor
    func testUnchangedBoardPinchPreservesTheSavedRevisionAndAnyPendingInk() throws {
        for pageLayout in [nil, NotePages()] as [NotePages?] {
            let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let path = root.appending(path: "unchanged-pinch.mwpk")
            let store = BoardStore(url: path)
            let ink = PKInk(.pen, color: .black)
            let original = mark(CGPoint(x: 90, y: 125), ink)
            _ = try store.save(Board(drawing: PKDrawing(strokes: [original]), zoom: 1.5,
                                     center: CGPoint(x: 280, y: 650), pages: pageLayout))
            let c = makeBoard(path)
            XCTAssertTrue(c.ready)
            XCTAssertEqual(c.status, .saved)
            let before = try store.journalFiles()
            let bytes = try Data(contentsOf: path)
            let beforeCenter = c.boardCenter, beforeZoom = c.canvas.zoomScale
            let gesture = FixturePinch()
            gesture.surface = c.view
            gesture.center = CGPoint(x: c.view.bounds.midX, y: c.view.bounds.midY)

            func stationaryPinch(_ terminal: UIGestureRecognizer.State) {
                gesture.phase = .began
                c.magnify(gesture)
                // UIKit can notify scrolling while the pan recognizer is being replaced.
                c.scrollViewDidScroll(c.canvas)
                gesture.phase = terminal
                c.magnify(gesture)
                c.scrollViewDidScroll(c.canvas)
                c.scrollViewDidZoom(c.canvas)
                XCTAssertEqual(c.boardCenter, beforeCenter)
                XCTAssertEqual(c.canvas.zoomScale, beforeZoom)
                XCTAssertTrue(c.canvas.panGestureRecognizer.isEnabled)
            }

            stationaryPinch(.cancelled)
            stationaryPinch(.ended)
            XCTAssertEqual(c.status, .saved)
            c.save()
            XCTAssertEqual(try store.journalFiles(), before)
            XCTAssertEqual(try Data(contentsOf: path), bytes)

            let more = mark(CGPoint(x: 140, y: 155), ink, seed: 9)
            c.replaceInk(PKDrawing(strokes: [original, more]))
            XCTAssertEqual(c.status, .pending)
            stationaryPinch(.cancelled)
            XCTAssertEqual(c.status, .pending, "An equal viewport must not clear the earlier content change")
            XCTAssertTrue(c.undoManager?.canUndo ?? false)
            c.save()
            XCTAssertNotEqual(try store.journalFiles(), before)
            XCTAssertEqual(try store.load().drawing.strokes.count, 2)
        }
    }

    @MainActor
    func testBoardPinchSavesRealClampingLateOffsetsAndAViewportSavedBeforeLift() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appending(path: "moving-pinch.mwpk")
        let store = BoardStore(url: path)
        _ = try store.save(Board(zoom: 1.25, center: CGPoint(x: 610, y: 725)))
        let c = makeBoard(path)
        XCTAssertTrue(c.ready)
        let gesture = FixturePinch()
        gesture.surface = c.view
        gesture.center = CGPoint(x: 280, y: 210)
        let initial = try store.journalFiles()
        let startingZoom = c.canvas.zoomScale
        gesture.phase = .began
        c.magnify(gesture)
        gesture.phase = .changed
        gesture.scale = 100
        c.magnify(gesture)
        XCTAssertNotEqual(c.canvas.zoomScale, startingZoom)
        gesture.phase = .ended
        c.magnify(gesture)
        let landedCenter = c.boardCenter, landedZoom = c.canvas.zoomScale
        XCTAssertEqual(landedZoom, Board.magnification.upperBound)
        c.save()
        let landed = try store.journalFiles()
        XCTAssertNotEqual(landed, initial)
        let saved = try store.load()
        XCTAssertEqual(saved.center, landedCenter)
        XCTAssertEqual(saved.zoom, landedZoom)

        // Equal terminal callbacks don't write again, but an actual late UIKit
        // coordinate change does. Verify the final geometry after PencilKit applies it.
        c.scrollViewDidScroll(c.canvas)
        c.scrollViewDidZoom(c.canvas)
        XCTAssertEqual(c.boardCenter, landedCenter)
        XCTAssertEqual(c.canvas.zoomScale, landedZoom)
        XCTAssertEqual(c.status, .saved)

        // At the exact maximum, further scaling cannot change zoom, but a
        // moving two-finger center is still real paper navigation and must save.
        gesture.phase = .began
        c.magnify(gesture)
        gesture.center = CGPoint(x: 355, y: 257)
        gesture.phase = .changed
        gesture.scale = 2
        c.magnify(gesture)
        gesture.phase = .ended
        c.magnify(gesture)
        let movedAtLimit = c.boardCenter
        XCTAssertEqual(c.canvas.zoomScale, landedZoom)
        XCTAssertNotEqual(movedAtLimit, landedCenter)
        c.save()
        XCTAssertEqual(try store.load().center, movedAtLimit)

        let offset = c.canvas.contentOffset
        c.canvas.setContentOffset(CGPoint(x: offset.x + 48, y: offset.y + 32), animated: false)
        c.scrollViewDidScroll(c.canvas)
        let lateCenter = c.boardCenter
        XCTAssertNotEqual(lateCenter, movedAtLimit)
        XCTAssertEqual(c.status, .pending)
        c.save()
        XCTAssertEqual(try store.load().center, lateCenter)

        gesture.phase = .began
        c.magnify(gesture)
        gesture.phase = .changed
        gesture.scale = 0.5
        c.magnify(gesture)
        let earlyCenter = c.boardCenter, earlyZoom = c.canvas.zoomScale
        XCTAssertNotEqual(earlyZoom, landedZoom)
        XCTAssertEqual(c.status, .saved)
        c.save()  // leaving or locking can synchronize before UIKit ends the gesture
        XCTAssertEqual(try store.load().center, earlyCenter)
        XCTAssertEqual(try store.load().zoom, earlyZoom)
        let beforeLift = try store.journalFiles()
        gesture.phase = .ended
        c.magnify(gesture)
        XCTAssertEqual(c.boardCenter, earlyCenter)
        XCTAssertEqual(c.canvas.zoomScale, earlyZoom)
        c.save()
        XCTAssertEqual(try store.journalFiles(), beforeLift)

        // A clean notebook must also preserve a true move when the scene
        // goes inactive before UIKit's recognizer reaches its terminal phase.
        gesture.phase = .began
        c.magnify(gesture)
        gesture.phase = .changed
        gesture.scale = 0.75
        c.magnify(gesture)
        let inactiveCenter = c.boardCenter, inactiveZoom = c.canvas.zoomScale
        XCTAssertNotEqual(inactiveZoom, earlyZoom)
        XCTAssertEqual(c.status, .saved, "Only the real inactivity entry may checkpoint this active move")
        c.saveForInactivity()
        let start = ContinuousClock.now
        while c.status == .pending && start.duration(to: .now) < .seconds(8) {
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertEqual(c.status, .saved)
        XCTAssertEqual(try store.load().center, inactiveCenter)
        XCTAssertEqual(try store.load().zoom, inactiveZoom)
        let beforeInactiveLift = try store.journalFiles()
        gesture.phase = .ended
        c.magnify(gesture)
        XCTAssertEqual(c.boardCenter, inactiveCenter)
        XCTAssertEqual(c.canvas.zoomScale, inactiveZoom)
        c.save()
        XCTAssertEqual(try store.journalFiles(), beforeInactiveLift)
    }

    @MainActor
    func testPinchReturnToStartingViewportPreservesInkAfterAMidGestureAutosave() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appending(path: "pinch-over-ink-save.mwpk")
        let store = BoardStore(url: path)
        _ = try store.save(Board(zoom: 1.25, center: CGPoint(x: 610, y: 725)))
        let c = makeBoard(path)
        let center = c.boardCenter, zoom = c.canvas.zoomScale, offset = c.canvas.contentOffset
        let focus = CGPoint(x: 240, y: 215)

        c.replaceInk(PKDrawing(strokes: [mark(CGPoint(x: 180, y: 190), PKInk(.pen, color: .black))]))
        XCTAssertEqual(c.status, .pending)
        c.beginBoardZoom(at: focus)
        c.updateBoardZoom(scale: 1.6, at: focus, touches: 2)
        let middle = c.boardCenter, middleZoom = c.canvas.zoomScale
        XCTAssertNotEqual(middleZoom, zoom)

        let start = ContinuousClock.now
        while c.status == .pending && start.duration(to: .now) < .seconds(8) {
            try await Task.sleep(for: .milliseconds(30))
        }
        let written = try store.load()
        XCTAssertEqual(c.status, .saved)
        XCTAssertEqual(written.drawing.strokes.count, 1)
        XCTAssertEqual(written.center, middle)
        XCTAssertEqual(written.zoom, middleZoom)

        c.updateBoardZoom(scale: 1, at: focus, touches: 2)
        c.canvas.setContentOffset(offset, animated: false)
        XCTAssertEqual(c.boardCenter, center)
        XCTAssertEqual(c.canvas.zoomScale, zoom)
        c.endBoardZoom()
        XCTAssertEqual(c.status, .pending)
        c.save()
        let restored = try store.load()
        XCTAssertEqual(restored.drawing.strokes.count, 1)
        XCTAssertEqual(restored.center, center)
        XCTAssertEqual(restored.zoom, zoom)
    }
}

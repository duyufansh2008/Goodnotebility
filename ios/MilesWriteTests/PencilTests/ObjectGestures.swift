import PDFKit
import PencilKit
import UIKit
import XCTest
@testable import MilesWrite

extension PencilTests {
    // Feed the production UIKit action with deterministic finger positions, not
    // directly into beginBoardZoom (which would bypass object hit testing).
    @MainActor
    final class FixturePinch: UIPinchGestureRecognizer {
        weak var surface: UIView?
        var center = CGPoint.zero
        var phase: UIGestureRecognizer.State = .possible
        override var state: UIGestureRecognizer.State {
            get { phase }
            set { phase = newValue }
        }
        override var numberOfTouches: Int { phase == .ended ? 0 : 2 }
        override func location(in view: UIView?) -> CGPoint {
            surface?.convert(center, to: view) ?? .zero
        }
        override func location(ofTouch i: Int, in view: UIView?) -> CGPoint {
            let p = CGPoint(x: center.x + (i == 0 ? -18 : 18), y: center.y)
            return surface?.convert(p, to: view) ?? .zero
        }
    }

    @MainActor
    private func fixtureImage() -> Data {
        let size = CGSize(width: 8, height: 8)
        return UIGraphicsImageRenderer(size: size).pngData {
            $0.cgContext.setFillColor(UIColor.blue.cgColor)
            $0.cgContext.fill(CGRect(origin: .zero, size: size))
        }
    }

    @MainActor
    private final class CancelledRotation: UIRotationGestureRecognizer {
        override var state: UIGestureRecognizer.State {
            get { .cancelled }
            set {}
        }
    }

    @MainActor
    func testRecordingCardRequiresSelectionAndQuickColorsKeepDistinctSlots() throws {
        let url = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:url) }
        let c = makeBoard(url)
        let clip = Recording.Clip(duration:1,audio:Data("0000ftyp12345678".utf8))
        let card = BoardBlock(kind:.recording,frame:CGRect(x:100,y:100,width:280,height:120),recording:Recording(clips:[clip]))
        c.apply(card,centerNew:false)
        let item = try XCTUnwrap(c.blocks.first)
        c.instrument = .move
        c.selected = nil
        let gesture = FixturePinch()
        gesture.surface = c.view
        gesture.phase = .began
        let z = c.canvas.zoomScale
        gesture.center = c.canvas.convert(CGPoint(x:(item.frame.midX+c.inkOrigin.x)*z,
                                                   y:(item.frame.midY+c.inkOrigin.y)*z),to:c.view)
        XCTAssertNil(c.target(for:gesture))
        c.selected = item.id
        XCTAssertEqual(c.target(for:gesture)?.id,item.id)
        XCTAssertEqual(BrushSwatch.quick(tool:.pen,pinned:"red"),[.black,.red,.blue])
        XCTAssertEqual(BrushSwatch.quick(tool:.marker,pinned:"red"),[.yellow,.green,.purple])
        let small = BoardBlock(kind:.image,frame:CGRect(x:0,y:0,width:24,height:48))
        XCTAssertNil(small.resizeTarget(by: 0.85, pages: nil))
        XCTAssertNotNil(small.resizeTarget(by: 1/0.85, pages: nil))
        let pages = NotePages()
        var text = BoardBlock(kind: .text, frame: pages.frame(0))
        text.size = 96
        XCTAssertNil(text.resizeTarget(by: 1/0.85, pages: pages))
        XCTAssertNotNil(text.resizeTarget(by: 0.85, pages: pages))
        text.frame.size.width -= 10
        text.frame.size.height /= 2
        XCTAssertEqual(text.resizeTarget(by: 1/0.85, pages: pages)?.size, 96)
        c.palette = true
        c.tap(c.pick)
        XCTAssertFalse(c.palette)
        XCTAssertEqual(c.selected, item.id)
    }

    @MainActor
    func testPinchOverImageNavigatesWithoutEditingOrSelecting() throws {
        for paged in [false, true] {
            let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let path = root.appending(path: "pinch.mwpk")
            let store = BoardStore(url: path)
            let frame = CGRect(x: 220, y: 280, width: 300, height: 220)
            let item = BoardBlock(kind: .image, frame: frame, data: fixtureImage())
            _ = try store.save(Board(center: CGPoint(x: frame.midX, y: frame.midY),
                                     blocks: [item], pages: paged ? NotePages() : nil))
            let c = makeBoard(path)
            let gesture = FixturePinch()
            gesture.surface = c.view
            for (tool, selection, factor): (Instrument, String?, CGFloat) in [
                (.pen, nil, 1.5), (.move, nil, 0.85), (.pen, item.id, 1.2)
            ] {
                c.instrument = tool
                c.selected = selection
                let before = c.canvas.zoomScale
                gesture.center = c.canvas.convert(
                    CGPoint(x: (frame.midX + c.inkOrigin.x) * before,
                            y: (frame.midY + c.inkOrigin.y) * before), to: c.view)
                gesture.phase = .began
                c.magnify(gesture)
                gesture.scale = factor
                gesture.phase = .changed
                c.magnify(gesture)
                gesture.phase = .ended
                c.magnify(gesture)
                XCTAssertEqual(c.canvas.zoomScale, before * factor, accuracy: 0.001)
                XCTAssertEqual(c.selected, selection)
                XCTAssertEqual(c.blocks, [item])
                XCTAssertFalse(c.undoManager?.canUndo ?? false)
                XCTAssertTrue(c.canvas.panGestureRecognizer.isEnabled)
            }
            c.save()
            XCTAssertEqual(try store.load().blocks, [item])
        }
    }

    @MainActor
    func testPinchOnSelectedImageResizesOnlyImageAndUndoesOnce() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appending(path: "selected.mwpk")
        let c = makeBoard(path)
        c.apply(BoardBlock(kind: .image, data: fixtureImage()))
        let item = try XCTUnwrap(c.activeBlock)
        c.undoManager?.removeAllActions()
        let zoom = c.canvas.zoomScale
        let offset = c.canvas.contentOffset
        let gesture = FixturePinch()
        gesture.surface = c.view
        gesture.center = c.canvas.convert(
            CGPoint(x: (item.frame.midX + c.inkOrigin.x) * zoom,
                    y: (item.frame.midY + c.inkOrigin.y) * zoom), to: c.view)
        gesture.phase = .began
        c.magnify(gesture)
        gesture.scale = 1.5
        gesture.phase = .changed
        c.magnify(gesture)
        c.turnObject(CancelledRotation()) // A secondary recognizer cannot discard the primary edit.
        gesture.phase = .ended
        c.magnify(gesture)
        XCTAssertEqual(c.canvas.zoomScale, zoom)
        XCTAssertEqual(c.canvas.contentOffset, offset)
        XCTAssertEqual(c.activeBlock?.id, item.id)
        let resized = try XCTUnwrap(c.activeBlock)
        XCTAssertEqual(resized.frame.width, item.frame.width * 1.5, accuracy: 0.001)
        XCTAssertEqual(resized.frame.height, item.frame.height * 1.5, accuracy: 0.001)
        c.undo()
        XCTAssertEqual(c.blocks, [item])
        XCTAssertFalse(c.undoManager?.canUndo ?? false)
    }

    @MainActor
    private final class InitialObjectDrag: UIPanGestureRecognizer {
        weak var surface: UIView?
        var center = CGPoint.zero
        var offset = CGPoint.zero
        override func translation(in view: UIView?) -> CGPoint { offset }
        var phase: UIGestureRecognizer.State = .began
        override var state: UIGestureRecognizer.State {
            get { phase }
            set { phase = newValue }
        }
        override func location(in view: UIView?) -> CGPoint { surface?.convert(center, to: view) ?? .zero }
    }

    @MainActor
    private final class FirstRotation: UIRotationGestureRecognizer {
        weak var surface: UIView?
        var center = CGPoint.zero
        var phase: UIGestureRecognizer.State = .began
        override var state: UIGestureRecognizer.State {
            get { phase }
            set { phase = newValue }
        }
        override var numberOfTouches: Int { phase == .ended ? 0 : 2 }
        override func location(in view: UIView?) -> CGPoint { surface?.convert(center, to: view) ?? .zero }
        override func location(ofTouch i: Int, in view: UIView?) -> CGPoint {
            surface?.convert(CGPoint(x: center.x + (i == 0 ? -18 : 18), y: center.y), to: view) ?? .zero
        }
    }

    @MainActor
    func testFirstRotationDoesNotSelectAndCompletedOneFingerTextDragStillUndoesWithoutResurrection() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let c = makeBoard(url)
        c.apply(BoardBlock(kind: .text, text: "Lesson"))
        let item = try XCTUnwrap(c.activeBlock)
        let z = c.canvas.zoomScale
        let centre = c.canvas.convert(CGPoint(x: (item.frame.midX + c.inkOrigin.x) * z,
                                               y: (item.frame.midY + c.inkOrigin.y) * z), to: c.view)
        c.selected = nil
        c.undoManager?.removeAllActions()
        let turn = FirstRotation()
        turn.surface = c.view; turn.center = centre
        c.turnObject(turn)
        turn.rotation = .pi / 6
        turn.phase = .changed; c.turnObject(turn)
        turn.phase = .ended; c.turnObject(turn)
        XCTAssertEqual(c.blocks, [item]); XCTAssertNil(c.selected)
        XCTAssertFalse(c.undoManager?.canUndo ?? true)
        let drag = InitialObjectDrag()
        drag.surface = c.view; drag.center = centre
        c.dragBlock(drag)
        drag.offset = CGPoint(x: 24, y: 10); drag.phase = .changed; c.dragBlock(drag)
        drag.phase = .ended; c.dragBlock(drag)
        let moved = try XCTUnwrap(c.activeBlock)
        XCTAssertEqual(moved.id, item.id)
        XCTAssertEqual(moved.frame.minX, item.frame.minX + 24 / z, accuracy: 0.001)
        c.undo()
        XCTAssertEqual(c.blocks, [item])
        XCTAssertFalse(c.undoManager?.canUndo ?? true)
        c.selected = nil
        drag.phase = .began; c.dragBlock(drag)
        c.change(item.id, to: nil)
        drag.phase = .ended; c.dragBlock(drag)
        XCTAssertTrue(c.blocks.isEmpty)
        XCTAssertNil(c.selected)
    }

    @MainActor
    func testPinchAfterFirstFingerOnTextOrTableNavigatesWithoutSelectingOrSavingAnEdit() throws {
        let frame = CGRect(x: 220, y: 280, width: 300, height: 220)
        for item in [BoardBlock(kind: .text, frame: frame, text: "Class notes"),
                     BoardBlock(kind: .sheet, frame: frame, rows: [["A", "B"]])] {
            let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: url) }
            let store = BoardStore(url: url)
            try store.save(Board(center: CGPoint(x: frame.midX, y: frame.midY), blocks: [item]))
            let c = makeBoard(url)
            c.instrument = .move
            c.selected = nil
            c.undoManager?.removeAllActions()
            let before = try XCTUnwrap(c.blocks.first)
            let z = c.canvas.zoomScale
            let centre = c.canvas.convert(CGPoint(x: (frame.midX + c.inkOrigin.x) * z,
                                                  y: (frame.midY + c.inkOrigin.y) * z), to: c.view)
            let first = InitialObjectDrag()
            first.surface = c.view
            first.center = centre
            c.dragBlock(first)
            XCTAssertNil(c.selected)
            let pinch = FixturePinch()
            pinch.surface = c.view
            pinch.center = centre
            pinch.phase = .began; c.magnify(pinch)
            pinch.scale = 1.3
            pinch.phase = .changed; c.magnify(pinch)
            pinch.phase = .ended; c.magnify(pinch)
            first.phase = .ended; c.dragBlock(first)
            XCTAssertEqual(c.canvas.zoomScale, z * 1.3, accuracy: 0.001)
            XCTAssertNil(c.selected)
            XCTAssertEqual(c.blocks, [before])
            XCTAssertFalse(c.undoManager?.canUndo ?? true)
            c.save()
            XCTAssertEqual(try store.load().blocks, [before])
        }
    }

    @MainActor
    func testPinchOverPDFPreservesContinuousPaperAndRequiresSelectionForFlipPage() throws {
        let size = CGSize(width: 300, height: 350)
        let pdf = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: size)).pdfData { context in context.beginPage() }
        for (mode, select, edit) in [("single", true, false), ("flip", false, false), ("flip", true, true)] {
            let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: url) }
            let c = makeBoard(url)
            c.apply(BoardBlock(kind: .pdf, data: pdf, mode: mode, pdfSizes: [size]))
            let item = try XCTUnwrap(c.activeBlock)
            c.selected = select ? item.id : nil
            c.undoManager?.removeAllActions()
            let z = c.canvas.zoomScale
            let pinch = FixturePinch()
            pinch.surface = c.view
            pinch.center = c.canvas.convert(CGPoint(x: (item.frame.midX + c.inkOrigin.x) * z,
                                                    y: (item.frame.midY + c.inkOrigin.y) * z), to: c.view)
            pinch.phase = .began; c.magnify(pinch)
            pinch.scale = 1.2
            pinch.phase = .changed; c.magnify(pinch)
            pinch.phase = .ended; c.magnify(pinch)
            XCTAssertEqual(c.selected, select ? item.id : nil)
            XCTAssertEqual(c.canvas.zoomScale, edit ? z : z * 1.2, accuracy: 0.001)
            let after = try XCTUnwrap(c.blocks.first)
            XCTAssertEqual(after.frame.width, item.frame.width * (edit ? 1.2 : 1), accuracy: 0.001)
            XCTAssertEqual(after.data, pdf)
            XCTAssertEqual(c.undoManager?.canUndo, edit)
            if edit { c.undo(); XCTAssertEqual(c.blocks, [item]) }
        }
    }

    @MainActor
    func testPinchOnExplicitlySelectedTextResizesOnlyTheTextAndUndoesOnce() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let c = makeBoard(url)
        c.apply(BoardBlock(kind: .text, text: "Class notes"))
        let item = try XCTUnwrap(c.activeBlock)
        XCTAssertEqual(c.instrument, .move)
        let z = c.canvas.zoomScale
        let pinch = FixturePinch()
        pinch.surface = c.view
        pinch.center = c.canvas.convert(CGPoint(x: (item.frame.midX + c.inkOrigin.x) * z,
                                                y: (item.frame.midY + c.inkOrigin.y) * z), to: c.view)
        c.undoManager?.removeAllActions()
        pinch.phase = .began; c.magnify(pinch)
        pinch.scale = 1.2
        pinch.phase = .changed; c.magnify(pinch)
        pinch.phase = .ended; c.magnify(pinch)
        XCTAssertEqual(c.canvas.zoomScale, z)
        let resized = try XCTUnwrap(c.activeBlock)
        XCTAssertEqual(resized.id, item.id)
        XCTAssertEqual(resized.frame.width, item.frame.width * 1.2, accuracy: 0.001)
        XCTAssertEqual(resized.text, item.text)
        c.undo()
        XCTAssertEqual(c.blocks, [item])
        XCTAssertFalse(c.undoManager?.canUndo ?? true)
    }
}

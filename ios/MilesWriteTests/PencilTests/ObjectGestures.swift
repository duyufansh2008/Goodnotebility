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

    @MainActor
    private func attachmentCard(_ kind: BlockKind, frame: CGRect) -> BoardBlock {
        // The native canvas receives a ready-to-place card, not a file picker
        // URL. These opaque source bytes test preservation, not file decoding
        // or video playback. Use real displayable text/thumbnail fallbacks.
        BoardBlock(kind: kind, title: "Lesson", frame: frame,
                   text: kind == .video ? "" : "Lecture notes",
                   data: Data(kind.rawValue.utf8),
                   thumbnail: kind == .video ? fixtureImage() : nil)
    }

    @MainActor
    func testPinchOverUnselectedDocumentAndVideoCardsNavigatesWithoutEditing() throws {
        for paged in [false, true] {
            for kind in [BlockKind.word, .presentation, .epub, .video] {
                let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
                defer { try? FileManager.default.removeItem(at: url) }
                let store = BoardStore(url: url)
                let frame = CGRect(x: 220, y: 280, width: 300, height: 220)
                let ink = PKDrawing(strokes: [mark(CGPoint(x: 60, y: 80), PKInk(.pen, color: .blue))])
                try store.save(Board(drawing: ink, center: CGPoint(x: frame.midX, y: frame.midY),
                                     pages: paged ? NotePages() : nil))
                let c = makeBoard(url)
                XCTAssertTrue(c.placeStagedBlock(attachmentCard(kind, frame: frame), centerNew: false))
                let item = try XCTUnwrap(c.activeBlock)
                c.save()
                XCTAssertEqual(c.status, .saved)
                c.undoManager?.removeAllActions()
                let original = c.drawing
                XCTAssertEqual(original.strokes.count, 1)
                XCTAssertTrue(BoardStore.hasPrefix(original.strokes, ink))

                // Pen mode is the reported problem. Selection mode without a
                // selected card must navigate too, even if the first finger
                // already began a drag before the second finger arrived.
                for tool in [Instrument.pen, .move] {
                    c.instrument = tool
                    c.selected = nil
                    let z = c.canvas.zoomScale
                    let revision = c.contentRevision
                    let center = c.canvas.convert(
                        CGPoint(x: (item.frame.midX + c.inkOrigin.x) * z,
                                y: (item.frame.midY + c.inkOrigin.y) * z), to: c.view)
                    let turn = FirstRotation()
                    turn.surface = c.view
                    turn.center = center
                    XCTAssertNil(c.target(for: turn))
                    c.turnObject(turn)
                    turn.rotation = .pi / 6
                    turn.phase = .changed; c.turnObject(turn)
                    turn.phase = .ended; c.turnObject(turn)
                    XCTAssertNil(c.selected)
                    XCTAssertEqual(c.blocks, [item])
                    XCTAssertEqual(c.contentRevision, revision)

                    let drag = InitialObjectDrag()
                    drag.surface = c.view
                    drag.center = center
                    if tool == .move {
                        c.dragBlock(drag)
                        XCTAssertNil(c.selected)
                    }

                    let pinch = FixturePinch()
                    pinch.surface = c.view
                    pinch.center = center
                    pinch.phase = .began; c.magnify(pinch)
                    pinch.scale = 1.25
                    pinch.phase = .changed; c.magnify(pinch)
                    pinch.phase = .ended; c.magnify(pinch)
                    if tool == .move {
                        drag.phase = .ended; c.dragBlock(drag)
                    }
                    XCTAssertEqual(c.canvas.zoomScale, z * 1.25, accuracy: 0.001)
                    XCTAssertEqual(c.instrument, tool)
                    XCTAssertNil(c.selected)
                    XCTAssertEqual(c.blocks, [item])
                    XCTAssertEqual(c.contentRevision, revision)
                    XCTAssertFalse(c.undoManager?.canUndo ?? true)
                    XCTAssertNil(c.moving)
                    XCTAssertTrue(c.canvas.panGestureRecognizer.isEnabled)
                    XCTAssertEqual(c.drawing.strokes.count, original.strokes.count)
                    XCTAssertTrue(BoardStore.hasPrefix(c.drawing.strokes, original))
                }
                let finalZoom = c.canvas.zoomScale
                c.save()
                XCTAssertEqual(c.status, .saved)
                let reopened = makeBoard(url)
                XCTAssertEqual(reopened.canvas.zoomScale, finalZoom, accuracy: 0.001)
                XCTAssertEqual(reopened.blocks, [item])
                XCTAssertEqual(reopened.drawing.strokes.count, original.strokes.count)
                XCTAssertTrue(BoardStore.hasPrefix(reopened.drawing.strokes, original))
                XCTAssertFalse(reopened.undoManager?.canUndo ?? true)
            }
        }
    }

    @MainActor
    func testPinchOnSelectedDocumentAndVideoCardsResizesOnlyTheCardAndUndoes() throws {
        for kind in [BlockKind.word, .presentation, .epub, .video] {
            let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: url) }
            let frame = CGRect(x: 220, y: 280, width: 300, height: 220)
            let store = BoardStore(url: url)
            try store.save(Board(center: CGPoint(x: frame.midX, y: frame.midY)))
            let c = makeBoard(url)
            XCTAssertTrue(c.placeStagedBlock(attachmentCard(kind, frame: frame), centerNew: false))
            let item = try XCTUnwrap(c.activeBlock)
            XCTAssertEqual(c.instrument, .move)
            c.undoManager?.removeAllActions()
            let z = c.canvas.zoomScale
            let offset = c.canvas.contentOffset
            let center = c.canvas.convert(
                CGPoint(x: (item.frame.midX + c.inkOrigin.x) * z,
                        y: (item.frame.midY + c.inkOrigin.y) * z), to: c.view)

            // A completed one-finger placement in the selection tool still
            // works. Only the unfinished drag preceding a pinch loses ownership.
            c.selected = nil
            let drag = InitialObjectDrag()
            drag.surface = c.view
            drag.center = center
            c.dragBlock(drag)
            XCTAssertNil(c.selected)
            drag.offset = CGPoint(x: 24, y: 10)
            drag.phase = .changed; c.dragBlock(drag)
            drag.phase = .ended; c.dragBlock(drag)
            let moved = try XCTUnwrap(c.activeBlock)
            XCTAssertEqual(moved.id, item.id)
            XCTAssertEqual(moved.frame.minX, item.frame.minX + 24 / z, accuracy: 0.001)
            XCTAssertEqual(moved.data, item.data)
            c.undo()
            XCTAssertEqual(c.blocks, [item])
            XCTAssertFalse(c.undoManager?.canUndo ?? true)
            c.undoManager?.removeAllActions()

            c.selected = item.id
            let revision = c.contentRevision
            let pinch = FixturePinch()
            pinch.surface = c.view
            pinch.center = center
            pinch.phase = .began
            XCTAssertEqual(c.target(for: pinch)?.id, item.id)
            c.magnify(pinch)
            pinch.scale = 1.2
            pinch.phase = .changed; c.magnify(pinch)
            pinch.phase = .ended; c.magnify(pinch)
            XCTAssertEqual(c.canvas.zoomScale, z)
            XCTAssertEqual(c.canvas.contentOffset, offset)
            let resized = try XCTUnwrap(c.activeBlock)
            XCTAssertEqual(resized.id, item.id)
            XCTAssertEqual(resized.frame.width, item.frame.width * 1.2, accuracy: 0.001)
            XCTAssertEqual(resized.frame.height, item.frame.height * 1.2, accuracy: 0.001)
            XCTAssertEqual(resized.data, item.data)
            XCTAssertGreaterThan(c.contentRevision, revision)
            c.undo()
            XCTAssertEqual(c.blocks, [item])
            XCTAssertFalse(c.undoManager?.canUndo ?? true)
            c.redo()
            XCTAssertEqual(c.blocks, [resized])
            c.save()
            XCTAssertEqual(c.status, .saved)
            XCTAssertEqual(makeBoard(url).blocks, [resized])

            c.undoManager?.removeAllActions()
            c.selected = resized.id
            let turn = FirstRotation()
            turn.surface = c.view
            turn.center = c.canvas.convert(
                CGPoint(x: (resized.frame.midX + c.inkOrigin.x) * z,
                        y: (resized.frame.midY + c.inkOrigin.y) * z), to: c.view)
            XCTAssertEqual(c.target(for: turn)?.id, resized.id)
            c.turnObject(turn)
            turn.rotation = .pi / 12
            turn.phase = .changed; c.turnObject(turn)
            turn.phase = .ended; c.turnObject(turn)
            let rotated = try XCTUnwrap(c.activeBlock)
            XCTAssertEqual(rotated.rotation, resized.rotation + .pi / 12, accuracy: 0.001)
            XCTAssertEqual(rotated.data, item.data)
            XCTAssertEqual(c.canvas.zoomScale, z)
            XCTAssertEqual(c.canvas.contentOffset, offset)
            c.undo()
            XCTAssertEqual(c.blocks, [resized])
            XCTAssertFalse(c.undoManager?.canUndo ?? true)
            c.save()
            XCTAssertEqual(c.status, .saved)
        }
    }
}

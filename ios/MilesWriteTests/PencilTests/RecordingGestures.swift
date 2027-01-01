import AVFoundation
import PencilKit
import UIKit
import XCTest
@testable import MilesWrite

extension PencilTests {
    // Deterministic UIKit action input. The same hit/ownership gate is called
    // by gestureRecognizerShouldBegin and the action; UIKit arbitration on a
    // physical screen is separate from the controller's path below.
    @MainActor
    private final class RecordingDrag: UIPanGestureRecognizer {
        weak var surface: UIView?
        var center = CGPoint.zero
        var offset = CGPoint.zero
        var phase: UIGestureRecognizer.State = .began
        override var state: UIGestureRecognizer.State {
            get { phase }
            set { phase = newValue }
        }
        override func location(in view: UIView?) -> CGPoint {
            surface?.convert(center, to: view) ?? .zero
        }
        override func translation(in view: UIView?) -> CGPoint { offset }
    }

    @MainActor
    private final class RecordingTap: UITapGestureRecognizer {
        weak var surface: UIView?
        var center = CGPoint.zero
        override func location(in view: UIView?) -> CGPoint {
            surface?.convert(center, to: view) ?? .zero
        }
    }

    @MainActor
    private func cardScreenPoint(_ item: BoardBlock, on editor: CanvasController) -> CGPoint {
        let z = editor.canvas.zoomScale
        return editor.canvas.convert(CGPoint(x: (item.frame.midX + editor.inkOrigin.x) * z,
                                             y: (item.frame.midY + editor.inkOrigin.y) * z), to: editor.view)
    }

    private func recordingGestureClip(in root: URL) throws -> Recording.Clip {
        let url = root.appending(path: "local-synthetic.m4a")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        do {
            let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64000]
            let writer = try AVAudioFile(forWriting: url, settings: settings)
            let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: writer.processingFormat, frameCapacity: 44100))
            pcm.frameLength = pcm.frameCapacity
            let samples = try XCTUnwrap(pcm.floatChannelData)[0]
            for index in 0..<Int(pcm.frameLength) { samples[index] = 0 }
            for _ in 0..<4 { try writer.write(from: pcm) }
        }
        let reader = try AVAudioFile(forReading: url)
        let clip = Recording.Clip(duration: Double(reader.length) / reader.processingFormat.sampleRate,
                                  audio: try Data(contentsOf: url))
        XCTAssertGreaterThan(clip.duration, 3.0)
        return clip
    }

    @MainActor
    func testWritingDragOverRecordingNavigatesButObjectToolCanMoveAndUndoIt() throws {
        for paged in [false, true] {
            let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let store = BoardStore(url: root.appending(path: "class.mwpk"))
            let clip = try recordingGestureClip(in: root)
            let item = BoardBlock(kind: .recording, frame: CGRect(x: 220, y: 300, width: 300, height: 120),
                                  recording: Recording(clips: [clip], marks: [1]))
            var locked = item
            locked.id = UUID().uuidString
            locked.frame = locked.frame.offsetBy(dx: 0, dy: 145)
            locked.recording?.locked = true
            let seed = PKDrawing(strokes: [mark(CGPoint(x: 60, y: 80), PKInk(.pen, color: .black))])
            try store.save(Board(drawing: seed, center: CGPoint(x: item.frame.midX, y: item.frame.midY),
                                 blocks: [item, locked], pages: paged ? NotePages() : nil), sharePDF: false)
            let c = makeBoard(store.url)
            XCTAssertTrue(c.ready)
            let baseline = c.drawing
            XCTAssertEqual(baseline.strokes.count, 1)
            XCTAssertTrue(BoardStore.hasPrefix(baseline.strokes, seed))
            XCTAssertEqual(c.blocks, [item, locked])
            let drag = RecordingDrag()
            drag.surface = c.view
            let point = CGPoint(x: item.frame.midX, y: item.frame.midY)
            for fingerDrawing in [false, true] {
                c.setFingerDrawing(fingerDrawing)
                for tool in [Instrument.pen, .marker, .eraser, .lasso, .text] {
                    c.instrument = tool
                    // A retained selection must not grant the writing tool
                    // movement permission on an audio card.
                    c.selected = item.id
                    c.undoManager?.removeAllActions()
                    let rev = c.contentRevision
                    let zoom = c.canvas.zoomScale
                    let offset = c.canvas.contentOffset
                    XCTAssertEqual(c.hit(point)?.id, item.id)
                    XCTAssertNil(c.objectDragTarget(at: point))
                    XCTAssertEqual(c.canvas.panGestureRecognizer.minimumNumberOfTouches,
                                   fingerDrawing && tool != .text ? 2 : 1)
                    XCTAssertTrue(c.canvas.panGestureRecognizer.isEnabled)
                    drag.center = cardScreenPoint(item, on: c)
                    drag.offset = .zero
                    drag.phase = .began; c.dragBlock(drag)
                    drag.offset = CGPoint(x: -36, y: -42)
                    drag.phase = .changed; c.dragBlock(drag)
                    drag.phase = .ended; c.dragBlock(drag)
                    XCTAssertNil(c.moving)
                    XCTAssertEqual(c.blocks, [item, locked])
                    XCTAssertEqual(c.selected, item.id)
                    XCTAssertEqual(c.contentRevision, rev)
                    XCTAssertEqual(c.canvas.zoomScale, zoom)
                    XCTAssertEqual(c.canvas.contentOffset, offset)
                    XCTAssertFalse(c.undoManager?.canUndo ?? true)
                    XCTAssertNil(c.voice.itemID)
                }
            }

            // Drive the native canvas's viewport on the same controller. This
            // does not synthesize a physical one-finger touch in UIKit.
            c.instrument = .pen
            c.setFingerDrawing(false)
            c.selected = nil
            c.undoManager?.removeAllActions()
            let navigationRevision = c.contentRevision
            let priorOffset = c.canvas.contentOffset
            let offset = CGPoint(x: priorOffset.x, y: priorOffset.y + 64)
            c.canvas.setContentOffset(offset, animated: false)
            c.scrollViewDidScroll(c.canvas)
            XCTAssertEqual(c.canvas.contentOffset.y, offset.y, accuracy: 0.1)
            XCTAssertNotEqual(c.canvas.contentOffset, priorOffset)
            XCTAssertEqual(c.blocks, [item, locked])
            XCTAssertEqual(c.contentRevision, navigationRevision)

            // First one finger; then two. A rejected object drag cannot obtain
            // selection or archive an edit when the pinch ends.
            for tool in [Instrument.pen, .move] {
                c.instrument = tool
                c.selected = nil
                c.undoManager?.removeAllActions()
                let revision = c.contentRevision
                let pinch = FixturePinch()
                drag.center = cardScreenPoint(item, on: c)
                drag.offset = .zero; drag.phase = .began; c.dragBlock(drag)
                if tool == .move { XCTAssertEqual(c.moving?.id, item.id) }
                else { XCTAssertNil(c.moving) }
                pinch.surface = c.view; pinch.center = drag.center
                let originalZoom = c.canvas.zoomScale
                pinch.phase = .began; c.magnify(pinch)
                pinch.scale = 1.2; pinch.phase = .changed; c.magnify(pinch)
                pinch.phase = .ended; c.magnify(pinch)
                drag.phase = .ended; c.dragBlock(drag)
                XCTAssertEqual(c.canvas.zoomScale, originalZoom * 1.2, accuracy: 0.001)
                XCTAssertNil(c.selected)
                XCTAssertNil(c.moving)
                XCTAssertEqual(c.blocks, [item, locked])
                XCTAssertFalse(c.undoManager?.canUndo ?? true)
                XCTAssertEqual(c.contentRevision, revision)
            }
            c.save()
            XCTAssertEqual(c.status, .saved)
            XCTAssertEqual(try store.load().blocks, [item, locked])
            XCTAssertEqual(try store.load().zoom, c.canvas.zoomScale, accuracy: 0.001)

            // A genuine saved recording's waveform still starts playback
            // in pen mode. Do not exercise or redefine the selection-mode
            // first-tap policy here (separate interaction fix).
            c.instrument = .pen
            let tap = RecordingTap()
            tap.surface = c.view
            tap.center = cardScreenPoint(item, on: c)
            c.tap(tap)
            XCTAssertEqual(c.voice.itemID, item.id)
            XCTAssertEqual(c.voice.elapsed, clip.duration / 2, accuracy: 0.01)
            XCTAssertTrue(c.voice.playing)
            XCTAssertTrue(c.voice.error.isEmpty)
            c.voice.close()

            c.instrument = .move
            c.selected = locked.id
            c.undoManager?.removeAllActions()
            let lockedPoint = CGPoint(x: locked.frame.midX, y: locked.frame.midY)
            XCTAssertEqual(c.hit(lockedPoint)?.id, locked.id)
            XCTAssertNil(c.objectDragTarget(at: lockedPoint))
            drag.center = cardScreenPoint(locked, on: c)
            drag.phase = .began; c.dragBlock(drag)
            drag.phase = .changed; c.dragBlock(drag)
            drag.phase = .ended; c.dragBlock(drag)
            XCTAssertNil(c.moving)
            XCTAssertEqual(c.blocks, [item, locked])
            XCTAssertFalse(c.undoManager?.canUndo ?? true)

            // A lock acquired after a drag begins must also prevent its
            // late movement commit, without discarding the updated lock.
            c.selected = item.id
            drag.center = cardScreenPoint(item, on: c)
            drag.offset = .zero; drag.phase = .began; c.dragBlock(drag)
            drag.offset = CGPoint(x: 24, y: 36); drag.phase = .changed; c.dragBlock(drag)
            var nowLocked = item
            nowLocked.recording?.locked = true
            c.change(item.id, to: nowLocked)
            let lockedRevision = c.contentRevision
            drag.phase = .ended; c.dragBlock(drag)
            XCTAssertNil(c.moving)
            XCTAssertEqual(c.blocks, [nowLocked, locked])
            XCTAssertEqual(c.contentRevision, lockedRevision)
            c.change(item.id, to: item)
            c.undoManager?.removeAllActions()
            c.selected = item.id
            drag.center = cardScreenPoint(item, on: c)
            drag.offset = .zero; drag.phase = .began; c.dragBlock(drag)
            drag.offset = CGPoint(x: 24, y: 36); drag.phase = .changed; c.dragBlock(drag)
            XCTAssertNotNil(c.moving)
            c.instrument = .pen
            let afterToolChange = c.contentRevision
            drag.offset = CGPoint(x: 60, y: 70); drag.phase = .changed; c.dragBlock(drag)
            drag.phase = .ended; c.dragBlock(drag)
            XCTAssertNil(c.moving)
            XCTAssertEqual(c.blocks, [item, locked])
            XCTAssertEqual(c.contentRevision, afterToolChange)
            XCTAssertFalse(c.undoManager?.canUndo ?? true)
            c.instrument = .move
            c.selected = item.id
            let z = c.canvas.zoomScale
            let preservedOffset = c.canvas.contentOffset
            let rev = c.contentRevision
            XCTAssertEqual(c.objectDragTarget(at: point)?.id, item.id)
            drag.center = cardScreenPoint(item, on: c)
            drag.offset = .zero
            drag.phase = .began; c.dragBlock(drag)
            XCTAssertEqual(c.moving?.id, item.id)
            drag.offset = CGPoint(x: 24, y: 36)
            drag.phase = .changed; c.dragBlock(drag)
            XCTAssertNotEqual(c.moving?.frame, item.frame)
            drag.phase = .cancelled; c.dragBlock(drag)
            XCTAssertNil(c.moving)
            XCTAssertEqual(c.blocks, [item, locked])
            XCTAssertEqual(c.contentRevision, rev)
            XCTAssertFalse(c.undoManager?.canUndo ?? true)

            drag.phase = .began; c.dragBlock(drag)
            drag.offset = CGPoint(x: 24, y: 36); drag.phase = .changed; c.dragBlock(drag)
            drag.phase = .ended; c.dragBlock(drag)
            let moved = try XCTUnwrap(c.blocks.first)
            XCTAssertEqual(moved.id, item.id)
            XCTAssertEqual(moved.frame.minX, item.frame.minX + 24 / z, accuracy: 0.001)
            XCTAssertEqual(moved.frame.minY, item.frame.minY + 36 / z, accuracy: 0.001)
            XCTAssertEqual(moved.recording, item.recording)
            XCTAssertEqual(c.canvas.zoomScale, z)
            XCTAssertEqual(c.canvas.contentOffset, preservedOffset)
            XCTAssertEqual(c.contentRevision, rev + 1)
            XCTAssertEqual(c.undoManager?.canUndo, true)
            c.undo()
            XCTAssertEqual(c.blocks, [item, locked])
            XCTAssertFalse(c.undoManager?.canUndo ?? true)
            c.redo()
            XCTAssertEqual(c.blocks, [moved, locked])
            c.save()
            XCTAssertEqual(c.status, .saved)
            let reopened = makeBoard(store.url)
            XCTAssertEqual(reopened.blocks, [moved, locked])
            XCTAssertEqual(reopened.drawing.strokes.count, 1)
            XCTAssertTrue(BoardStore.hasPrefix(reopened.drawing.strokes, baseline))
            XCTAssertEqual(reopened.blocks.first?.recording?.clips.first?.audio, clip.audio)
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    @MainActor
    func testCaptureDraftOnlyMovesInObjectToolAndFinalizesAtExplicitLocation() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = BoardStore(url: root.appending(path: "class.mwpk"))
        let clip = try recordingGestureClip(in: root)
        let seed = PKDrawing(strokes: [mark(CGPoint(x: 60, y: 80), PKInk(.pen, color: .black))])
        try store.save(Board(drawing: seed, center: CGPoint(x: 500, y: 500)), sharePDF: false)
        let c = makeBoard(store.url)
        let baseline = c.drawing
        XCTAssertEqual(baseline.strokes.count, 1)
        XCTAssertTrue(BoardStore.hasPrefix(baseline.strokes, seed))
        c.instrument = .pen
        c.setFingerDrawing(false)
        try c.voice.stageCaptureForTesting(bytes: clip.audio)
        let take = try XCTUnwrap(c.voice.activeTakeForControls)
        let item = BoardBlock(id: take, kind: .recording, frame: CGRect(x: 340, y: 440, width: 320, height: 120))
        c.showRecordingDraft(item)
        c.voice.savePlacement(item)
        defer { c.voice.capturing = false; c.voice.close(); c.voice.cancelTask() }
        let folder = store.url.appendingPathExtension("voice")
        let manifest = folder.appending(path: "draft.plist")
        func readDraft() throws -> RecordingSession.Draft {
            try PropertyListDecoder().decode(RecordingSession.Draft.self, from: Data(contentsOf: manifest))
        }

        c.undoManager?.removeAllActions()
        let rev = c.contentRevision
        let point = CGPoint(x: item.frame.midX, y: item.frame.midY)
        XCTAssertTrue(c.voice.isCapturing(item.id))
        XCTAssertEqual(c.hit(point)?.id, take)
        XCTAssertNil(c.objectDragTarget(at: point))
        let drag = RecordingDrag()
        drag.surface = c.view; drag.center = cardScreenPoint(item, on: c)
        drag.phase = .began; c.dragBlock(drag)
        drag.offset = CGPoint(x: 45, y: 55); drag.phase = .changed; c.dragBlock(drag)
        drag.phase = .ended; c.dragBlock(drag)
        XCTAssertEqual(c.recordingDraft, item)
        XCTAssertEqual(try readDraft().placement, item.frame)
        XCTAssertEqual(try Data(contentsOf: folder.appending(path: "00000.m4a")), clip.audio)
        XCTAssertEqual(c.contentRevision, rev)
        XCTAssertTrue(c.voice.isCapturing(item.id))
        XCTAssertFalse(c.undoManager?.canUndo ?? true)
        XCTAssertTrue(c.blocks.isEmpty)

        // One finger switching to two must navigate rather than move an
        // unfinished take, including when the move tool was already chosen
        // but the card had not been selected.
        for tool in [Instrument.pen, .move] {
            c.instrument = tool
            c.selected = nil
            let revision = c.contentRevision
            drag.center = cardScreenPoint(item, on: c)
            drag.offset = .zero; drag.phase = .began; c.dragBlock(drag)
            let pinch = FixturePinch()
            pinch.surface = c.view; pinch.center = drag.center
            let z = c.canvas.zoomScale
            pinch.phase = .began; c.magnify(pinch)
            pinch.scale = 1.2; pinch.phase = .changed; c.magnify(pinch)
            pinch.phase = .ended; c.magnify(pinch)
            drag.phase = .ended; c.dragBlock(drag)
            XCTAssertEqual(c.canvas.zoomScale, z * 1.2, accuracy: 0.001)
            XCTAssertNil(c.moving)
            XCTAssertNil(c.selected)
            XCTAssertEqual(c.recordingDraft, item)
            XCTAssertEqual(try readDraft().placement, item.frame)
            XCTAssertEqual(c.contentRevision, revision)
            XCTAssertTrue(c.voice.isCapturing(item.id))
            XCTAssertFalse(c.undoManager?.canUndo ?? true)
            XCTAssertEqual(try Data(contentsOf: folder.appending(path: "00000.m4a")), clip.audio)
            XCTAssertEqual(c.drawing.strokes.count, 1)
            XCTAssertTrue(BoardStore.hasPrefix(c.drawing.strokes, baseline))
        }
        c.instrument = .pen

        // A discrete press on the live card still uses its existing mark
        // command without granting drag ownership to the pen tool.
        let tap = RecordingTap()
        tap.surface = c.view
        let zBefore = c.canvas.zoomScale
        tap.center = c.canvas.convert(CGPoint(x: (item.frame.minX + 0.55 * item.frame.width + c.inkOrigin.x) * zBefore,
                                              y: (item.frame.minY + 0.85 * item.frame.height + c.inkOrigin.y) * zBefore),
                                       to: c.view)
        c.tap(tap)
        XCTAssertEqual(c.voice.marks.count, 1)
        XCTAssertTrue(c.voice.isCapturing(item.id))
        XCTAssertEqual(c.recordingDraft, item)

        // Selecting the object tool is sufficient for a deliberate move of
        // the live card (whose taps otherwise operate the recorder).
        c.instrument = .move
        let z = c.canvas.zoomScale
        XCTAssertEqual(c.objectDragTarget(at: point)?.id, take)
        drag.offset = .zero; drag.phase = .began; c.dragBlock(drag)
        drag.offset = CGPoint(x: 24, y: 36); drag.phase = .changed; c.dragBlock(drag)
        drag.phase = .cancelled; c.dragBlock(drag)
        XCTAssertEqual(c.recordingDraft, item)
        XCTAssertEqual(try readDraft().placement, item.frame)
        drag.offset = .zero; drag.phase = .began; c.dragBlock(drag)
        drag.offset = CGPoint(x: 24, y: 36); drag.phase = .changed; c.dragBlock(drag)
        drag.phase = .ended; c.dragBlock(drag)
        let frame = try XCTUnwrap(c.recordingDraft?.frame)
        XCTAssertEqual(frame.minX, item.frame.minX + 24 / z, accuracy: 0.001)
        XCTAssertEqual(frame.minY, item.frame.minY + 36 / z, accuracy: 0.001)
        XCTAssertEqual(try readDraft().placement, frame)
        XCTAssertTrue(c.blocks.isEmpty)
        XCTAssertTrue(c.voice.isCapturing(item.id))
        XCTAssertTrue(c.voice.finish())
        c.voice.cancelTask()
        XCTAssertEqual(c.status, .saved)
        XCTAssertNil(c.recordingDraft)
        let reopened = makeBoard(store.url)
        let saved = try XCTUnwrap(reopened.blocks.first)
        XCTAssertEqual(reopened.drawing.strokes.count, 1)
        XCTAssertTrue(BoardStore.hasPrefix(reopened.drawing.strokes, baseline))
        XCTAssertEqual(saved.id, take)
        XCTAssertEqual(saved.frame, frame)
        XCTAssertEqual(saved.recording?.clips.first?.audio, clip.audio)
        XCTAssertEqual(saved.recording?.take, take)
        XCTAssertEqual(saved.recording?.marks, [0])
        XCTAssertEqual(try store.load().blocks.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }
    #endif
}

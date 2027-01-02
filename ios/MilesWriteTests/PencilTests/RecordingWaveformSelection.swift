import AVFoundation
import PencilKit
import UIKit
import XCTest
@testable import MilesWrite

extension PencilTests {
    // Deterministic direct action input, not physical UIKit arbitration.
    @MainActor
    private final class WaveformSelectionTap: UITapGestureRecognizer {
        weak var surface: UIView?
        var center = CGPoint.zero
        override func location(in view: UIView?) -> CGPoint {
            surface?.convert(center, to: view) ?? .zero
        }
    }

    private func waveformSelectionClip(in folder: URL, name: String, seconds: Int) throws -> Recording.Clip {
        let url = folder.appending(path: name + ".m4a")
        do {
            let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64000]
            let writer = try AVAudioFile(forWriting: url, settings: settings)
            let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: writer.processingFormat, frameCapacity: 44100))
            pcm.frameLength = pcm.frameCapacity
            let samples = try XCTUnwrap(pcm.floatChannelData)[0]
            for index in 0..<Int(pcm.frameLength) { samples[index] = 0 }
            for _ in 0..<seconds { try writer.write(from: pcm) }
        }
        let reader = try AVAudioFile(forReading: url)
        return Recording.Clip(duration: Double(reader.length) / reader.processingFormat.sampleRate,
                              audio: try Data(contentsOf: url))
    }

    @MainActor
    private func tapRecording(_ item: BoardBlock, on board: CanvasController, x: CGFloat = 0.5, y: CGFloat = 0.5,
                              line: UInt = #line) {
        let local = CGPoint(x: (x - 0.5) * item.frame.width, y: (y - 0.5) * item.frame.height)
            .applying(CGAffineTransform(rotationAngle: item.rotation))
        let world = CGPoint(x: item.frame.midX + local.x, y: item.frame.midY + local.y)
        XCTAssertEqual(board.hit(world)?.id, item.id, line: line)
        let tap = WaveformSelectionTap()
        tap.surface = board.view
        let z = board.canvas.zoomScale
        tap.center = board.canvas.convert(CGPoint(x: (world.x + board.inkOrigin.x) * z,
                                                  y: (world.y + board.inkOrigin.y) * z), to: board.view)
        board.tap(tap)
    }

    @MainActor
    func testFirstWaveformTapOnlySelectsAndDoesNotTakeOverAnotherRecording() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let clipA = try waveformSelectionClip(in: folder, name: "A", seconds: 4)
        let clipB = try waveformSelectionClip(in: folder, name: "B", seconds: 6)
        XCTAssertGreaterThan(clipA.duration, 3)
        XCTAssertGreaterThan(clipB.duration, 5)
        XCTAssertNotEqual(clipA.audio, clipB.audio)
        let url = folder.appending(path: "Class.mwpk")
        let store = BoardStore(url: url)
        try store.save(Board(drawing: PKDrawing(strokes: [mark(CGPoint(x: 3900, y: 3800), PKInk(.pen, color: .blue))])),
                       sharePDF: false)
        let originalInk = try store.load().drawing
        let stroke = try XCTUnwrap(originalInk.strokes.first)
        let key = stroke.groupKey
        let a = BoardBlock(kind: .recording, title: "Lesson A",
                           frame: CGRect(x: 3720, y: 3950, width: 340, height: 126),
                           recording: Recording(clips: [clipA], ink: [key: 1.5]))
        let b = BoardBlock(kind: .recording, title: "Lesson B",
                           frame: CGRect(x: 4150, y: 3950, width: 340, height: 126), rotation: 0.15,
                           recording: Recording(clips: [clipB], ink: [key: 2.5]))
        try store.save(Board(drawing: originalInk, blocks: [a, b]), sharePDF: false)
        let board = makeBoard(url), voice = board.voice
        XCTAssertTrue(board.ready)
        defer { voice.close() }
        voice.followInk = false
        voice.skipSilence = false
        board.instrument = .move
        board.selected = nil
        let before = board.contentRevision

        // A separate question-to-audio choice must remain pending. A passive
        // selection of a card is not permission to choose or revoke playback.
        let target = Destination(point: .zero, block: nil, page: nil, bounds: stroke.renderBounds, reviewInk: true)
        let anchor = try XCTUnwrap(QuestionPlaybackAnchor(target: target, source: nil))
        let scope = QuestionPlaybackScope(book: UUID(), directory: folder, workspace: "synthetic",
                                          generation: 1, canvas: "fixture", editor: UUID())
        XCTAssertTrue(voice.reviewInk(at: anchor, scope: scope))
        let offer = try XCTUnwrap(voice.questionPlaybackOffer)
        XCTAssertEqual(Set(offer.options.map(\.id)), Set([a.id, b.id]))
        tapRecording(b, on: board)
        XCTAssertEqual(board.selected, b.id)
        XCTAssertEqual(voice.questionPlaybackOffer?.id, offer.id)
        XCTAssertNil(voice.itemID)
        XCTAssertFalse(voice.playing)
        XCTAssertEqual(voice.elapsed, 0)
        XCTAssertEqual(board.contentRevision, before)
        XCTAssertFalse(board.history.canUndo)
        XCTAssertEqual(board.objectDragTarget(at: b.focusCenter)?.id, b.id)

        // An intentional second waveform tap still starts review at the
        // tapped time and revokes the older unanswered question offer.
        tapRecording(b, on: board)
        XCTAssertNil(voice.questionPlaybackOffer)
        XCTAssertEqual(voice.itemID, b.id)
        XCTAssertTrue(voice.playing)
        XCTAssertEqual(voice.elapsed, clipB.duration / 2, accuracy: 0.01)
        XCTAssertTrue(voice.error.isEmpty)
        let originalTime = voice.elapsed

        // Selecting A while B plays must not close, seek, pause or replace B.
        tapRecording(a, on: board)
        XCTAssertEqual(board.selected, a.id)
        XCTAssertEqual(voice.itemID, b.id)
        XCTAssertEqual(voice.elapsed, originalTime, accuracy: 0.001)
        XCTAssertTrue(voice.playing)
        XCTAssertFalse(voice.expanded)
        XCTAssertEqual(board.contentRevision, before)

        tapRecording(a, on: board)
        XCTAssertEqual(voice.itemID, a.id)
        XCTAssertEqual(voice.elapsed, clipA.duration / 2, accuracy: 0.01)
        XCTAssertTrue(voice.playing)

        // Seeking within the card that is already actively playing remains
        // a playback action, even if its selection was cleared.
        board.selected = nil
        tapRecording(a, on: board, x: 0.25)
        XCTAssertEqual(voice.itemID, a.id)
        XCTAssertEqual(voice.elapsed, clipA.duration * ((0.25 - 0.04) / 0.92), accuracy: 0.01)
        XCTAssertTrue(voice.playing)

        // The explicit card header and play control work on an unselected card.
        board.selected = nil
        tapRecording(b, on: board, y: 0.15)
        XCTAssertEqual(board.selected, b.id)
        XCTAssertEqual(voice.itemID, b.id)
        XCTAssertTrue(voice.expanded)
        XCTAssertFalse(voice.playing)
        voice.expanded = false
        board.selected = nil
        tapRecording(a, on: board, y: 0.85)
        XCTAssertEqual(voice.itemID, a.id)
        XCTAssertTrue(voice.playing)

        // Writing tools retain their immediate waveform playback behavior.
        board.instrument = .pen
        tapRecording(b, on: board)
        XCTAssertEqual(board.instrument, .pen)
        XCTAssertNil(board.selected)
        XCTAssertEqual(voice.itemID, b.id)
        XCTAssertTrue(voice.playing)
        voice.close()

        // A locked audio card still supports playback but not object drag.
        var locked = b
        locked.recording?.locked = true
        board.change(b.id, to: locked)
        board.instrument = .move
        board.selected = nil
        tapRecording(locked, on: board)
        XCTAssertEqual(voice.itemID, locked.id)
        XCTAssertTrue(voice.playing)
        XCTAssertNil(board.objectDragTarget(at: locked.focusCenter))
        voice.close()
        XCTAssertEqual(board.blocks, [a, locked])
        XCTAssertTrue(BoardStore.hasPrefix(board.drawing.strokes, originalInk))
        board.save()
        XCTAssertEqual(board.status, .saved)
        let saved = try store.load()
        XCTAssertEqual(saved.blocks, [a, locked])
        XCTAssertEqual(saved.blocks.first?.recording?.clips.first?.audio, clipA.audio)
        XCTAssertEqual(saved.blocks.last?.recording?.clips.first?.audio, clipB.audio)
        XCTAssertTrue(BoardStore.hasPrefix(saved.drawing.strokes, originalInk))
    }

    #if DEBUG && targetEnvironment(simulator)
    @MainActor
    func testActiveCaptureCardStillUsesItsExplicitMarkCommand() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let clip = try waveformSelectionClip(in: folder, name: "Capture", seconds: 4)
        let store = BoardStore(url: folder.appending(path: "Class.mwpk"))
        try store.save(Board(), sharePDF: false)
        let board = makeBoard(store.url), voice = board.voice
        try voice.stageCaptureForTesting(bytes: clip.audio)
        let take = try XCTUnwrap(voice.activeTakeForControls)
        let draft = BoardBlock(id: take, kind: .recording, frame: CGRect(x: 3800, y: 3980, width: 320, height: 120))
        board.showRecordingDraft(draft)
        voice.savePlacement(draft)
        defer { voice.capturing = false; voice.close(); voice.cancelTask() }
        board.instrument = .move
        board.selected = nil
        XCTAssertTrue(voice.isCapturing(take))
        tapRecording(draft, on: board)
        XCTAssertNil(board.selected)
        XCTAssertTrue(voice.isCapturing(take))
        XCTAssertFalse(voice.playing)
        XCTAssertTrue(voice.marks.isEmpty)
        tapRecording(draft, on: board, x: 0.55, y: 0.85)
        XCTAssertEqual(voice.marks.count, 1)
        XCTAssertTrue(voice.isCapturing(take))
        XCTAssertTrue(voice.finish())
        voice.cancelTask()
        XCTAssertEqual(board.status, .saved)
        let saved = try XCTUnwrap(store.load().blocks.first)
        XCTAssertEqual(saved.id, take)
        XCTAssertEqual(saved.recording?.marks, [0])
        XCTAssertEqual(saved.recording?.clips.first?.audio, clip.audio)
    }
    #endif
}

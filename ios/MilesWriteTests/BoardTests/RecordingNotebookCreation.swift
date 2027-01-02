import AVFoundation
import PencilKit
import UIKit
import XCTest
@testable import MilesWrite

extension BoardTests {
    @MainActor
    func testNotebookCreationReportsOnlyTheActualAdmissionFailure() throws {
        var saves = 0
        func require(current: Bool = true, locked: Bool = false, capturing: Bool = false,
                     saved: Bool = true) throws {
            try NotebookCreationAdmission.require(current: current, workspaceLocked: locked, capturing: capturing) {
                saves += 1
                return saved
            }
        }
        XCTAssertThrowsError(try require(capturing: true)) { error in
            XCTAssertEqual(error as? NotebookCreationAdmission, .recordingActive)
            XCTAssertEqual(error.localizedDescription,
                String(localized: "请先在工具栏结束录音，再切换笔记。", table: "Recording", bundle: .main))
        }
        // Identity and authorization keep their existing precedence. A live
        // microphone in a different workspace is not a reason to bypass them.
        for (current, locked) in [(false, false), (true, true)] {
            XCTAssertThrowsError(try require(current: current, locked: locked, capturing: true)) {
                XCTAssertEqual(($0 as? CocoaError)?.code, .fileWriteUnknown)
            }
        }
        XCTAssertEqual(saves, 0)
        XCTAssertThrowsError(try require(saved: false)) {
            XCTAssertEqual(($0 as? CocoaError)?.code, .fileWriteUnknown)
        }
        XCTAssertEqual(saves, 1)
        try require()
        XCTAssertEqual(saves, 2)
    }

    #if DEBUG && targetEnvironment(simulator)
    @MainActor
    func testLiveTakeRejectsNewWhiteboardThenExplicitFinishAllowsOneCreation() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let shelf = root.appending(path: "Shelf", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: shelf, withIntermediateDirectories: false)
        let library = Library(root: shelf)
        let audio = root.appending(path: "synthetic-take.m4a")
        do {
            let writer = try AVAudioFile(forWriting: audio, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64000])
            let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: writer.processingFormat, frameCapacity: 44100))
            pcm.frameLength = pcm.frameCapacity
            let samples = try XCTUnwrap(pcm.floatChannelData)[0]
            for index in 0..<Int(pcm.frameLength) { samples[index] = 0 }
            for _ in 0..<4 { try writer.write(from: pcm) }
        }
        let bytes = try Data(contentsOf: audio)
        var original = Board.notebook()
        let points = (0..<6).map { i in
            PKStrokePoint(location: CGPoint(x: 120 + CGFloat(i) * 3, y: 120),
                          timeOffset: Double(i) / 60, size: CGSize(width: 4, height: 4),
                          opacity: 1, force: 1, azimuth: 0, altitude: 1)
        }
        original.drawing = PKDrawing(strokes: [PKStroke(ink: PKInk(.pen, color: .black),
            path: PKStrokePath(controlPoints: points, creationDate: Date()))])
        try library.create(original, title: "Synthetic lecture")
        let book = library.current, count = library.books.count
        let persistedInk = try book.store.load().drawing
        let board = CanvasController(store: book.store)
        board.view.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        board.view.layoutIfNeeded()
        if !board.ready { board.restore() }
        XCTAssertTrue(board.ready)
        let voice = board.voice
        try voice.stageCaptureForTesting(bytes: bytes)
        let take = try XCTUnwrap(voice.activeTakeForControls)
        let draft = BoardBlock(id: take, kind: .recording, frame: CGRect(x: 150, y: 280, width: 240, height: 90))
        board.showRecordingDraft(draft)
        voice.savePlacement(draft)
        defer { voice.capturing = false; voice.close(); voice.cancelTask() }
        let draftFolder = book.store.url.appendingPathExtension("voice")
        let draftFile = draftFolder.appending(path: "00000.m4a")
        let checkpointBefore = try Data(contentsOf: book.store.url)

        var saves = 0
        func createWhiteboard() throws {
            // Same creation admission as WritingDesk.create, with an actual
            // CanvasController checkpoint and real Library.create in isolation.
            try NotebookCreationAdmission.require(current: library.current.id == book.id,
                                                  workspaceLocked: !library.workspaceIsReadable,
                                                  capturing: voice.capturing) {
                saves += 1
                board.save()
                return board.status == .saved
            }
            try library.create(Board(), title: "New whiteboard")
        }
        XCTAssertThrowsError(try createWhiteboard()) {
            XCTAssertEqual($0 as? NotebookCreationAdmission, .recordingActive)
        }
        XCTAssertEqual(saves, 0)
        XCTAssertEqual(library.current.id, book.id)
        XCTAssertEqual(library.books.count, count)
        XCTAssertTrue(voice.isCapturing(take))
        XCTAssertEqual(voice.activeTakeForControls, take)
        XCTAssertEqual(try Data(contentsOf: draftFile), bytes)
        XCTAssertEqual(try Data(contentsOf: book.store.url), checkpointBefore)
        XCTAssertEqual(board.recordingDraft, draft)

        // The deliberately ended valid take archives via the actual recorder
        // transaction; only then is creating a separate whiteboard permitted.
        XCTAssertTrue(voice.finish())
        voice.cancelTask()
        XCTAssertFalse(voice.capturing)
        XCTAssertEqual(board.status, .saved)
        let archived = try book.store.load()
        XCTAssertEqual(archived.blocks.first(where: { $0.id == take })?.recording?.clips.first?.audio, bytes)
        XCTAssertTrue(BoardStore.hasPrefix(archived.drawing.strokes, persistedInk))
        let savedCheckpoint = try Data(contentsOf: book.store.url)
        try createWhiteboard()
        XCTAssertEqual(saves, 1)
        XCTAssertEqual(library.books.count, count + 1)
        XCTAssertNotEqual(library.current.id, book.id)
        XCTAssertNil(try library.current.store.load().pages)
        XCTAssertEqual(try Data(contentsOf: book.store.url), savedCheckpoint)
        XCTAssertEqual(try book.store.load().blocks.first(where: { $0.id == take })?.recording?.clips.first?.audio, bytes)
    }
    #endif
}

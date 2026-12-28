import AVFoundation
import PencilKit
import UIKit
import XCTest
@testable import MilesWrite

extension BoardTests {
    @MainActor
    func testAccessibleRecordingCommandsBindToTheTakeAndAdvertisedAction() {
        let one = "synthetic-take-one", two = "synthetic-take-two"
        for action: RecordingSession.ActiveCommand in [.pause, .resume, .mark, .finish] {
            XCTAssertFalse(RecordingSession.accepts(action, for: one, active: nil, paused: false))
            XCTAssertFalse(RecordingSession.accepts(action, for: one, active: two, paused: true))
        }
        XCTAssertTrue(RecordingSession.accepts(.mark, for: one, active: one, paused: true))
        XCTAssertTrue(RecordingSession.accepts(.finish, for: one, active: one, paused: false))
        XCTAssertTrue(RecordingSession.accepts(.pause, for: one, active: one, paused: false))
        XCTAssertFalse(RecordingSession.accepts(.pause, for: one, active: one, paused: true))
        XCTAssertTrue(RecordingSession.accepts(.resume, for: one, active: one, paused: true))
        XCTAssertFalse(RecordingSession.accepts(.resume, for: one, active: one, paused: false))
    }

    @MainActor
    func testCapacityDepartureKeepsAnUnadmittedRecordingDraftUntilOneObjectIsRemoved() async throws {
        let fm = FileManager.default
        let root = store.url.deletingLastPathComponent()
        try fm.createDirectory(at: root, withIntermediateDirectories: true)

        func notebook(_ name: String) -> Notebook {
            let id = UUID()
            return Notebook(id: id, name: name, filename: id.uuidString + ".mwpk", directory: root)
        }

        func generatedClip(_ name: String, frames: AVAudioFrameCount) throws -> Recording.Clip {
            let url = root.appending(path: name + ".m4a")
            do {
                let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64000]
                let writer = try AVAudioFile(forWriting: url, settings: settings)
                let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: writer.processingFormat, frameCapacity: frames))
                pcm.frameLength = frames
                let samples = try XCTUnwrap(pcm.floatChannelData)[0]
                for i in 0..<Int(frames) { samples[i] = 0.1 * sin(Float(i) * 0.0627) }
                try writer.write(from: pcm)
            }
            let reader = try AVAudioFile(forReading: url)
            let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: reader.processingFormat, frameCapacity: 128))
            try reader.read(into: pcm, frameCount: pcm.frameCapacity)
            XCTAssertGreaterThan(pcm.frameLength, 0)
            return Recording.Clip(duration: Double(reader.length) / reader.processingFormat.sampleRate,
                                  audio: try Data(contentsOf: url))
        }

        let a = notebook("Synthetic A"), b = notebook("Synthetic B")
        let primary = a.store, other = b.store
        XCTAssertEqual(primary.blockLimit, 10_000)
        XCTAssertFalse(primary.practiceLayout)
        let originalClip = try generatedClip("fixture-existing", frames: 22050)
        let draftClip = try generatedClip("fixture-new", frames: 33075)
        XCTAssertNotEqual(originalClip.audio, draftClip.audio)
        let originalDrawing = sample()
        let originalStroke = try XCTUnwrap(originalDrawing.strokes.first).groupKey
        let originalAudio = Recording(clips: [originalClip], marks: [originalClip.duration / 3],
                                      ink: [originalStroke: originalClip.duration / 4])
        let existing = BoardBlock(kind: .recording, frame: CGRect(x: 4040, y: 3990, width: 260, height: 92),
                                  recording: originalAudio)
        let filler = (0..<(primary.blockLimit - 1)).map { i in
            BoardBlock(kind: .text, frame: CGRect(x: CGFloat(8000 + (i % 100) * 110),
                                                  y: CGFloat(8000 + (i / 100) * 70), width: 80, height: 40),
                       text: "Fixture \(i)")
        }
        let discarded = try XCTUnwrap(filler.last)
        let otherBlock = BoardBlock(kind: .text, text: "Independent note")
        let center = CGPoint(x: 4096, y: 4096)
        try primary.save(Board(drawing: originalDrawing, center: center, blocks: [existing] + filler),
                         sharePDF: false)
        try other.save(Board(blocks: [otherBlock]), sharePDF: false)
        let full = try primary.journalFiles(), otherBefore = try other.journalFiles()
        let fullIDs = [existing.id] + filler.map(\.id)

        func openReady() async throws -> CanvasController {
            let editor = CanvasController(store: primary)
            editor.view.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
            editor.view.setNeedsLayout()
            editor.view.layoutIfNeeded()
            if !editor.ready && !editor.openingReadOnly { editor.restore() }
            try await editor.waitForOpeningEnd(within: .seconds(8))
            return try XCTUnwrap(editor.ready && !editor.openingReadOnly ? editor : nil, "Complete note never opened")
        }

        let editor = try await openReady()
        let take = UUID().uuidString
        let folder = primary.url.appendingPathExtension("voice")
        let manifestURL = folder.appending(path: "draft.plist")
        let clipURL = folder.appending(path: "00000.m4a")
        let manifest = try PropertyListEncoder().encode(RecordingSession.Draft(
            id: take, append: nil, point: center, ink: [:], marks: [draftClip.duration / 3],
            peaks: [24], placement: nil, angle: nil))
        func writeSameDraft() throws {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try manifest.write(to: manifestURL)
            try draftClip.audio.write(to: clipURL)
        }

        func owner(book: UUID? = nil, directory: URL? = nil, workspace: String = "fixture-local",
                   generation: UInt64 = 1, canvas: String = "fixture-a", takeID: String? = nil) -> RecordingNotebookLeaveIntent {
            .init(book: book ?? a.id, directory: directory ?? root, workspace: workspace,
                  generation: generation, canvas: canvas, take: takeID ?? take)
        }
        let intent = owner()
        let appendTarget = editor.blocks.contains { $0.id == existing.id && $0.recording == originalAudio }
        XCTAssertTrue(appendTarget)
        XCTAssertEqual(editor.allBlocks.count, primary.blockLimit)
        XCTAssertEqual(intent.decision(current: owner(), count: editor.allBlocks.count, limit: primary.blockLimit,
                                       hasVisibleAppendTarget: false), .capacity)
        XCTAssertEqual(intent.decision(current: owner(), count: editor.allBlocks.count, limit: primary.blockLimit,
                                       hasVisibleAppendTarget: appendTarget), .proceed)
        let changes: [RecordingNotebookLeaveIntent?] = [nil, owner(book: b.id), owner(directory: root.appending(path: "elsewhere")),
            owner(workspace: "other"), owner(generation: 2), owner(canvas: "replacement"), owner(takeID: "later-take")]
        for changed in changes {
            XCTAssertEqual(intent.decision(current: changed, count: editor.allBlocks.count, limit: primary.blockLimit,
                                           hasVisibleAppendTarget: true), .stale)
        }

        try writeSameDraft()
        XCTAssertEqual(try AudioCapture.clips(in: folder), [draftClip])
        editor.voice.recover()
        editor.voice.cancelTask()
        XCTAssertNil(editor.voice.activeTakeForControls)
        XCTAssertTrue(editor.voice.error.hasSuffix(RecordingError("画板已超出存储上限").localizedDescription))
        XCTAssertEqual(editor.status, .saved)
        XCTAssertEqual(try primary.journalFiles(), full)
        let refused = try primary.load()
        XCTAssertTrue(editor.allBlocks.map(\.id) == fullIDs && refused.blocks.map(\.id) == fullIDs)
        XCTAssertEqual(refused.blocks.first?.recording, originalAudio)
        XCTAssertEqual(refused.drawing.strokes.map(\.groupKey), [originalStroke])
        XCTAssertEqual(try Data(contentsOf: manifestURL), manifest)
        XCTAssertEqual(try Data(contentsOf: clipURL), draftClip.audio)
        XCTAssertEqual(try other.journalFiles(), otherBefore)

        editor.change(discarded.id, to: nil)
        editor.save()
        XCTAssertEqual(editor.status, .saved)
        XCTAssertNotEqual(try primary.journalFiles(), full)
        editor.showRecordingDraft(BoardBlock(id: take, kind: .recording, frame: CGRect(x: 4050, y: 4120, width: 260, height: 92)))
        XCTAssertEqual(editor.recordingDraft?.id, take)
        XCTAssertFalse(editor.allBlocks.contains { $0.id == take })
        XCTAssertEqual(editor.allBlocks.count, primary.blockLimit - 1)
        XCTAssertEqual(intent.decision(current: owner(), count: editor.allBlocks.count, limit: primary.blockLimit,
                                       hasVisibleAppendTarget: false), .proceed)
        editor.showRecordingDraft(nil)

        // Recovering disk data does not simulate an active mic take or the Stop button.
        editor.voice.recover()
        editor.voice.cancelTask()
        XCTAssertNil(editor.voice.activeTakeForControls)
        XCTAssertEqual(editor.status, .saved)
        XCTAssertFalse(fm.fileExists(atPath: folder.path))
        let cold = try await openReady()
        let recovered = try XCTUnwrap(cold.allBlocks.first { $0.id == take }?.recording)
        let expectedIDs = Array(fullIDs.dropLast()) + [take]
        XCTAssertTrue(cold.allBlocks.map(\.id) == expectedIDs)
        XCTAssertEqual(recovered.take, take)
        XCTAssertEqual(recovered.clips, [draftClip])
        XCTAssertEqual(recovered.marks, [draftClip.duration / 3])
        XCTAssertEqual(cold.allBlocks.first { $0.id == existing.id }?.recording, originalAudio)
        XCTAssertEqual(cold.drawing.strokes.map(\.groupKey), [originalStroke])

        // The same completed audio can be left behind before cleanup.
        let recoveredFiles = try primary.journalFiles()
        try writeSameDraft()
        cold.voice.recover()
        cold.voice.cancelTask()
        XCTAssertFalse(fm.fileExists(atPath: folder.path))
        XCTAssertEqual(try primary.journalFiles(), recoveredFiles)
        let saved = try primary.load()
        XCTAssertTrue(saved.blocks.map(\.id) == expectedIDs)
        XCTAssertEqual(saved.blocks.first { $0.id == take }?.recording, recovered)
        XCTAssertEqual(saved.blocks.first { $0.id == existing.id }?.recording, originalAudio)
        XCTAssertEqual(saved.drawing.strokes.map(\.groupKey), [originalStroke])
        XCTAssertEqual(try other.journalFiles(), otherBefore)
        XCTAssertEqual(try other.load().blocks, [otherBlock])
        XCTAssertFalse(fm.fileExists(atPath: other.url.appendingPathExtension("voice").path))
    }
}

extension BoardTests {
    func testRecordingSearchPeekOnlyLocatesExistingVisibleSourceInCurrentBook() {
        let box = CGRect(x: 1, y: 4, width: 40, height: 20)
        let item = BoardBlock(kind: .text, frame: box, text: "Sample")
        let plain = Destination(point: .zero, block: item.id, page: nil, bounds: box)
        XCTAssertEqual(LiveRecordingSearchRoute.resolve(plain, block: item, focused: false),
                       .point(CGPoint(x: box.midX, y: box.midY), box))
        XCTAssertEqual(LiveRecordingSearchRoute.resolve(plain, block: nil, focused: false), .missing)
        XCTAssertEqual(LiveRecordingSearchRoute.resolve(plain, block: item, focused: true), .needsFullNavigation)
        let playback = Destination(point: .zero, block: item.id, page: nil, reviewInk: true)
        XCTAssertEqual(LiveRecordingSearchRoute.resolve(playback, block: item, focused: false), .needsFullNavigation)
        let page = Destination(point: .zero, block: item.id, page: 1)
        XCTAssertEqual(LiveRecordingSearchRoute.resolve(page, block: item, focused: false), .needsFullNavigation)
        XCTAssertFalse(LiveRecordingSearchRoute.targetStillExists(plain, block: nil))
        XCTAssertFalse(LiveRecordingSearchRoute.targetStillExists(page, block: item))
        let missingAudio = Destination(point: .zero, block: item.id, page: nil,
                                      recording: RecordingLocation(time: 12, summary: false))
        XCTAssertFalse(LiveRecordingSearchRoute.targetStillExists(missingAudio, block: item))
        XCTAssertTrue(LiveRecordingSearchRoute.targetStillExists(plain, block: item))
    }

    func testShelfAndNotebookDepartureRequireTheConfirmedActiveTake() {
        let permits = RecordingNotebookLeaveIntent.permitsSave
        XCTAssertTrue(permits(false, nil, nil))
        XCTAssertFalse(permits(true, nil, nil))
        XCTAssertFalse(permits(true, "first", nil))
        XCTAssertFalse(permits(false, nil, "first"))
        XCTAssertFalse(permits(true, "second", "first"))
        XCTAssertTrue(permits(true, "first", "first"))
    }

    func testEndingRecordingForNavigationNeverAppliesAnOldTakeOrAccountDecision() {
        let book = UUID(), source = NotebookBackupTicket(book: book, workspace: "example", generation: 5)
        let request = LiveRecordingNavigation(source: source, take: "one", action: .open({}))
        XCTAssertTrue(request.matches(book: book, workspace: "example", generation: 5, take: "one"))
        XCTAssertFalse(request.matches(book: book, workspace: "example", generation: 5, take: "two"))
        XCTAssertFalse(request.matches(book: book, workspace: "example", generation: 6, take: "one"))
        XCTAssertFalse(request.matches(book: UUID(), workspace: "example", generation: 5, take: "one"))
        XCTAssertFalse(request.matches(book: book, workspace: "other", generation: 5, take: "one"))
        XCTAssertFalse(request.matches(book: book, workspace: "example", generation: 5, take: nil))
    }
}

extension BoardTests {
    @MainActor
    func testQuestionPlaybackUsesOnlyExactChosenRecordingAndPreservesCopiesAfterReopen() async throws {
        let folder = store.url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let audio = folder.appending(path: "question-fixture.m4a")
        do {
            let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64000]
            let writer = try AVAudioFile(forWriting: audio, settings: settings)
            let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: writer.processingFormat, frameCapacity: 44100))
            pcm.frameLength = pcm.frameCapacity
            let samples = try XCTUnwrap(pcm.floatChannelData)[0]
            for index in 0..<Int(pcm.frameLength) { samples[index] = 0 }
            for _ in 0..<8 { try writer.write(from: pcm) }
        }
        let reader = try AVAudioFile(forReading: audio)
        let clip = Recording.Clip(duration: Double(reader.length) / reader.processingFormat.sampleRate,
                                  audio: try Data(contentsOf: audio))
        XCTAssertGreaterThan(clip.duration, 6.0)
        try store.save(Board(drawing: sample()), sharePDF: false)
        let originalInk = try store.load().drawing
        let stroke = try XCTUnwrap(originalInk.strokes.first)
        let key = stroke.groupKey
        let original = BoardBlock(kind: .recording, title: "Same synthetic title",
                                  frame: CGRect(x: 200, y: 300, width: 260, height: 100),
                                  recording: Recording(clips: [clip], marks: [1, 5], ink: [key: 4.25]))
        try store.save(Board(drawing: originalInk, blocks: [original]), sharePDF: false)
        let opening = openBoard(), voice = opening.voice
        if !opening.ready { opening.restore() }
        XCTAssertTrue(opening.ready)
        defer { voice.capturing = false; voice.close() }
        let target = Destination(point: .zero, block: nil, page: nil, bounds: stroke.renderBounds, reviewInk: true)
        let anchor = try XCTUnwrap(QuestionPlaybackAnchor(target: target, source: nil))
        let currentNotebook = shelfBook()
        let owner = QuestionPlaybackScope(book: currentNotebook.id, directory: folder, workspace: "synthetic",
                                          generation: 3, canvas: "private-fixture", editor: UUID())
        let source = try XCTUnwrap(QuestionPlaybackLiveSource.capture(target, board: opening))
        let beforeWrite = try store.journalFiles()
        let unrelated = BoardBlock(kind: .text, text: "Unrelated synthetic save")
        opening.change(unrelated.id, to: unrelated)
        opening.save()
        XCTAssertNotEqual(try store.journalFiles(), beforeWrite)
        let witness = QuestionPlaybackDestination(scope: owner, target: .init(target, in: currentNotebook),
                                                   files: beforeWrite, liveSource: source)
        XCTAssertTrue(witness.stillAddresses(target, notebook: currentNotebook, board: opening))
        XCTAssertFalse(witness.stillAddresses(target, notebook: shelfBook(), board: opening))
        var otherBounds = target
        otherBounds.bounds = stroke.renderBounds.offsetBy(dx: 1, dy: 1)
        XCTAssertFalse(witness.stillAddresses(otherBounds, notebook: currentNotebook, board: opening))
        opening.change(unrelated.id, to: nil)
        XCTAssertTrue(voice.reviewInk(at: anchor, scope: owner))
        XCTAssertNil(voice.questionPlaybackOffer, "One eligible result needs no choice.")
        XCTAssertEqual(voice.itemID, original.id)
        XCTAssertEqual(voice.elapsed, 1.25, accuracy: 0.001)
        XCTAssertTrue(voice.playing)
        XCTAssertTrue(voice.error.isEmpty)
        voice.close()

        var copy = original
        copy.id = UUID().uuidString
        copy.frame = original.frame.offsetBy(dx: 20, dy: 116)
        let outside = try await VoiceFiles.slice(original, from: 0, to: 2)
        let excerpt = try await VoiceFiles.slice(original, from: 3, to: 6)
        opening.change(outside.id, to: outside)
        XCTAssertTrue(voice.reviewInk(at: anchor, scope: owner))
        XCTAssertNil(voice.questionPlaybackOffer, "A crop without this stroke does not add a candidate.")
        XCTAssertEqual(voice.itemID, original.id)
        voice.close()
        opening.change(copy.id, to: copy)
        opening.change(excerpt.id, to: excerpt)

        func option(_ id: String, in offer: QuestionPlaybackOffer) throws -> QuestionPlaybackOffer.Candidate {
            try XCTUnwrap(offer.options.first(where: { $0.id == id }))
        }
        func offer() throws -> QuestionPlaybackOffer {
            XCTAssertTrue(voice.reviewInk(at: anchor, scope: owner))
            XCTAssertNil(voice.itemID, "Multiple results must not open another player.")
            XCTAssertFalse(voice.playing)
            let offer = try XCTUnwrap(voice.questionPlaybackOffer)
            XCTAssertEqual(Set(offer.options.map(\.id)), Set([original.id, copy.id, excerpt.id]))
            XCTAssertEqual(try option(original.id, in: offer).anchorTime, 4.25)
            XCTAssertEqual(try option(copy.id, in: offer).anchorTime, 4.25)
            XCTAssertEqual(try option(excerpt.id, in: offer).anchorTime, 1.25)
            XCTAssertNotEqual(try option(original.id, in: offer).ordinal, try option(copy.id, in: offer).ordinal)
            return offer
        }
        func attempt(_ id: String, in offer: QuestionPlaybackOffer, scope: QuestionPlaybackScope? = nil) throws -> Bool {
            try voice.chooseQuestionPlayback(nonce: offer.id, option: option(id, in: offer), scope: scope ?? owner)
        }
        let cancelled = try offer()
        voice.cancelQuestionPlayback(nonce: cancelled.id)
        XCTAssertFalse(try attempt(original.id, in: cancelled))
        let expired = try offer(), latest = try offer()
        XCTAssertFalse(try attempt(original.id, in: expired))
        XCTAssertEqual(voice.questionPlaybackOffer?.id, latest.id)
        let other = QuestionPlaybackScope(book: UUID(), directory: folder, workspace: "other",
                                          generation: 4, canvas: "other", editor: UUID())
        XCTAssertFalse(try attempt(original.id, in: latest, scope: other))
        let revoked = try offer()
        let replacedOwner = QuestionPlaybackScope(book: owner.book, directory: owner.directory, workspace: owner.workspace,
                                                  generation: owner.generation + 1, canvas: owner.canvas, editor: owner.editor)
        XCTAssertFalse(try attempt(original.id, in: revoked, scope: replacedOwner))

        let startedRecording = try offer()
        voice.capturing = true
        XCTAssertFalse(try attempt(original.id, in: startedRecording))
        voice.capturing = false
        let removed = try offer()
        opening.change(copy.id, to: nil)
        XCTAssertFalse(try attempt(copy.id, in: removed))
        opening.change(copy.id, to: copy)
        let retimed = try offer()
        var changed = copy
        changed.recording?.ink[key] = 4.75
        opening.change(copy.id, to: changed)
        XCTAssertFalse(try attempt(copy.id, in: retimed))
        XCTAssertNil(voice.itemID)
        opening.change(copy.id, to: copy)
        let chosen = try offer()
        XCTAssertTrue(try attempt(excerpt.id, in: chosen))
        XCTAssertEqual(voice.itemID, excerpt.id)
        XCTAssertEqual(voice.elapsed, 0, accuracy: 0.001)
        XCTAssertTrue(voice.playing)
        XCTAssertTrue(voice.error.isEmpty)
        voice.close()

        opening.save()
        XCTAssertEqual(opening.status, .saved)
        let archived = try store.load()
        XCTAssertEqual(archived.drawing.strokes.map(\.groupKey), [key])
        let originals: [BoardBlock] = [original, outside, copy, excerpt]
        XCTAssertEqual(Set(archived.blocks.map { $0.id }), Set(originals.map { $0.id }))
        for item in originals {
            let expected = try XCTUnwrap(item.recording)
            let saved = try XCTUnwrap(archived.blocks.first(where: { $0.id == item.id })?.recording)
            XCTAssertEqual(saved, expected)
            XCTAssertEqual(saved.clips.map { $0.audio }, expected.clips.map { $0.audio })
        }
        let reopened = openBoard()
        if !reopened.ready { reopened.restore() }
        XCTAssertTrue(reopened.voice.reviewInk(at: anchor, scope: owner))
        let cold = try XCTUnwrap(reopened.voice.questionPlaybackOffer)
        XCTAssertEqual(cold.options, chosen.options)
        XCTAssertTrue(reopened.voice.chooseQuestionPlayback(nonce: cold.id, option: try option(copy.id, in: cold), scope: owner))
        XCTAssertEqual(reopened.voice.itemID, copy.id)
        XCTAssertEqual(reopened.voice.elapsed, 1.25, accuracy: 0.001)
        XCTAssertTrue(reopened.voice.playing)
        XCTAssertTrue(reopened.voice.error.isEmpty)
        reopened.voice.close()

        let box = CGRect(x: 0, y: 0, width: 200, height: 300)
        func pdf(_ filled: Bool) -> Data {
            UIGraphicsPDFRenderer(bounds: box).pdfData { context in
                for _ in 0..<2 {
                    context.beginPage()
                    if filled { context.cgContext.fill(CGRect(x: 4, y: 4, width: 20, height: 20)) }
                }
            }
        }
        var document = BoardBlock(kind: .pdf, frame: box.offsetBy(dx: 400, dy: 500), data: pdf(false),
                                  pdfSizes: [box.size, box.size])
        document.page = 0
        let pageTarget = Destination(point: .zero, block: document.id, page: 0,
                                     bounds: CGRect(x: 25, y: 35, width: 40, height: 20),
                                     pageCoordinates: true, reviewInk: true)
        let documentAnchor = try XCTUnwrap(QuestionPlaybackAnchor(target: pageTarget, source: document))
        XCTAssertTrue(documentAnchor.stillMatches(in: [document]))
        document.page = 1
        XCTAssertFalse(documentAnchor.stillMatches(in: [document]))
        document.page = 0
        document.data = pdf(true)
        XCTAssertFalse(documentAnchor.stillMatches(in: [document]))
        XCTAssertFalse(documentAnchor.stillMatches(in: []))
    }
}

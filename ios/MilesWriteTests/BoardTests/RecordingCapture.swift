import AVFoundation
import Combine
import Observation
import os
import XCTest
import PencilKit
import UIKit
@testable import MilesWrite

extension BoardTests {
    func testInstalledSpeechPackChecksAllBytesAndRechecksTheNamedFile() throws {
        let fm = FileManager.default, root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let pack = root.appending(path: XASRModelFile.directory)
        try fm.createDirectory(at: pack, withIntermediateDirectories: true)
        let asset = XASRModelFile(name: "encoder.int8.onnx", support: root)
        let target = pack.appending(path: asset.name)
        // Independent, precomputed SHA-256 for repeated 0xad at a buffer boundary.
        let cases = [(262_143, "b35b23d1e87799e2565f27ba40f60cc3558aea55343823ae5c11214c39d146e6"),
                     (262_144, "53a503d93dcde338b2aa4bdac848b04e7a04b7d7c2c24f891ac637fbd5529236"),
                     (262_145, "4a14bec2b97cf038d521950d3f1701997555d5f291602ae733f1f6c228015a16")]
        for (size, digest) in cases {
            let data = Data(repeating: 0xad, count: size)
            try data.write(to: target, options: .atomic)
            let version = try XCTUnwrap(asset.verified(bytes: size, digest: digest))
            XCTAssertTrue(asset.stillNames(version))
            XCTAssertNil(try asset.verified(bytes: size + 1, digest: digest))
            try data.write(to: target, options: .atomic)
            XCTAssertFalse(asset.stillNames(version)) // Same contents, new inode.
            var damaged = data
            damaged[size - 1] ^= 1
            try damaged.write(to: target)
            XCTAssertNil(try asset.verified(bytes: size, digest: digest))
        }
        let (size, digest) = cases[0]
        let other = root.appending(path: "other.onnx")
        try Data(repeating: 0xad, count: size).write(to: other)
        try fm.removeItem(at: target)
        try fm.createSymbolicLink(at: target, withDestinationURL: other)
        XCTAssertNil(try asset.verified(bytes: size, digest: digest))
        try fm.removeItem(at: target)
        try fm.moveItem(at: other, to: target)
        let moved = root.appending(path: "moved-pack")
        try fm.moveItem(at: pack, to: moved)
        try fm.createSymbolicLink(at: pack, withDestinationURL: moved)
        XCTAssertNil(try asset.verified(bytes: size, digest: digest))
    }

    func testSilenceScanKeepsFirstAudiblePeakAtEveryBlockBoundary() {
        func scalar(_ peaks: [UInt8], _ start: Int) -> Int {
            var index = start
            while index < peaks.count && peaks[index] < 13 { index += 1 }
            return index
        }
        // Changes the alignment of the first full block as well as the size of its tail.
        for count in [0, 1, 15, 16, 17, 31, 32, 33, 48, 65] {
            var peaks = [UInt8](repeating: 12, count: count)
            for position in 0...count {
                // The end sentinel leaves the entire recording silent.
                if position < count { peaks[position] = position.isMultiple(of: 2) ? 13 : 255 }
                for start in 0...(count + 1) {
                    XCTAssertEqual(Recording.firstAudiblePeak(in: peaks, from: start), scalar(peaks, start),
                                   "count=\(count), position=\(position), start=\(start)")
                }
                if position < count { peaks[position] = 12 }
            }
        }
        var peaks = [UInt8](repeating: 0, count: 1_000_000)
        peaks[peaks.count - 1] = 13
        XCTAssertEqual(Recording.firstAudiblePeak(in: peaks, from: 3), 999_999)
        peaks[32] = 13
        XCTAssertEqual(Recording.firstAudiblePeak(in: peaks, from: 3), 32)
    }

    func testOldRecordingCallbacksCannotFinishAReplacementOrReviveAfterCancellation() {
        var slot = RecordingWorkSlot()
        let original = slot.begin()
        let replacement = slot.begin()
        XCTAssertFalse(slot.owns(original))
        XCTAssertFalse(slot.finish(original))
        XCTAssertTrue(slot.owns(replacement))
        slot.invalidate()
        XCTAssertFalse(slot.finish(replacement))
        let completed = slot.begin()
        XCTAssertTrue(slot.finish(completed))
        XCTAssertFalse(slot.owns(completed))
    }

    func testRecordingConverterScratchKeepsOnlyExactCapacityAndNeverSharesSpeechSamples() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1))
        let scratch = RecordingOutputScratch(format: format)
        let first = try XCTUnwrap(scratch.prepare(capacity: 1664))
        first.frameLength = 2
        let firstSamples = try XCTUnwrap(first.floatChannelData)[0]
        firstSamples[0] = 0.25; firstSamples[1] = -0.5
        let spoken = Array(UnsafeBufferPointer(start: firstSamples, count: Int(first.frameLength)))

        let next = try XCTUnwrap(scratch.prepare(capacity: 1664))
        XCTAssertTrue(first === next)
        XCTAssertEqual(next.frameLength, 0)
        next.frameLength = 1
        let nextSamples = try XCTUnwrap(next.floatChannelData)[0]
        nextSamples[0] = 0.75
        XCTAssertEqual(spoken, [0.25, -0.5])

        let small = try XCTUnwrap(scratch.prepare(capacity: 512))
        XCTAssertFalse(small === next)
        XCTAssertEqual(small.frameCapacity, 512)
        let overLimit = RecordingOutputScratch.retainedFrameLimit + 1
        let large = try XCTUnwrap(scratch.prepare(capacity: overLimit))
        let anotherLarge = try XCTUnwrap(scratch.prepare(capacity: overLimit))
        XCTAssertFalse(large === anotherLarge)
        XCTAssertEqual(large.frameCapacity, overLimit)
        XCTAssertTrue(try XCTUnwrap(scratch.prepare(capacity: 512)) === small)
        scratch.reset()
        XCTAssertFalse(try XCTUnwrap(scratch.prepare(capacity: 512)) === small)
    }

    func testCaptureLimitIsAppliedBeforeWritingTheLastBuffer() {
        let old = 82800.03
        let frames = AudioCapture.frameBudget(existing: old)
        XCTAssertLessThanOrEqual(old + Double(frames) / AudioCapture.rate, 86400)
        XCTAssertGreaterThan(old + Double(frames + 1) / AudioCapture.rate, 86400)
        XCTAssertEqual(AudioCapture.frameBudget(existing: 86400), 0)
        XCTAssertEqual(AudioCapture.frameBudget(existing: 0), 43200 * 16000)
    }

    @MainActor
    func testRecordingArchiveIsPortableAndCloudSafe() throws {
        let audio = Data([0, 0, 0, 24]) + Data("ftypM4A ".utf8) + Data(repeating: 0x10, count: 32000)
        var note = Recording()
        note.clips = [.init(duration: 12, audio: audio)]
        note.marks = [2.5]
        note.ink = ["a": 3]
        note.transcript = [.init(time: 2, text: "original", edited: "corrected")]
        let scene = Board(blocks: [BoardBlock(kind: .recording, recording: note)])
        try store.save(scene)
        XCTAssertEqual(try store.load().blocks.first?.recording, note)
        let local = try Data(contentsOf: store.url)
        XCTAssertNil(local.range(of: audio))
        XCTAssertThrowsError(try BoardStore.decode(local))
        let portable = try BoardStore.encode(scene)
        XCTAssertEqual(try BoardStore.decode(portable).blocks.first?.recording?.clips.first?.audio, audio)
        XCTAssertThrowsError(try WebBoard.export(scene, visible: .zero))
        XCTAssertTrue(try BoardSearchIndex.entries(scene).contains { $0.localRecording == true && $0.text == "corrected" })
        note.marks = [13]
        XCTAssertFalse(note.valid)
    }

    func testSavingRepairsCorruptRecordingBlobWithSameSize() throws {
        let valid = Data([0, 0, 0, 24]) + Data("ftypM4A ".utf8) + Data(repeating: 123, count: 2_048)
        let clip = Recording.Clip(duration: 2, audio: valid)
        let scene = Board(blocks: [.init(kind: .recording, recording: Recording(clips: [clip]))])
        try store.save(scene)
        let blob = store.url.appendingPathExtension("audio").appending(path: clip.digest + ".m4a")
        try Data(repeating: 9, count: valid.count).write(to: blob, options: .atomic)
        XCTAssertThrowsError(try store.load())
        try store.save(scene)
        XCTAssertEqual(try Data(contentsOf: blob), valid)
        XCTAssertEqual(try store.load().blocks.first?.recording?.clips.first?.audio, valid)
    }

    @MainActor
    func testRecordingClockRetainsExactSamplesWithoutNotifyingUnrelatedReaders() {
        let clock = RecordingClock()
        let displayed = OSAllocatedUnfairLock(initialState: 0)
        let precise = OSAllocatedUnfairLock(initialState: 0)
        withObservationTracking { _ = clock.displayed } onChange: { displayed.withLock { $0 += 1 } }
        withObservationTracking { _ = clock.precise } onChange: { precise.withLock { $0 += 1 } }

        clock.update(0.125, capturing: true)
        XCTAssertEqual(clock.precise, 0.125)
        XCTAssertEqual(clock.displayed, 0.125)
        XCTAssertEqual(displayed.withLock { $0 }, 0)
        clock.update(0.201, capturing: true)
        XCTAssertEqual(displayed.withLock { $0 }, 1)
        XCTAssertEqual(precise.withLock { $0 }, 0)

        withObservationTracking { _ = clock.displayed } onChange: { displayed.withLock { $0 += 1 } }
        clock.update(0.205, capturing: false)
        XCTAssertEqual(displayed.withLock { $0 }, 2)
        XCTAssertEqual(clock.displayed, 0.205)
    }

    @MainActor
    func testSeekingOnlyNotifiesTheSelectedCardsClockReaders() {
        let voice = RecordingSession()
        var audio = Recording()
        audio.clips = [.init(duration: 10, audio: Data())]
        let card = BoardBlock(kind: .recording, recording: audio)
        let other = BoardBlock(kind: .recording, recording: audio)
        voice.open(card)
        let active = OSAllocatedUnfairLock(initialState: 0)
        let idle = OSAllocatedUnfairLock(initialState: 0)
        withObservationTracking {
            _ = voice.itemID == card.id ? voice.displayElapsed : 0
        } onChange: { active.withLock { $0 += 1 } }
        withObservationTracking {
            _ = voice.itemID == other.id ? voice.displayElapsed : 0
        } onChange: { idle.withLock { $0 += 1 } }
        var broadcasts = 0
        let token = voice.objectWillChange.sink { _ in broadcasts += 1 }
        defer { token.cancel() }

        voice.open(card, at: 0.125)
        XCTAssertEqual(voice.elapsed, 0.125)
        XCTAssertEqual(voice.displayElapsed, 0.125)
        XCTAssertEqual(active.withLock { $0 }, 1)
        XCTAssertEqual(idle.withLock { $0 }, 0)
        XCTAssertEqual(broadcasts, 0)
    }

    @MainActor
    func testRecordingReviewPreservesPositionAndBlocksSwitchWhileTranscribing() {
        let voice = RecordingSession()
        var audio = Recording()
        audio.clips = [.init(duration: 10, audio: Data())]
        let first = BoardBlock(kind: .recording, recording: audio)
        let other = BoardBlock(kind: .recording, recording: audio)
        voice.open(first, at: 4.25)
        voice.busy = "transcribing"
        XCTAssertTrue(voice.selectForReview(first))
        XCTAssertFalse(voice.selectForReview(other))
        XCTAssertEqual(voice.itemID, first.id)
        XCTAssertEqual(voice.elapsed, 4.25)
        voice.busy = ""
        XCTAssertTrue(voice.selectForReview(other))
        XCTAssertEqual(voice.itemID, other.id)
        XCTAssertEqual(voice.elapsed, 0)
    }

    func testOfflineLessonKeepsPrivateTextOutOfMarkup() throws {
        let text = "</script><img src=x onerror=alert(1)>"
        let cue = Recording.Cue(time: 0.25, text: text)
        let clip = Recording.Clip(duration: 1, audio: Data(repeating: 123, count: 200_000))
        let recording = Recording(clips: [clip], transcript: [cue])
        let board = Board(drawing: sample(), blocks: [.init(kind: .recording, title: text, recording: recording)])
        let file = store.url.appendingPathExtension("html")
        try ClassroomExport.write(board, name: text, to: file)
        let html = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(html.contains(text))
        XCTAssertTrue(html.contains(clip.audio.base64EncodedString()))
        XCTAssertTrue(html.contains("default-src 'none'"))
    }

    @MainActor
    func testInterruptedRecordingIsNotDiscardedOrReused() throws {
        let folder = store.url.appendingPathExtension("voice")
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let audio = Data("incomplete".utf8)
        try audio.write(to: folder.appending(path: "00000.m4a"))
        XCTAssertTrue(try RecordingSession.retireDraft(folder, complete: 0))
        XCTAssertFalse(manager.fileExists(atPath: folder.path))
        let controller = CanvasController(store: store)
        let preserved = try XCTUnwrap(controller.voice.interruptedFiles.first)
        XCTAssertEqual(try Data(contentsOf: preserved), audio)
        let other = CanvasController(store: BoardStore(url: store.url.appendingPathExtension("other")))
        XCTAssertTrue(other.voice.interruptedFiles.isEmpty)
    }

    private func writeCaptureClip(to url: URL) throws {
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64000]
        let writer = try AVAudioFile(forWriting: url, settings: settings)
        let audio = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: writer.processingFormat, frameCapacity: 22050))
        audio.frameLength = audio.frameCapacity
        let samples = try XCTUnwrap(audio.floatChannelData)[0]
        for n in 0..<Int(audio.frameLength) { samples[n] = 0.1 * sin(Float(n) * 0.0627) }
        try writer.write(from: audio)
    }

    @MainActor
    func testCompletedAudioRecoversOnceAcrossFailedSaveAndInterruptedCleanup() throws {
        let fm = FileManager.default
        let folder = store.url.appendingPathExtension("voice")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "00000.m4a")
        try writeCaptureClip(to: url)
        let clip = try XCTUnwrap(AudioCapture.clips(in: folder).first)
        XCTAssertGreaterThan(clip.duration, 0.2)
        let id = UUID().uuidString
        var initial = Recording()
        initial.clips = [clip]
        let original = BoardBlock(kind: .recording, recording: initial)
        try store.save(Board(blocks: [original]))
        let draft = RecordingSession.Draft(id: id, append: original.id, point: .zero,
            ink: ["fixture": 0.1], marks: [0.2], peaks: [24], placement: nil, angle: nil)
        let manifest = try PropertyListEncoder().encode(draft)
        func publishDraft() throws {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try clip.audio.write(to: url)
            try manifest.write(to: folder.appending(path: "draft.plist"))
        }
        try publishDraft()
        store.beforeWrite = { _ in throw CocoaError(.fileWriteOutOfSpace) }
        func launch() -> CanvasController {
            let board = openBoard()
            if !board.ready { board.restore() }
            board.voice.cancelTask()
            return board
        }
        let failed = launch()
        XCTAssertEqual(failed.status, .failed)
        XCTAssertEqual(failed.voice.commitFailure?.book, store.bookID)
        XCTAssertEqual(failed.voice.pendingDraftFailure?.take, id)
        XCTAssertTrue(failed.voice.error.hasSuffix(RecordingFailure.space.guidance))
        XCTAssertFalse(failed.voice.error.contains("No space left on device"))
        XCTAssertEqual(try store.load().blocks.first?.recording?.clips.count, 1)
        XCTAssertEqual(try Data(contentsOf: url), clip.audio)
        store.beforeWrite = nil
        let retry = launch()
        XCTAssertEqual(retry.status, .saved)
        XCTAssertNil(retry.voice.pendingDraftFailure)
        XCTAssertFalse(fm.fileExists(atPath: folder.path))
        // Recreate the exact crash window after writing and before retiring the draft.
        try publishDraft()
        let reopened = launch()
        XCTAssertEqual(reopened.status, .saved)
        XCTAssertFalse(fm.fileExists(atPath: folder.path))
        let blocks = try store.load().blocks
        XCTAssertEqual(blocks.map(\.id), [original.id])
        let recording = try XCTUnwrap(blocks.first?.recording)
        XCTAssertEqual(recording.take, id)
        XCTAssertEqual(recording.clips.map(\.audio), [clip.audio, clip.audio])
        XCTAssertEqual(recording.marks, [clip.duration + 0.2])
        XCTAssertEqual(recording.ink["fixture"], clip.duration + 0.1)
    }

    func testRecordingFailureClassifiesStorageErrorsWithoutRawSystemText() {
        let raw = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC),
                          userInfo: [NSLocalizedDescriptionKey: "No space left on device"])
        XCTAssertEqual(RecordingFailure(raw), .space)
        XCTAssertEqual(RecordingFailure(CocoaError(.fileWriteOutOfSpace)), .space)
        let nested = NSError(domain: NSCocoaErrorDomain, code: CocoaError.Code.fileWriteUnknown.rawValue,
                             userInfo: [NSUnderlyingErrorKey: raw])
        XCTAssertEqual(RecordingFailure(nested), .space)
        XCTAssertEqual(RecordingFailure(NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))), .access)
        XCTAssertEqual(RecordingFailure(NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))), .access)
        XCTAssertEqual(RecordingFailure(NSError(domain: NSPOSIXErrorDomain, code: Int(EROFS))), .access)
        XCTAssertEqual(RecordingFailure(CocoaError(.fileWriteNoPermission)), .access)
        XCTAssertEqual(RecordingFailure(CocoaError(.fileWriteVolumeReadOnly)), .access)
        XCTAssertEqual(RecordingFailure(BoardStore.SaveConflict()), .conflict)
        XCTAssertEqual(RecordingFailure(CocoaError(.fileReadCorruptFile)), .other)
        XCTAssertEqual(RecordingFailure.message(raw), RecordingFailure.space.guidance)
        XCTAssertFalse(RecordingFailure.message(raw).contains("No space left on device"))
        let guidance = [RecordingFailure.space, .access, .conflict, .other].map(\.guidance)
        XCTAssertEqual(Set(guidance).count, 4)
        XCTAssertTrue(guidance.allSatisfy { !$0.isEmpty })
        let explicit = RecordingError("画板已超出存储上限")
        XCTAssertEqual(RecordingFailure.message(explicit), explicit.localizedDescription)
    }

    @MainActor
    func testRecordingCommitFailureSurvivesDepartureAndRecoversOnce() throws {
        let fm = FileManager.default
        let folder = store.url.appendingPathExtension("voice")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "00000.m4a")
        try writeCaptureClip(to: url)
        let clip = try XCTUnwrap(AudioCapture.clips(in: folder).first)
        try store.save(Board())
        let baseline = try store.journalFiles()
        let id = UUID().uuidString
        let manifestURL = folder.appending(path: "draft.plist")
        let invalid = RecordingSession.Draft(id: id, append: nil, point: .zero,
            ink: [String(repeating: "k", count: 129): 0.1], marks: [], peaks: [],
            placement: nil, angle: nil)
        let invalidManifest = try PropertyListEncoder().encode(invalid)
        try invalidManifest.write(to: manifestURL, options: .atomic)

        let editor = openBoard()
        if !editor.ready { editor.restore() }
        XCTAssertTrue(editor.ready)
        editor.voice.recover()
        editor.voice.cancelTask()
        XCTAssertEqual(editor.status, .saved)
        XCTAssertEqual(try store.journalFiles(), baseline)
        XCTAssertEqual(editor.voice.commitFailure?.take, id)
        XCTAssertEqual(editor.voice.commitFailure?.book, store.bookID)
        XCTAssertEqual(editor.voice.pendingDraftFailure?.keptDraft, true)
        XCTAssertTrue(editor.voice.error.hasSuffix(RecordingError("录音数据需要检查").localizedDescription))
        XCTAssertEqual(try Data(contentsOf: url), clip.audio)
        XCTAssertEqual(try Data(contentsOf: manifestURL), invalidManifest)

        let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let library = Library(root: root)
        let book = library.current
        library.noteRecordingDraft(take: id, failure: editor.voice.error, book: book)
        XCTAssertEqual(library.recordingDraftNotice?.take, id)
        XCTAssertEqual(library.recordingDraftNotice?.book, book.id)
        XCTAssertEqual(library.recordingDraftNotice?.workspace, library.workspace)
        XCTAssertTrue(library.recordingDraftNotice?.message.contains(book.name) == true)
        let foreign = Notebook(id: UUID(), name: "Other", filename: UUID().uuidString + ".mwpk",
                               directory: root.appending(path: "elsewhere"))
        library.noteRecordingDraft(take: "other", failure: "ignored", book: foreign)
        XCTAssertEqual(library.recordingDraftNotice?.take, id)
        library.recordingDraftNotice = nil
        editor.voice.clearCommitFailure(id)
        XCTAssertNil(editor.voice.pendingDraftFailure)
        XCTAssertTrue(fm.fileExists(atPath: manifestURL.path))

        let valid = RecordingSession.Draft(id: id, append: nil, point: .zero, ink: [:], marks: [], peaks: [],
                                           placement: nil, angle: nil)
        try PropertyListEncoder().encode(valid).write(to: manifestURL, options: .atomic)
        let retry = openBoard()
        if !retry.ready { retry.restore() }
        retry.voice.cancelTask()
        XCTAssertEqual(retry.status, .saved)
        XCTAssertNil(retry.voice.pendingDraftFailure)
        XCTAssertFalse(fm.fileExists(atPath: folder.path))
        XCTAssertEqual(try store.load().blocks.compactMap { $0.recording?.take }, [id])
        XCTAssertEqual(try store.load().blocks.first?.recording?.clips.map(\.audio), [clip.audio])
        let reopened = openBoard()
        if !reopened.ready { reopened.restore() }
        reopened.voice.cancelTask()
        XCTAssertEqual(try store.load().blocks.compactMap { $0.recording?.take }, [id])
    }

    @MainActor
    func testOnlyTheLastAvailableBookmarkIsAcceptedWhileAppending() throws {
        let root = store.url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try writeCaptureClip(to: root.appending(path: "sample.m4a"))
        let clip = try XCTUnwrap(AudioCapture.clips(in: root).first)
        let original = Recording(clips: [clip], marks: Array(repeating: 0, count: 9999))
        let block = BoardBlock(kind: .recording, recording: original)
        try store.save(Board(blocks: [block]))
        let editor = openBoard()
        if !editor.ready { editor.restore() }
        let voice = editor.voice
        try voice.stageCaptureForTesting(bytes: clip.audio, append: block.id)
        let take = try XCTUnwrap(voice.activeTakeForControls)
        voice.perform(.mark, for: take)
        XCTAssertEqual(voice.marks, [0])
        XCTAssertTrue(voice.error.isEmpty)
        voice.perform(.mark, for: take)
        XCTAssertEqual(voice.marks, [0])
        XCTAssertFalse(voice.error.isEmpty)
        XCTAssertTrue(voice.finish())
        voice.cancelTask()
        let saved = try XCTUnwrap(store.load().blocks.first?.recording)
        XCTAssertEqual(saved.take, take)
        XCTAssertEqual(saved.marks.count, 10_000)
        XCTAssertEqual(saved.marks.last, clip.duration)
        XCTAssertEqual(saved.clips, [clip, clip])
        XCTAssertNil(voice.pendingDraftFailure)
    }

    @MainActor
    func testRejectedTakeBlocksDepartureEvenThoughTheOriginalBoardIsSaved() throws {
        let fm = FileManager.default
        let root = store.url.deletingLastPathComponent()
        let other = BoardStore(url: root.appending(path: "other.mwpk"))
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try writeCaptureClip(to: root.appending(path: "sample.m4a"))
        let clip = try XCTUnwrap(AudioCapture.clips(in: root).first)
        // An append with one extra mark fails recording validation, not the board object limit.
        let original = Recording(clips: [clip], marks: Array(repeating: 0, count: 10_000))
        let block = BoardBlock(kind: .recording, recording: original)
        let ink = sample()
        try store.save(Board(drawing: ink, blocks: [block]), sharePDF: false)
        try other.save(Board(), sharePDF: false)
        let before = try store.journalFiles(), otherBefore = try other.journalFiles()
        let editor = openBoard()
        if !editor.ready { editor.restore() }
        let voice = editor.voice
        voice.error = "unrelated playback failure"
        XCTAssertTrue(voice.finish())
        try voice.stageCaptureForTesting(bytes: clip.audio, append: block.id)
        let take = try XCTUnwrap(voice.activeTakeForControls)
        XCTAssertNil(voice.pendingDraftFailure)
        voice.mark()
        XCTAssertTrue(voice.marks.isEmpty)
        XCTAssertEqual(voice.error, String(localized: "这段录音的书签已满。请在「书签」中移除不再需要的标记，或开始新录音。",
                                           table: "Recording"))
        XCTAssertEqual(voice.activeTakeForControls, take)
        // Older clients admitted this extra mark. Exercise the same invalid
        // state at Stop, including checkpoint, departure guard and retry.
        voice.marks = [0]
        XCTAssertFalse(voice.finish())
        XCTAssertNil(voice.activeTakeForControls)
        XCTAssertEqual(voice.pendingDraftFailure?.take, take)
        XCTAssertTrue(voice.error.hasSuffix(RecordingError("录音数据需要检查").localizedDescription))
        XCTAssertEqual(editor.status, .saved)
        XCTAssertEqual(try store.journalFiles(), before)
        XCTAssertEqual(try store.load().blocks.first?.recording, original)
        let folder = store.url.appendingPathExtension("voice")
        let draft = try PropertyListDecoder().decode(RecordingSession.Draft.self,
            from: Data(contentsOf: folder.appending(path: "draft.plist")))
        XCTAssertEqual(draft.id, take)
        XCTAssertEqual(draft.append, block.id)
        XCTAssertEqual(try AudioCapture.clips(in: folder), [clip])

        var adjusted = block
        adjusted.recording?.marks.removeLast()
        editor.change(block.id, to: adjusted)
        editor.save()
        voice.recover()
        voice.cancelTask()
        voice.recover()
        XCTAssertFalse(fm.fileExists(atPath: folder.path))
        let saved = try store.load()
        let note = try XCTUnwrap(saved.blocks.first?.recording)
        XCTAssertEqual(saved.blocks.map(\.id), [block.id])
        XCTAssertEqual(note.take, take)
        XCTAssertEqual(note.clips, [clip, clip])
        XCTAssertEqual(note.marks.count, 10_000)
        XCTAssertEqual(note.marks.last, clip.duration)
        XCTAssertEqual(saved.drawing.strokes.map(\.groupKey), ink.strokes.map(\.groupKey))
        XCTAssertEqual(try other.journalFiles(), otherBefore)
        XCTAssertTrue(try other.load().blocks.isEmpty)
        XCTAssertFalse(fm.fileExists(atPath: other.url.appendingPathExtension("voice").path))

        try voice.stageCaptureForTesting(bytes: clip.audio)
        let next = try XCTUnwrap(voice.activeTakeForControls)
        XCTAssertNil(voice.pendingDraftFailure)
        voice.error = "unrelated transcription failure"
        XCTAssertTrue(voice.finish())
        voice.cancelTask()
        XCTAssertNil(voice.pendingDraftFailure)
        XCTAssertNotEqual(next, take)
        XCTAssertEqual(try store.load().blocks.compactMap { $0.recording?.take }, [take, next])
    }

    @MainActor
    func testRetryingBoardSaveCannotRetireAnotherTake() throws {
        let fm = FileManager.default
        let root = store.url.deletingLastPathComponent()
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try writeCaptureClip(to: root.appending(path: "sample.m4a"))
        let bytes = try Data(contentsOf: root.appending(path: "sample.m4a"))
        try store.save(Board(), sharePDF: false)
        let full = OSAllocatedUnfairLock(initialState: true)
        store.beforeWrite = { _ in
            if full.withLock({ $0 }) { throw CocoaError(.fileWriteOutOfSpace) }
        }
        let editor = openBoard()
        if !editor.ready { editor.restore() }
        try editor.voice.stageCaptureForTesting(bytes: bytes)
        let take = try XCTUnwrap(editor.voice.activeTakeForControls)
        XCTAssertFalse(editor.voice.finish())
        editor.voice.cancelTask()
        XCTAssertEqual(editor.voice.pendingDraftFailure?.take, take)
        let folder = store.url.appendingPathExtension("voice")
        let manifest = folder.appending(path: "draft.plist")
        var replacement = try PropertyListDecoder().decode(RecordingSession.Draft.self, from: Data(contentsOf: manifest))
        replacement.id = UUID().uuidString
        let newer = try PropertyListEncoder().encode(replacement)
        try newer.write(to: manifest, options: .atomic)
        full.withLock { $0 = false }
        editor.save()
        editor.voice.reconcileCommitFailure()
        XCTAssertNil(editor.voice.pendingDraftFailure)
        XCTAssertEqual(try store.load().blocks.compactMap { $0.recording?.take }, [take])
        XCTAssertEqual(try Data(contentsOf: manifest), newer)
        XCTAssertEqual(try Data(contentsOf: folder.appending(path: "00000.m4a")), bytes)
    }
}

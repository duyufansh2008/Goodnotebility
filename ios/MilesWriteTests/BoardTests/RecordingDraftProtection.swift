import AVFoundation
import os
import XCTest
@testable import MilesWrite

extension BoardTests {
    private func draftProtection(_ url: URL) throws -> String? {
        let value = try FileManager.default.attributesOfItem(atPath: url.path)[.protectionKey]
        return (value as? FileProtectionType)?.rawValue ?? value as? String
    }

    func testDraftProtectionNeverLowersCompleteOrAcceptsAnUnlockedSinceBootDefault() {
        XCTAssertEqual(AudioCapture.draftProtection(parent: .complete), .complete)
        XCTAssertEqual(AudioCapture.draftProtection(parent: .completeUnlessOpen, existing: .complete), .complete)
        XCTAssertEqual(AudioCapture.draftProtection(parent: .complete, existing: .completeUnlessOpen), .complete)
        XCTAssertEqual(AudioCapture.draftProtection(parent: nil), .completeUnlessOpen)
        XCTAssertEqual(AudioCapture.draftProtection(parent: .completeUntilFirstUserAuthentication,
                                                   existing: .completeUntilFirstUserAuthentication), .completeUnlessOpen)
    }

    func testASecondCaptureCannotReplaceAnExistingManifestOrSegment() throws {
        let folder = store.url.appendingPathExtension("voice")
        let files = try AudioCapture.createDraft(at: folder)
        XCTAssertThrowsError(try AudioCapture.createDraft(at: folder))
        let manifest = folder.appending(path: "draft.plist")
        let segment = folder.appending(path: "00000.m4a")
        let original = Data("uncommitted-take".utf8)
        try original.write(to: manifest, options: .completeFileProtection)
        try original.write(to: segment, options: .completeFileProtection)
        let protection = try draftProtection(segment)
        XCTAssertThrowsError(try AudioCapture.createDraft(at: folder))
        XCTAssertThrowsError(try AudioCapture.newSegment(in: files, index: 0))
        XCTAssertEqual(try draftProtection(segment), protection)
        XCTAssertEqual(try Data(contentsOf: manifest), original)
        XCTAssertEqual(try Data(contentsOf: segment), original)
    }

    @MainActor
    func testNewDraftProtectsEveryAACSegmentBeforeWritingAndRecoversBothInOrder() throws {
        try store.save(Board())
        let folder = store.url.appendingPathExtension("voice")
        let probe = store.url.appendingPathExtension("protection-probe")
        try Data([1]).write(to: probe, options: .completeFileProtectionUnlessOpen)
        let accepted = [FileProtectionType.complete.rawValue, FileProtectionType.completeUnlessOpen.rawValue]
        let reportsProtection = accepted.contains(try draftProtection(probe) ?? "")
        #if targetEnvironment(simulator)
        if !reportsProtection { print("Recording draft Data Protection unavailable on simulator volume") }
        #else
        XCTAssertTrue(reportsProtection)
        #endif
        // Simulator volumes without Data Protection still exercise both AAC
        // writers, collision handling and recovery. Never infer support from the draft.
        func checkProtection(_ url: URL) throws {
            let actual = try draftProtection(url)
            if reportsProtection { XCTAssertTrue(accepted.contains(actual ?? ""), url.lastPathComponent) }
        }
        let owner = try AudioCapture.createDraft(at: folder)
        try checkProtection(folder)
        let take = UUID().uuidString
        let draft = RecordingSession.Draft(id: take, append: nil, point: .zero, ink: [:], marks: [0.1],
                                           peaks: [12], placement: nil, angle: nil)
        let manifest = folder.appending(path: "draft.plist")
        try PropertyListEncoder().encode(draft).write(to: manifest, options: [.atomic, .completeFileProtectionUnlessOpen])
        func writeClip(_ index: Int) throws {
            let writer = try AudioCapture.newSegment(in: owner, index: index)
            try checkProtection(writer.url)
            try writeTone(to: writer, index: index)
        }
        try writeClip(0)
        try writeClip(1)
        let files = ["00000.m4a", "00001.m4a"].map { folder.appending(path: $0) }
        for url in files { try checkProtection(url) }
        let expected = try files.map { try Data(contentsOf: $0) }
        XCTAssertNotEqual(expected[0], expected[1])
        XCTAssertEqual(try AudioCapture.clips(in: folder).map(\.audio), expected)
        let board = openBoard()
        if !board.ready { board.restore() }
        board.voice.cancelTask()
        XCTAssertEqual(board.status, .saved)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        let recordings = try store.load().blocks.compactMap(\.recording)
        XCTAssertEqual(recordings.count, 1)
        XCTAssertEqual(recordings.first?.take, take)
        XCTAssertEqual(recordings.first?.clips.map(\.audio), expected)
        XCTAssertEqual(recordings.first?.marks, [0.1])
    }

    private func writeTone(to writer: AVAudioFile, index: Int) throws {
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: writer.processingFormat, frameCapacity: 8000))
        buffer.frameLength = buffer.frameCapacity
        let samples = try XCTUnwrap(buffer.floatChannelData)[0]
        for frame in 0..<Int(buffer.frameLength) {
            samples[frame] = 0.1 * sin(Float(frame) * (index == 0 ? 0.06 : 0.1))
        }
        try writer.write(from: buffer)
    }

    // Use the real claim, checkpoint and Stop path without activating a microphone.
    @MainActor
    private func syntheticTake(over previous: Board = Board()) throws -> (CanvasController, AudioCapture.DraftFiles) {
        try store.save(previous)
        let board = openBoard()
        if !board.ready { board.restore() }
        XCTAssertTrue(board.ready)
        let files = try board.voice.claimDraft()
        board.voice.capturing = true
        board.voice.mark()
        try writeTone(to: AudioCapture.newSegment(in: files, index: 0), index: 0)
        return (board, files)
    }

    @MainActor
    func testStopPreservesCollidingPlayableSegmentsAndColdRecoveryDoesNotMixThem() throws {
        let (board, files) = try syntheticTake()
        let manifest = files.directory.appending(path: "draft.plist")
        let original = try Data(contentsOf: manifest)
        let other = try AudioCapture.createDraft(at: store.url.appendingPathExtension("other"))
        try writeTone(to: AudioCapture.newSegment(in: other, index: 0), index: 1)
        let foreign = files.directory.appending(path: "00001.m4a")
        try FileManager.default.copyItem(at: other.directory.appending(path: "00000.m4a"), to: foreign)
        let clips = try AudioCapture.clips(in: files.directory)
        XCTAssertEqual(clips.count, 2)
        XCTAssertNotEqual(clips.first, clips.last)
        let revision = try store.journalFiles()
        XCTAssertThrowsError(try AudioCapture.newSegment(in: files, index: 1))
        board.voice.mark()
        let take = try XCTUnwrap(board.voice.activeTakeForControls)
        XCTAssertFalse(board.voice.finish())
        XCTAssertEqual(board.voice.pendingDraftFailure?.take, take)
        XCTAssertFalse(board.voice.locked)
        XCTAssertFalse(board.voice.error.isEmpty)
        XCTAssertEqual(try Data(contentsOf: manifest), original)
        XCTAssertEqual(try AudioCapture.clips(in: files.directory), clips)
        let reopened = openBoard()
        if !reopened.ready { reopened.restore() }
        XCTAssertFalse(reopened.voice.error.isEmpty)
        XCTAssertTrue(reopened.allBlocks.isEmpty)
        XCTAssertEqual(try store.journalFiles(), revision)
        XCTAssertTrue(try store.load().blocks.isEmpty)
        let preserved = reopened.voice.interruptedFiles
        XCTAssertEqual(try preserved.map { try Data(contentsOf: $0) }, clips.map(\.audio))
        let isolated = try XCTUnwrap(preserved.first).deletingLastPathComponent()
        XCTAssertEqual(try Data(contentsOf: isolated.appending(path: "draft.plist")), original)
        XCTAssertEqual(try AudioCapture.clips(in: isolated), clips)
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.directory.path))

        let next = try reopened.voice.claimDraft()
        reopened.voice.capturing = true
        reopened.voice.mark()
        let nextTake = try XCTUnwrap(reopened.voice.activeTakeForControls)
        try writeTone(to: AudioCapture.newSegment(in: next, index: 0), index: 0)
        let fresh = try AudioCapture.clips(in: next.directory)
        reopened.voice.finish()
        reopened.voice.cancelTask()
        let saved = try store.load().blocks.compactMap(\.recording)
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(saved.first?.take, nextTake)
        XCTAssertEqual(saved.first?.clips, fresh)
        XCTAssertEqual(try AudioCapture.clips(in: isolated), clips)
    }

    @MainActor
    func testStopRejectsAReplacedSegmentWithoutWaitingForAnotherWrite() throws {
        let (board, files) = try syntheticTake()
        let segment = files.directory.appending(path: "00000.m4a")
        let original = try Data(contentsOf: segment)
        try original.write(to: segment, options: .atomic)
        board.voice.finish()
        XCTAssertFalse(board.voice.locked)
        XCTAssertFalse(board.voice.error.isEmpty)
        board.voice.recover()
        XCTAssertTrue(try store.load().blocks.isEmpty)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(board.voice.interruptedFiles.first)), original)
    }

    @MainActor
    func testStopDoesNotTouchAnotherDraftAtTheSamePath() throws {
        let (board, files) = try syntheticTake()
        let moved = files.directory.appendingPathExtension("moved")
        try FileManager.default.moveItem(at: files.directory, to: moved)
        let other = try AudioCapture.createDraft(at: files.directory)
        let manifest = files.directory.appending(path: "draft.plist")
        let previous = Data("replacement".utf8)
        try previous.write(to: manifest)
        try writeTone(to: AudioCapture.newSegment(in: other, index: 0), index: 1)
        let clips = try AudioCapture.clips(in: other.directory)
        XCTAssertThrowsError(try AudioCapture.newSegment(in: files, index: 1))
        board.voice.mark()
        board.voice.finish()
        XCTAssertFalse(board.voice.locked)
        XCTAssertFalse(board.voice.error.isEmpty)
        try other.check()
        XCTAssertEqual(try Data(contentsOf: manifest), previous)
        XCTAssertEqual(try AudioCapture.clips(in: other.directory), clips)
        XCTAssertEqual(try AudioCapture.clips(in: moved).count, 1)
        XCTAssertTrue(try store.load().blocks.isEmpty)
    }

    @MainActor
    func testStopRejectsAReplacedManifestEvenInTheSameDirectory() throws {
        let (board, files) = try syntheticTake()
        let manifest = files.directory.appending(path: "draft.plist")
        let previous = Data("replacement".utf8)
        try previous.write(to: manifest, options: .atomic)
        board.voice.mark()
        board.voice.finish()
        XCTAssertFalse(board.voice.locked)
        XCTAssertFalse(board.voice.error.isEmpty)
        XCTAssertEqual(try Data(contentsOf: manifest), previous)
        XCTAssertEqual(try AudioCapture.clips(in: files.directory).count, 1)
        XCTAssertTrue(try store.load().blocks.isEmpty)
    }

    @MainActor
    private func checkReplacedSavedTake(stopBeforeReopen: Bool) throws {
        let other = try AudioCapture.createDraft(at: store.url.appendingPathExtension("other"))
        try writeTone(to: AudioCapture.newSegment(in: other, index: 0), index: 1)
        let savedTake = UUID().uuidString
        let saved = Recording(clips: try AudioCapture.clips(in: other.directory), take: savedTake)
        let existing = BoardBlock(id: savedTake, kind: .recording, recording: saved)
        let (board, files) = try syntheticTake(over: Board(blocks: [existing]))
        let original = try XCTUnwrap(AudioCapture.clips(in: files.directory).first)
        XCTAssertNotEqual(original.digest, saved.clips.first?.digest)
        let revision = try store.journalFiles()
        let manifest = files.directory.appending(path: "draft.plist")
        let replacement = RecordingSession.Draft(id: savedTake, append: nil, point: .zero,
            ink: [:], marks: [], peaks: [], placement: nil, angle: nil)
        let bytes = try PropertyListEncoder().encode(replacement)
        try bytes.write(to: manifest, options: .atomic)
        if stopBeforeReopen {
            board.voice.finish()
            XCTAssertFalse(board.voice.locked)
            XCTAssertFalse(board.voice.error.isEmpty)
            XCTAssertThrowsError(try files.check())
        } else {
            // Simulate termination before the live session noticed the replacement.
            board.voice.capturing = false
            try files.check()
        }
        XCTAssertEqual(try Data(contentsOf: manifest), bytes)
        let next = openBoard()
        if !next.ready { next.restore() }
        XCTAssertFalse(next.voice.playing)
        XCTAssertFalse(next.voice.locked)
        XCTAssertNil(next.voice.itemID)
        let preserved = try XCTUnwrap(next.voice.interruptedFiles.first)
        XCTAssertEqual(try Data(contentsOf: preserved), original.audio)
        XCTAssertEqual(try Data(contentsOf: preserved.deletingLastPathComponent().appending(path: "draft.plist")), bytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.directory.path))
        next.voice.recover()
        XCTAssertEqual(try store.journalFiles(), revision)
        XCTAssertEqual(try store.load().blocks, [existing])
        XCTAssertEqual(try Data(contentsOf: preserved), original.audio)
    }

    @MainActor
    func testStopAndReopenKeepUnsavedAudioWhenAValidManifestClaimsAnExistingTake() throws {
        try checkReplacedSavedTake(stopBeforeReopen: true)
    }

    @MainActor
    func testColdRecoveryRejectsAlreadySavedTakeWithDifferentAudioEvenWithoutConflictMarker() throws {
        try checkReplacedSavedTake(stopBeforeReopen: false)
    }

    @MainActor
    private func checkReplacementDuringRecovery(replaceManifest: Bool, appendInPlace: Bool = false) throws {
        try store.save(Board())
        let files = try AudioCapture.createDraft(at: store.url.appendingPathExtension("voice"))
        let manifest = files.directory.appending(path: "draft.plist")
        let draft = RecordingSession.Draft(id: "first", append: nil, point: .zero, ink: [:],
            marks: [], peaks: [], placement: nil, angle: nil)
        try PropertyListEncoder().encode(draft).write(to: manifest)
        try writeTone(to: AudioCapture.newSegment(in: files, index: 0), index: 0)
        let clip = try XCTUnwrap(AudioCapture.clips(in: files.directory).first)
        let replacement: Data
        let target: URL
        if replaceManifest {
            var later = draft
            later.id = "second"
            replacement = try PropertyListEncoder().encode(later)
            target = manifest
        } else if appendInPlace {
            target = files.directory.appending(path: "00000.m4a")
            replacement = clip.audio + Data([0x77])
        } else {
            let other = try AudioCapture.createDraft(at: store.url.appendingPathExtension("other"))
            try writeTone(to: AudioCapture.newSegment(in: other, index: 0), index: 1)
            replacement = try XCTUnwrap(AudioCapture.clips(in: other.directory).first).audio
            XCTAssertNotEqual(replacement, clip.audio)
            target = files.directory.appending(path: "00000.m4a")
        }
        store.beforeWrite = { _ in
            if appendInPlace {
                let file = try FileHandle(forWritingTo: target)
                defer { try? file.close() }
                try file.seekToEnd()
                try file.write(contentsOf: Data([0x77]))
            } else {
                try replacement.write(to: target, options: .atomic)
            }
        }
        let editor = openBoard()
        if !editor.ready { editor.restore() }
        editor.voice.cancelTask()
        XCTAssertEqual(editor.status, .saved)
        XCTAssertNil(editor.voice.pendingDraftFailure)
        XCTAssertEqual(try store.load().blocks.first?.recording?.clips, [clip])
        XCTAssertEqual(try Data(contentsOf: target), replacement)
        XCTAssertThrowsError(try files.check())
        let revision = try store.journalFiles()
        editor.voice.recover()
        let isolated = try XCTUnwrap(editor.voice.interruptedFiles.first).deletingLastPathComponent()
        XCTAssertEqual(try Data(contentsOf: isolated.appending(path: target.lastPathComponent)), replacement)
        XCTAssertEqual(try store.journalFiles(), revision)
        XCTAssertEqual(try store.load().blocks.compactMap { $0.recording?.take }, [draft.id])
    }

    @MainActor
    func testRecoveryDoesNotRetireAReplacementSegmentPublishedDuringSave() throws {
        try checkReplacementDuringRecovery(replaceManifest: false)
    }

    @MainActor
    func testRecoveryKeepsAudioAppendedToTheSameFileWhileSavingTheBoard() throws {
        try checkReplacementDuringRecovery(replaceManifest: false, appendInPlace: true)
    }

    @MainActor
    func testRecoveryDoesNotRetireAReplacementManifestPublishedDuringSave() throws {
        try checkReplacementDuringRecovery(replaceManifest: true)
    }

    @MainActor
    func testSavingOnlyACopyCannotClearTheFailedOriginalTakeBeforeDeparture() throws {
        try store.save(Board())
        let sample = try AudioCapture.createDraft(at: store.url.appendingPathExtension("sample"))
        try writeTone(to: AudioCapture.newSegment(in: sample, index: 0), index: 0)
        let bytes = try XCTUnwrap(AudioCapture.clips(in: sample.directory).first).audio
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
        let failed = try XCTUnwrap(editor.blocks.first)
        XCTAssertEqual(editor.voice.pendingDraftFailure?.awaitingBlockID, failed.id)
        var copy = failed
        copy.id = UUID().uuidString
        editor.change(failed.id, to: nil)
        editor.change(copy.id, to: copy)
        full.withLock { $0 = false }
        editor.save()
        XCTAssertEqual(editor.status, .saved)
        editor.voice.reconcileCommitFailure()
        XCTAssertEqual(editor.voice.pendingDraftFailure?.take, take)
        editor.voice.recover()
        XCTAssertEqual(editor.voice.pendingDraftFailure?.take, take)
        XCTAssertEqual(try editor.voice.interruptedFiles.map { try Data(contentsOf: $0) }, [bytes])
        XCTAssertEqual(try store.load().blocks, [copy])
    }

    @MainActor
    private func checkOldDraft(take: String, append: String? = nil, segmentCount: Int = 1,
                               existing: (Recording.Clip) throws -> BoardBlock) throws -> Board {
        let files = try AudioCapture.createDraft(at: store.url.appendingPathExtension("voice"))
        for index in 0..<segmentCount {
            try writeTone(to: AudioCapture.newSegment(in: files, index: index), index: index)
        }
        let clips = try AudioCapture.clips(in: files.directory)
        XCTAssertEqual(clips.count, segmentCount)
        let clip = try XCTUnwrap(clips.first)
        let original = try existing(clip)
        try store.save(Board(blocks: [original]))
        let revision = try store.journalFiles()
        let draft = RecordingSession.Draft(id: take, append: append, point: .zero, ink: [:],
            marks: [], peaks: [], placement: nil, angle: nil)
        try PropertyListEncoder().encode(draft).write(to: files.directory.appending(path: "draft.plist"))

        let board = openBoard()
        if !board.ready { board.restore() }
        XCTAssertTrue(board.ready)
        XCTAssertFalse(board.voice.locked)
        XCTAssertEqual(board.allBlocks, [original])
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.directory.path))
        XCTAssertEqual(try board.voice.interruptedFiles.map { try Data(contentsOf: $0) }, clips.map(\.audio))
        board.voice.recover()
        XCTAssertEqual(try board.voice.interruptedFiles.map { try Data(contentsOf: $0) }, clips.map(\.audio))
        XCTAssertEqual(try store.journalFiles(), revision)
        let persisted = try store.load()
        XCTAssertEqual(persisted.blocks, [original])
        let portable = try BoardStore.readBackup(NotebookBackup.archive(persisted))
        XCTAssertEqual(portable.blocks, [original])
        return portable
    }

    @MainActor
    private func checkAppendSource(replacement: (Recording, Recording.Clip, String) -> Recording,
                                   alreadySaved: Bool = false) throws {
        let source = try AudioCapture.createDraft(at: store.url.appendingPathExtension("audio"))
        for index in 0..<2 {
            try writeTone(to: AudioCapture.newSegment(in: source, index: index), index: index)
        }
        let samples = try AudioCapture.clips(in: source.directory)
        let first = try XCTUnwrap(samples.first)
        let second = try XCTUnwrap(samples.last)
        XCTAssertNotEqual(first.digest, second.digest)
        let original = Recording(clips: [first], take: "earlier")
        let block = BoardBlock(id: "lecture", kind: .recording, recording: original)
        try store.save(Board(blocks: [block]))
        let writer = openBoard()
        if !writer.ready { writer.restore() }
        try writer.voice.stageCaptureForTesting(bytes: second.audio, append: block.id)
        let take = try XCTUnwrap(writer.voice.activeTakeForControls)
        let folder = store.url.appendingPathExtension("voice")
        let draft = try PropertyListDecoder().decode(RecordingSession.Draft.self,
            from: Data(contentsOf: folder.appending(path: "draft.plist")))
        XCTAssertEqual(try XCTUnwrap(draft.source), RecordingSession.AppendSource(original))

        // Simulate a cold reopen after a revision with the same block ID was
        // published, leaving the original draft and segment in place.
        var newer = replacement(original, second, take)
        newer.summary = [.init(time: 0, text: "preserve my summary")]
        var changed = block
        changed.recording = newer
        try store.save(Board(blocks: [changed]))
        let receipt = try store.journalFiles()
        let reader = openBoard()
        if !reader.ready { reader.restore() }
        reader.voice.cancelTask()
        reader.voice.recover()
        XCTAssertTrue(reader.ready)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertEqual(reader.allBlocks, [changed])
        XCTAssertEqual(try store.load().blocks, [changed])
        XCTAssertEqual(try store.journalFiles(), receipt)
        let preserved = try reader.voice.interruptedFiles.map { try Data(contentsOf: $0) }
        XCTAssertEqual(preserved, alreadySaved ? [] : [second.audio])
    }

    @MainActor
    func testAppendRefusesOtherAudioUnderSameBlockAndTake() throws {
        try checkAppendSource { original, other, _ in Recording(clips: [other], take: original.take) }
    }

    @MainActor
    func testAppendRefusesAnotherTakeWithIdenticalAudio() throws {
        try checkAppendSource { original, _, _ in Recording(clips: original.clips, take: "replacement") }
    }

    @MainActor
    func testInterruptedAppendCleanupCannotMatchJustTheSuffix() throws {
        try checkAppendSource { _, other, take in Recording(clips: [other, other], take: take) }
    }

    @MainActor
    func testCompletedAppendCleansUpOnceAfterAnEditToTheSummary() throws {
        try checkAppendSource(replacement: { original, other, take in
            Recording(clips: original.clips + [other], take: take)
        }, alreadySaved: true)
    }

    @MainActor
    func testFullDayTargetKeepsItsEditedTranscriptAndIsolatesTheAppendDraft() throws {
        _ = try checkOldDraft(take: "later", append: "original") { clip in
            var recording = Recording(clips: [.init(duration: 86400, audio: clip.audio)], take: "previous")
            recording.transcript = [.init(time: 1, text: "first", edited: "corrected")]
            recording.summary = [.init(time: 0, text: "keep")]
            return BoardBlock(id: "original", kind: .recording, recording: recording)
        }
    }

    @MainActor
    func testAppendCannotCommitOnlyTheFirstClipWhenTheSecondDoesNotFit() throws {
        _ = try checkOldDraft(take: "later", append: "original", segmentCount: 2) { clip in
            let previous = Recording.Clip(duration: 86400 - clip.duration, audio: clip.audio)
            let recording = Recording(clips: [previous], take: "previous")
            return BoardBlock(id: "original", kind: .recording, recording: recording)
        }
    }

    @MainActor
    func testExcessSpeechAtTheEndOfAnAppendCannotBeTreatedAsAACPadding() throws {
        _ = try checkOldDraft(take: "later", append: "original") { clip in
            XCTAssertGreaterThan(clip.duration, 0.4)
            let recording = Recording(clips: [.init(duration: 86399.75, audio: clip.audio)], take: "previous")
            return BoardBlock(id: "original", kind: .recording, recording: recording)
        }
    }

    @MainActor
    func testFinalAACPaddingCanShortenDurationWithoutDroppingBytesInTheBackup() throws {
        let files = try AudioCapture.createDraft(at: store.url.appendingPathExtension("voice"))
        for index in 0..<2 { try writeTone(to: AudioCapture.newSegment(in: files, index: index), index: index) }
        let clips = try AudioCapture.clips(in: files.directory)
        XCTAssertEqual(clips.count, 2)
        let last = try XCTUnwrap(clips.last)
        let padding = 1.0 / AudioCapture.rate
        let duration = clips.reduce(0.0) { $0 + $1.duration }
        let previous = Recording.Clip(duration: 86400 - duration + padding, audio: last.audio)
        let original = BoardBlock(kind: .recording, recording: Recording(clips: [previous], take: "previous"))
        try store.save(Board(blocks: [original]))
        let draft = RecordingSession.Draft(id: "later", append: original.id, point: .zero, ink: [:],
            marks: [], peaks: [], placement: nil, angle: nil)
        try PropertyListEncoder().encode(draft).write(to: files.directory.appending(path: "draft.plist"))

        let board = openBoard()
        if !board.ready { board.restore() }
        board.voice.cancelTask()
        XCTAssertEqual(board.status, .saved)
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.directory.path))
        XCTAssertTrue(board.voice.interruptedFiles.isEmpty)
        let persisted = try store.load()
        XCTAssertEqual(persisted.blocks.map(\.id), [original.id])
        let portable = try BoardStore.readBackup(NotebookBackup.archive(persisted))
        let recording = try XCTUnwrap(portable.blocks.first?.recording)
        XCTAssertEqual(recording.take, "later")
        XCTAssertEqual(recording.duration, 86400)
        XCTAssertEqual(recording.clips.map(\.audio), [previous.audio] + clips.map(\.audio))
        let final = try XCTUnwrap(recording.clips.last)
        XCTAssertEqual(final.duration, last.duration - padding, accuracy: 1e-9)
    }

    func testRecordingClipCapacityIncludesTheLastSegmentAndCountsAllBytes() {
        let short = Recording.Clip(duration: 1, audio: Data([1]))
        var recording = Recording(clips: Array(repeating: short, count: 2048))
        XCTAssertTrue(recording.fitsClipLimits)
        recording.clips.append(short)
        XCTAssertFalse(recording.fitsClipLimits)
        // Value copies share the buffer. No half-gigabyte allocation or I/O.
        let large = Recording.Clip(duration: 1, audio: Data(repeating: 1, count: 1024 * 1024))
        recording.clips = Array(repeating: large, count: 512)
        XCTAssertTrue(recording.fitsClipLimits)
        recording.clips.append(short)
        XCTAssertFalse(recording.fitsClipLimits)
    }

    @MainActor
    func testFirstTakeDraftCannotReplaceTheLaterAppendOrItsEditedTranscript() throws {
        let first = UUID().uuidString, latest = UUID().uuidString
        let other = try AudioCapture.createDraft(at: store.url.appendingPathExtension("other"))
        try writeTone(to: AudioCapture.newSegment(in: other, index: 0), index: 1)
        let appended = try XCTUnwrap(AudioCapture.clips(in: other.directory).first)
        let backup = try checkOldDraft(take: first) { original in
            XCTAssertNotEqual(original.digest, appended.digest)
            var recording = Recording(clips: [original, appended], take: latest)
            recording.transcript = [.init(time: 0.1, text: "first"),
                                    .init(time: original.duration + 0.1, text: "second", edited: "corrected")]
            recording.summary = [.init(time: 0, text: "both parts")]
            return BoardBlock(id: first, kind: .recording, recording: recording)
        }
        let value = try XCTUnwrap(backup.blocks.first?.recording)
        XCTAssertEqual(value.take, latest)
        XCTAssertEqual(value.clips.last?.audio, appended.audio)
        XCTAssertEqual(value.transcript.map(\.display), ["first", "corrected"])
        XCTAssertEqual(value.summary.first?.text, "both parts")
    }

    @MainActor
    func testCopyWithSameTakeAndAudioCannotRetireTheOriginalDraft() throws {
        let take = UUID().uuidString
        _ = try checkOldDraft(take: take) { clip in
            BoardBlock(id: "copy", kind: .recording, recording: Recording(clips: [clip], take: take))
        }
    }

    @MainActor
    func testNewRecordingDraftNeverReplacesTextWithTheSameID() throws {
        _ = try checkOldDraft(take: "occupied") { _ in BoardBlock(id: "occupied", kind: .text, text: "keep") }
    }

    @MainActor
    func testAppendDraftCannotAttachAudioToANonRecordingBlock() throws {
        _ = try checkOldDraft(take: "later", append: "text") { _ in BoardBlock(id: "text", kind: .text, text: "keep") }
    }

    @MainActor
    private func checkUnusableDraft(take: String = "draft", second: String = "00001.m4a",
                                    damagedFirst: Data? = nil) throws {
        let original = BoardBlock(kind: .text, text: "Keep the lesson")
        try store.save(Board(blocks: [original]))
        let baseline = try store.journalFiles()
        let folder = store.url.appendingPathExtension("voice")
        let files = try AudioCapture.createDraft(at: folder)
        let manifest = RecordingSession.Draft(id: take, append: nil, point: .zero, ink: [:],
                                               marks: [], peaks: [], placement: nil, angle: nil)
        let metadata = try PropertyListEncoder().encode(manifest)
        try metadata.write(to: folder.appending(path: "draft.plist"))
        for index in 0..<2 {
            try writeTone(to: AudioCapture.newSegment(in: files, index: index), index: index)
        }
        let first = folder.appending(path: "00000.m4a")
        if let damagedFirst { try damagedFirst.write(to: first) }
        if second != "00001.m4a" {
            try FileManager.default.moveItem(at: folder.appending(path: "00001.m4a"), to: folder.appending(path: second))
        }
        let originals = try [first, folder.appending(path: second)].map { try Data(contentsOf: $0) }
        XCTAssertTrue(Recording.Clip.hasContainerHeader(originals[1]))
        XCTAssertNotEqual(originals[0], originals[1])

        let board = openBoard()
        if !board.ready { board.restore() }
        XCTAssertTrue(board.ready)
        XCTAssertFalse(board.voice.locked)
        XCTAssertEqual(board.allBlocks, [original])
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        let exported = board.voice.interruptedFiles
        XCTAssertEqual(exported.map(\.lastPathComponent), ["00000.m4a", second])
        XCTAssertEqual(try exported.map { try Data(contentsOf: $0) }, originals)
        let isolated = try XCTUnwrap(exported.first).deletingLastPathComponent()
        XCTAssertEqual(try Data(contentsOf: isolated.appending(path: "draft.plist")), metadata)

        board.voice.recover()
        XCTAssertEqual(try store.journalFiles(), baseline)
        let backup = try BoardStore.readBackup(NotebookBackup.archive(store.load()))
        XCTAssertEqual(backup.blocks, [original])
        let next = try board.voice.claimDraft()
        try writeTone(to: AudioCapture.newSegment(in: next, index: 0), index: 0)
        XCTAssertEqual(try AudioCapture.clips(in: folder).count, 1)
        XCTAssertEqual(try board.voice.interruptedFiles.map { try Data(contentsOf: $0) }, originals)
    }

    @MainActor
    func testColdRecoveryNeverSplicesClipsAcrossAMissingSegment() throws {
        try checkUnusableDraft(second: "00002.m4a")
    }

    @MainActor
    func testColdRecoveryPreservesUnexpectedAudioOutsideTheNumberedSequence() throws {
        try checkUnusableDraft(second: "extra.M4A")
    }

    @MainActor
    func testColdRecoveryKeepsEveryClipWhenANonfinalContainerIsDamaged() throws {
        try checkUnusableDraft(damagedFirst: Data("damaged".utf8))
    }

    @MainActor
    func testColdRecoveryPreservesAnIncompleteMiddleBoxEvenWithItsSignature() throws {
        let torn = Data([0, 0, 0, 32]) + Data("ftypM4A  ".utf8)
        XCTAssertTrue(Recording.Clip.hasContainerHeader(torn))
        try checkUnusableDraft(damagedFirst: torn)
    }

    @MainActor
    func testColdRecoveryReleasesAnEmptyTakeIdentifierWithoutLosingAudio() throws {
        try checkUnusableDraft(take: "")
    }

    @MainActor
    func testMissingAndMalformedManifestsReleaseTheDraftPathAndKeepEveryOriginalClip() throws {
        try store.save(Board())
        let board = openBoard()
        if !board.ready { board.restore() }
        let folder = store.url.appendingPathExtension("voice")
        _ = try AudioCapture.createDraft(at: folder) // stopped before the first manifest
        board.voice.recover()
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertTrue(board.voice.interruptedFiles.isEmpty)

        let files = try AudioCapture.createDraft(at: folder)
        try Data("malformed".utf8).write(to: folder.appending(path: "draft.plist"))
        for index in 0..<2 { try writeTone(to: AudioCapture.newSegment(in: files, index: index), index: index) }
        let audio = try AudioCapture.clips(in: folder).map(\.audio)
        XCTAssertEqual(audio.count, 2)
        board.voice.recover()
        XCTAssertTrue(try store.load().blocks.isEmpty)
        let preserved = try XCTUnwrap(board.voice.interruptedFiles.first).deletingLastPathComponent()
        // A failed marker write must not hide the first segment after a successful rename.
        let marker = AudioCapture.DraftFiles.conflictMarker
        try FileManager.default.removeItem(at: preserved.appending(path: marker))
        XCTAssertEqual(try board.voice.interruptedFiles.map { try Data(contentsOf: $0) }, audio)
        let legacy = folder.appendingPathExtension("interrupted-" + UUID().uuidString)
        try FileManager.default.moveItem(at: preserved, to: legacy)
        XCTAssertEqual(board.voice.interruptedFiles.map(\.lastPathComponent), ["00001.m4a"])
        try Data().write(to: legacy.appending(path: marker))
        XCTAssertEqual(try board.voice.interruptedFiles.map { try Data(contentsOf: $0) }, audio)
        _ = try AudioCapture.createDraft(at: folder)
    }

    @MainActor
    func testLiveConflictWithoutADurableMarkerKeepsAllSegmentsAcrossReopening() throws {
        let (board, files) = try syntheticTake()
        try writeTone(to: AudioCapture.newSegment(in: files, index: 1), index: 1)
        let originals = try AudioCapture.clips(in: files.directory).map(\.audio)
        XCTAssertEqual(originals.count, 2)
        XCTAssertThrowsError(try AudioCapture.newSegment(in: files, index: 1))
        try FileManager.default.removeItem(at: files.directory.appending(path: AudioCapture.DraftFiles.conflictMarker))
        XCTAssertFalse(board.voice.finish())
        let failure = try XCTUnwrap(board.voice.pendingDraftFailure)
        XCTAssertEqual(failure.message, board.voice.error)
        XCTAssertTrue(failure.message.contains(String(localized: "中断的原始录音")))
        XCTAssertFalse(board.voice.locked)
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.directory.path))
        let next = openBoard()
        if !next.ready { next.restore() }
        XCTAssertEqual(try next.voice.interruptedFiles.map { try Data(contentsOf: $0) }, originals)
        XCTAssertTrue(try store.load().blocks.isEmpty)
    }

    @MainActor
    func testStopPersistsConflictWhenARegularSegmentBecomesADirectory() throws {
        let (board, files) = try syntheticTake()
        let last = files.directory.appending(path: "00001.m4a")
        try writeTone(to: AudioCapture.newSegment(in: files, index: 1), index: 1)
        let moved = store.url.appendingPathExtension("moved.m4a")
        try FileManager.default.moveItem(at: last, to: moved)
        try FileManager.default.createDirectory(at: last, withIntermediateDirectories: false)
        board.voice.finish()
        XCTAssertTrue(files.conflicted)
        XCTAssertThrowsError(try AudioCapture.DraftFiles(files.directory).check())
        board.voice.recover()
        XCTAssertEqual(board.voice.interruptedFiles.map(\.lastPathComponent), ["00000.m4a"])
        XCTAssertTrue(try store.load().blocks.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: moved.path))
    }

    @MainActor
    func testColdRecoveryDoesNotReadOrOfferLinkedSegmentsForExport() throws {
        let (board, files) = try syntheticTake()
        let file = files.directory.appending(path: "00000.m4a")
        let original = try Data(contentsOf: file)
        let outside = store.url.appendingPathExtension("unrelated.m4a")
        try original.write(to: outside)
        let link = files.directory.appending(path: "00001.m4a")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        board.voice.capturing = false
        let next = openBoard()
        if !next.ready { next.restore() }
        XCTAssertTrue(try store.load().blocks.isEmpty)
        XCTAssertFalse(next.voice.locked)
        XCTAssertEqual(next.voice.interruptedFiles.map(\.lastPathComponent), ["00000.m4a"])
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(next.voice.interruptedFiles.first)), original)
        XCTAssertEqual(try Data(contentsOf: outside), original)
    }

    @MainActor
    func testOwnedSegmentsStillCommitOnceThroughStop() throws {
        let (board, files) = try syntheticTake()
        let take = try XCTUnwrap(board.voice.activeTakeForControls)
        try writeTone(to: AudioCapture.newSegment(in: files, index: 1), index: 1)
        let clips = try AudioCapture.clips(in: files.directory)
        XCTAssertEqual(clips.count, 2)
        XCTAssertTrue(board.voice.finish())
        board.voice.cancelTask()
        XCTAssertTrue(board.voice.finish())
        XCTAssertNil(board.voice.pendingDraftFailure)
        XCTAssertEqual(board.status, .saved)
        XCTAssertFalse(board.voice.locked)
        let recordings = try store.load().blocks.compactMap(\.recording)
        XCTAssertEqual(recordings.count, 1)
        XCTAssertEqual(recordings.first?.take, take)
        XCTAssertEqual(recordings.first?.clips, clips)
        XCTAssertEqual(recordings.first?.marks, [0])
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.directory.path))
    }
}

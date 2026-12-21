import AVFoundation
#if DEBUG && targetEnvironment(simulator)
import Dispatch
#endif
import XCTest
import PencilKit
@testable import MilesWrite

extension InteropTests {
    @MainActor
    func testSmallLocalAudioNotebooksUseBackgroundOpeningAndKeepTheirOwnRevisions() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }

        func clip(_ name: String, frames: AVAudioFrameCount, padding: Int = 0) throws -> Recording.Clip {
            let url = root.appending(path: name + ".m4a")
            do {
                let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64000]
                let writer = try AVAudioFile(forWriting: url, settings: settings)
                let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: writer.processingFormat, frameCapacity: frames))
                pcm.frameLength = frames
                let samples = try XCTUnwrap(pcm.floatChannelData)[0]
                for n in 0..<Int(frames) { samples[n] = 0.1 * sin(Float(n) * 0.0627) }
                try writer.write(from: pcm)
            }
            var bytes = try Data(contentsOf: url)
            if padding > 0 {
                // Real decodable AAC with a legal ISO media free box. The extra
                // bytes exercise full-file verification, not long playback time.
                let box = UInt32(padding + 8)
                bytes.append(contentsOf: [UInt8(truncatingIfNeeded: box >> 24), UInt8(truncatingIfNeeded: box >> 16),
                                          UInt8(truncatingIfNeeded: box >> 8), UInt8(truncatingIfNeeded: box)])
                bytes.append(contentsOf: "free".utf8)
                bytes.append(Data(repeating: 0, count: padding))
                try bytes.write(to: url, options: .atomic)
            }
            let reader = try AVAudioFile(forReading: url)
            let decoded = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: reader.processingFormat, frameCapacity: 128))
            try reader.read(into: decoded, frameCount: decoded.frameCapacity)
            XCTAssertGreaterThan(decoded.frameLength, 0)
            return Recording.Clip(duration: Double(reader.length) / reader.processingFormat.sampleRate, audio: bytes)
        }

        func store(_ name: String) -> BoardStore {
            let id = UUID()
            return Notebook(id: id, name: name, filename: id.uuidString + ".mwpk", directory: root).store
        }
        func audioURL(_ store: BoardStore, _ clip: Recording.Clip) -> URL {
            store.url.appendingPathExtension("audio").appending(path: clip.digest + ".m4a")
        }
        func checkAdmitted(_ editor: CanvasController) async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            while editor.openingReadOnly && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertFalse(editor.openingReadOnly)
            XCTAssertTrue(editor.ready)
        }

        let a = store("Local audio A"), b = store("Local audio B")
        let large = try [clip("fixture-large-first", frames: 22050, padding: 9 * 1024 * 1024 / 2),
                         clip("fixture-large-next", frames: 33075, padding: 9 * 1024 * 1024 / 2)]
        let short = try clip("fixture-short", frames: 11025)
        let aID = try XCTUnwrap(a.bookID), bID = try XCTUnwrap(b.bookID)
        XCTAssertNotEqual(aID, bID)
        XCTAssertNotEqual(large[0].digest, large[1].digest)
        XCTAssertGreaterThan(large.reduce(0) { $0 + $1.audio.count }, 8 * 1024 * 1024)
        XCTAssertLessThan(short.audio.count, 128 * 1024)
        var originalA = Recording(clips: large)
        originalA.marks = [large[0].duration / 2, large[0].duration]
        let originalB = Recording(clips: [short], marks: [short.duration / 2])
        let recordingA = BoardBlock(kind: .recording, recording: originalA)
        let recordingB = BoardBlock(kind: .recording, recording: originalB)
        let points = [CGPoint(x: 90, y: 130), CGPoint(x: 105, y: 138)].enumerated().map { i, point in
            PKStrokePoint(location: point, timeOffset: Double(i) / 120, size: CGSize(width: 3, height: 3),
                          opacity: 1, force: 0.6, azimuth: 1, altitude: .pi / 2)
        }
        let stroke = PKStroke(ink: PKInk(.pen, color: .black),
                              path: PKStrokePath(controlPoints: points, creationDate: Date()))
        try a.save(Board(drawing: PKDrawing(strokes: [stroke]), blocks: [recordingA]), sharePDF: false)
        try b.save(Board(blocks: [recordingB]), sharePDF: false)
        let aFiles = try a.journalFiles(), bFiles = try b.journalFiles()
        XCTAssertTrue(aFiles.fitsInlineBudget && bFiles.fitsInlineBudget)
        XCTAssertNil(PagedOpening.ticket(store: a, files: aFiles))
        XCTAssertNil(PagedOpening.ticket(store: b, files: bFiles))
        let aBytes = try Data(contentsOf: a.url)
        for part in large { XCTAssertEqual(try Data(contentsOf: audioURL(a, part)), part.audio) }
        let storedShort = audioURL(b, short)
        XCTAssertEqual(try Data(contentsOf: storedShort), short.audio)

        @MainActor final class SessionBox { var session = NotebookOpeningSession() }
        let scope = SessionBox()
        let oldToken = scope.session.id
        var oldPublications = 0
        var observedA = a
        #if DEBUG && targetEnvironment(simulator)
        let (firstClip, reportFirstClip) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let (releasedClip, reportReleasedClip) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let releaseAudioRead = DispatchSemaphore(value: 0)
        observedA.verifiedLocalAudioReadProbe = .init(expectedDigest: large[0].digest) {
            let offMain = !Thread.isMainThread
            // This exact clip has finished validation; the next has not started.
            guard case .enqueued = reportFirstClip.yield(offMain) else { return }
            reportFirstClip.finish()
            if offMain {
                let released = releaseAudioRead.wait(timeout: .now() + .seconds(10)) == .success
                reportReleasedClip.yield(released)
            }
            reportReleasedClip.finish()
        }
        let deadline = Task {
            do { try await Task.sleep(for: .seconds(12)) } catch { return }
            reportFirstClip.finish()
            reportReleasedClip.finish()
        }
        defer {
            releaseAudioRead.signal()
            reportFirstClip.finish()
            reportReleasedClip.finish()
            deadline.cancel()
        }
        #endif
        let abandoned = CanvasController(store: observedA, offerSavedWindow: { _, _ in oldPublications += 1 },
            openingOwnerGeneration: { scope.session.owns(oldToken) ? 1 : nil })
        abandoned.view.frame = CGRect(x: 0, y: 0, width: 768, height: 1024)
        abandoned.restore()
        #if DEBUG && targetEnvironment(simulator)
        var firstClipEvents = firstClip.makeAsyncIterator()
        guard await firstClipEvents.next() == true else {
            XCTFail("The first external audio clip must finish real validation off main before cancelling A.")
            return
        }
        #endif
        XCTAssertTrue(abandoned.openingReadOnly)
        XCTAssertFalse(abandoned.ready)
        XCTAssertFalse(abandoned.canvas.isUserInteractionEnabled)
        XCTAssertTrue(scope.session.retire(oldToken, openingReadOnly: abandoned.openingReadOnly,
                                           ready: abandoned.ready, permitted: true))
        abandoned.cancelOpeningWindow()
        abandoned.restore() // A stale desk's subsequent layout cannot reopen old ownership.
        XCTAssertFalse(abandoned.openingReadOnly)

        let replacementToken = scope.session.id
        let replacement = CanvasController(store: b,
            openingOwnerGeneration: { scope.session.owns(replacementToken) ? 2 : nil })
        replacement.view.frame = CGRect(x: 0, y: 0, width: 768, height: 1024)
        replacement.restore()
        XCTAssertTrue(replacement.openingReadOnly, "The directory hint is conservative even for short audio.")
        XCTAssertFalse(replacement.ready)
        #if DEBUG && targetEnvironment(simulator)
        // B is selected/queued while A still owns the serial reader; it does not have to finish before release.
        XCTAssertTrue(scope.session.owns(replacementToken))
        XCTAssertFalse(scope.session.owns(oldToken))
        XCTAssertFalse(replacement.canvas.isUserInteractionEnabled)
        releaseAudioRead.signal()
        var releaseEvents = releasedClip.makeAsyncIterator()
        guard await releaseEvents.next() == true else {
            XCTFail("The fixture must release the real partial audio read, not its watchdog.")
            return
        }
        #endif
        try await checkAdmitted(replacement)
        XCTAssertEqual(replacement.blocks.map(\.id), [recordingB.id])
        XCTAssertEqual(replacement.blocks.first?.recording, originalB)
        let added = BoardBlock(kind: .text, text: "Only audio notebook B changed")
        replacement.apply(added, centerNew: false)
        replacement.save()
        XCTAssertEqual(replacement.status, .saved)
        XCTAssertNotEqual(try b.journalFiles(), bFiles)
        let bReload = CanvasController(store: b)
        bReload.view.frame = replacement.view.frame
        bReload.restore()
        try await checkAdmitted(bReload)
        XCTAssertEqual(bReload.blocks.map(\.id), [recordingB.id, added.id])
        XCTAssertEqual(bReload.blocks.first?.recording, originalB)
        XCTAssertEqual(try Data(contentsOf: storedShort), short.audio)
        XCTAssertFalse(abandoned.ready)
        XCTAssertEqual(oldPublications, 0)
        XCTAssertEqual(try Data(contentsOf: a.url), aBytes)
        XCTAssertEqual(try a.journalFiles(), aFiles)

        let aReload = CanvasController(store: a)
        aReload.view.frame = replacement.view.frame
        aReload.restore()
        XCTAssertTrue(aReload.openingReadOnly)
        try await checkAdmitted(aReload)
        XCTAssertEqual(aReload.blocks.map(\.id), [recordingA.id])
        let rec = try XCTUnwrap(aReload.blocks.first?.recording)
        XCTAssertEqual(rec.clips.map(\.audio), large.map(\.audio))
        XCTAssertEqual(rec.clips.map(\.duration), originalA.clips.map(\.duration))
        XCTAssertEqual(rec.marks, originalA.marks)
        XCTAssertEqual(aReload.canvas.drawing.strokes.count, 1)
        XCTAssertEqual(try Data(contentsOf: a.url), aBytes)

        let unusedClip = root.appending(path: "temporarily-removed-fixture.m4a")
        try fm.moveItem(at: storedShort, to: unusedClip)
        func expectRefusal() async throws {
            let editor = CanvasController(store: b)
            editor.view.frame = replacement.view.frame
            editor.restore()
            XCTAssertTrue(editor.openingReadOnly)
            let deadline = ContinuousClock.now + .seconds(5)
            while editor.openingReadOnly && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertFalse(editor.openingReadOnly)
            XCTAssertFalse(editor.ready)
            XCTAssertEqual(editor.status, .unreadable)
            XCTAssertFalse(editor.canvas.isUserInteractionEnabled)
        }
        let bSaved = try b.journalFiles()
        try await expectRefusal()
        var damaged = short.audio
        damaged[damaged.index(before: damaged.endIndex)] ^= 1
        try damaged.write(to: storedShort, options: .atomic)
        try await expectRefusal()
        XCTAssertEqual(try b.journalFiles(), bSaved)
        XCTAssertEqual(try Data(contentsOf: unusedClip), short.audio)
    }

    @MainActor
    func testLocalAudioOpeningHintIgnoresForeignNamesAndNonDirectories() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }

        func store(_ filename: (UUID) -> String, practice: Bool = false) -> BoardStore {
            let id = UUID()
            return BoardStore(url: root.appending(path: filename(id)), bookID: id, practiceLayout: practice)
        }
        func checkInline(_ store: BoardStore, text: String? = nil) {
            let editor = CanvasController(store: store)
            editor.view.frame = CGRect(x: 0, y: 0, width: 768, height: 1024)
            editor.restore()
            XCTAssertTrue(editor.ready)
            XCTAssertFalse(editor.openingReadOnly)
            XCTAssertEqual(editor.blocks.first?.text, text)
        }
        let canonical: (UUID) -> String = { $0.uuidString + ".mwpk" }
        let target = store(canonical)
        let block = BoardBlock(kind: .text, text: "unchanged inline notebook")
        try target.save(Board(blocks: [block]), sharePDF: false)
        let attachment = target.url.appendingPathExtension("audio")
        checkInline(target, text: block.text) // missing sidecar
        try Data([7]).write(to: attachment)
        checkInline(target, text: block.text) // ends in .audio but is not a directory
        try fm.removeItem(at: attachment)
        let other = root.appending(path: "isolated-unrelated-fixture", directoryHint: .isDirectory)
        try fm.createDirectory(at: other, withIntermediateDirectories: false)
        try fm.createSymbolicLink(at: attachment, withDestinationURL: other)
        checkInline(target, text: block.text)
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: attachment.path), other.path)

        let practice = store(canonical, practice: true)
        let unattached = store { _ in "Noncanonical.mwpk" }
        for ordinaryInline in [practice, unattached] {
            try ordinaryInline.save(Board(blocks: [block]), sharePDF: false)
            try fm.createDirectory(at: ordinaryInline.url.appendingPathExtension("audio"),
                                   withIntermediateDirectories: false)
            checkInline(ordinaryInline, text: block.text)
        }

        let legacy = store { _ in "Notebook.mwpk" }
        try fm.createDirectory(at: legacy.url.appendingPathExtension("audio"), withIntermediateDirectories: false)
        checkInline(legacy) // no base, despite a genuine directory
        try legacy.save(Board(blocks: [block]), sharePDF: false)
        let deferred = CanvasController(store: legacy)
        deferred.view.frame = CGRect(x: 0, y: 0, width: 768, height: 1024)
        deferred.restore()
        XCTAssertTrue(deferred.openingReadOnly, "An orphan/empty directory can cause a harmless conservative deferral.")
        XCTAssertFalse(deferred.ready)
        let deadline = ContinuousClock.now + .seconds(5)
        while deferred.openingReadOnly && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(deferred.ready)
        XCTAssertEqual(deferred.blocks.map(\.id), [block.id])
    }
}

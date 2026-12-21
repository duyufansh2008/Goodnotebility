import AVFoundation
import Combine
import CryptoKit
import Observation
import os
import XCTest
import PencilKit
import UIKit
import SQLite3
@testable import MilesWrite

final class BoardTests: XCTestCase {
    private var store: BoardStore!

    @MainActor
    func testOpeningWindowIsBoundedAndCannotReplaceTheCompleteNotebook() throws {
        var target = try XCTUnwrap(store)
        target.bookID = UUID()
        var pages = NotePages()
        pages.sheets = (0..<30).map { _ in NotePages.Sheet() }
        let objects = pages.sheets.indices.map { i in
            BoardBlock(kind: .text, frame: CGRect(x: 20, y: pages.frame(i).minY + 60, width: 180, height: 50),
                       text: "sheet-\(i)")
        }
        let book = Board(center: CGPoint(x: 384, y: pages.frame(12).midY), blocks: objects, pages: pages)
        let defaults = UserDefaults.standard, old = defaults.object(forKey: PagedOpening.flag)
        defer { if let old { defaults.set(old, forKey: PagedOpening.flag) }
                else { defaults.removeObject(forKey: PagedOpening.flag) } }
        defaults.set(true, forKey: PagedOpening.flag)
        let id = try target.save(book, sharePDF: false)
        let files = try target.journalFiles()
        let ticket = try XCTUnwrap(PagedOpening.ticket(store: target, files: files))
        let window = try PagedOpening.read(store: target, ticket: ticket, files: files)
        XCTAssertEqual(window.range, 11...13)
        let renderer = try XCTUnwrap(window.renderer())
        XCTAssertEqual(renderer.scene.blocks.map(\.id), [objects[11], objects[12], objects[13]].map(\.id))
        XCTAssertEqual(try target.load().blocks, objects)
        let portable = try BoardStore.encode(target.load())
        let dictionary = try XCTUnwrap(PropertyListSerialization.propertyList(from: portable, options: [], format: nil) as? [String: Any])
        XCTAssertNil(dictionary["openingPageWindow"])
        XCTAssertEqual(try BoardStore.readBackup(portable).blocks.map(\.id), objects.map(\.id))
        // A matching base plus a NEW viewport/ink suffix is a different revision.
        try target.saveSuffix([], zoom: 1, center: pages.frame(24).origin, base: id)
        XCTAssertNil(PagedOpening.ticket(store: target, files: try target.journalFiles()))
        XCTAssertThrowsError(try PagedOpening.read(store: target, ticket: ticket, files: files))
        XCTAssertEqual(try target.load().center, pages.frame(24).origin)
        XCTAssertNil(try PagedOpening.capture(Board()))
    }


    // A valid file receipt alone does not authorize a different owner, nor
    // can a partial/opening read be allowed to re-encode unrecognized fields.
    @MainActor
    func testOpeningReadPreservesOpaqueNonresidentDataAndRejectsOtherOwners() throws {
        var target = try XCTUnwrap(store)
        target.bookID = UUID()
        var pages = NotePages()
        pages.sheets = (0..<30).map { _ in .init() }
        let items = pages.sheets.indices.map { i in
            BoardBlock(kind: .text, frame: CGRect(x: 10, y: pages.frame(i).minY + 10, width: 100, height: 40),
                       text: String(i))
        }
        let defaults = UserDefaults.standard, old = defaults.object(forKey: PagedOpening.flag)
        defer {
            if let old { defaults.set(old, forKey: PagedOpening.flag) }
            else { defaults.removeObject(forKey: PagedOpening.flag) }
        }
        defaults.set(true, forKey: PagedOpening.flag)
        let id = try target.save(Board(center: CGPoint(x: 384, y: pages.frame(8).midY),
                                       blocks: items, pages: pages), sharePDF: false)
        let original = try Data(contentsOf: target.url)
        var root = try XCTUnwrap(PropertyListSerialization.propertyList(from: original, options: [], format: nil)
            as? [String: Any])
        var payloads = try XCTUnwrap(root["blocks"] as? [[String: Any]])
        let opaque = Data([0x69, 0xff, 0, 0x52])
        payloads[29]["futureBlockMetadata"] = opaque
        root["blocks"] = payloads
        root["futureNotebookMetadata"] = opaque
        let bytes = try PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0)
        try bytes.write(to: target.url, options: .atomic)
        PagedOpening.remember(store: target, checkpoint: id, files: try target.journalFiles())
        let files = try target.journalFiles()
        let ticket = try XCTUnwrap(PagedOpening.ticket(store: target, files: files))
        let selected = try PagedOpening.read(store: target, ticket: ticket, files: files)
        XCTAssertEqual(selected.range, 7...9)
        XCTAssertEqual(try Data(contentsOf: target.url), bytes)

        // Simulate two logical owners referencing the same inode. The read
        // entry point must reject a replayed ticket, not just the hint lookup.
        var other = target
        other.bookID = UUID()
        XCTAssertEqual(try other.journalFiles(), files)
        XCTAssertThrowsError(try PagedOpening.read(store: other, ticket: ticket, files: files))
        XCTAssertEqual(try Data(contentsOf: target.url), bytes)

        let corruptProjection = Data([0x44, 0x45, 0x41, 0x44])
        root["openingPageWindow"] = corruptProjection
        let damaged = try PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0)
        try damaged.write(to: target.url, options: .atomic)
        XCTAssertThrowsError(try PagedOpening.read(store: target, ticket: ticket, files: files))
        PagedOpening.remember(store: target, checkpoint: id, files: try target.journalFiles())
        let changed = try target.journalFiles()
        let current = try XCTUnwrap(PagedOpening.ticket(store: target, files: changed))
        XCTAssertThrowsError(try PagedOpening.read(store: target, ticket: current, files: changed))
        XCTAssertEqual(try target.load().blocks, items)  // canonical data remains readable
        XCTAssertEqual(try Data(contentsOf: target.url), damaged)
    }

    @MainActor
    func testLargeOpeningWaitsForWholeRevisionAndDiscardsCancelledOrLockedReads() async throws {
        var target = try XCTUnwrap(store)
        target.bookID = UUID()
        var pages = NotePages()
        pages.sheets = (0..<30).map { _ in .init() }
        let last = BoardBlock(kind: .text, frame: pages.frame(29).insetBy(dx: 100, dy: 400), text: "last")
        let base = try target.save(Board(center: pages.frame(0).origin, blocks: [last], pages: pages))
        var root = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: Data(contentsOf: target.url), options: [], format: nil) as? [String: Any])
        XCTAssertNil(root["openingPageWindow"])
        // Unknown archival content keeps this over budget without requiring a
        // huge native drawing or a media fixture. Opening must not rewrite it.
        root["opaque"] = Data(repeating: 0xad, count: 8 * 1024 * 1024)
        let original = try PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0)
        try original.write(to: target.url, options: .atomic)
        let files = try target.saveSuffix(sample().strokes, zoom: 1, center: CGPoint(x: 384, y: 4100), base: base)
        XCTAssertFalse(files.fitsInlineBudget)
        XCTAssertNil(PagedOpening.ticket(store: target, files: files))

        @MainActor final class Session { var generation: UInt64? = 1 }
        let session = Session()
        var offers = 0
        let editor = CanvasController(store: target, offerSavedWindow: { board, seen in
            XCTAssertEqual(seen, files)
            XCTAssertEqual(board.blocks.map(\.id), [last.id])
            XCTAssertEqual(board.drawing.strokes.count, 1)
            offers += 1
        }, openingOwnerGeneration: { session.generation })
        editor.view.frame = CGRect(x: 0, y: 0, width: 768, height: 1024)
        editor.restore()
        XCTAssertTrue(editor.openingReadOnly)
        XCTAssertFalse(editor.canvas.isUserInteractionEnabled)
        XCTAssertFalse(editor.ready)
        XCTAssertFalse(editor.canHandleQueuedOpen)
        editor.save()
        editor.cancelOpeningWindow()
        XCTAssertFalse(editor.openingReadOnly)
        editor.restore()
        session.generation = nil
        for _ in 0..<200 where editor.openingReadOnly { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(editor.openingReadOnly)
        XCTAssertFalse(editor.ready)
        XCTAssertEqual(offers, 0)

        session.generation = 2
        editor.restore()
        for _ in 0..<500 where editor.openingReadOnly { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(editor.ready)
        XCTAssertTrue(editor.canvas.isUserInteractionEnabled)
        XCTAssertTrue(editor.canHandleQueuedOpen)
        XCTAssertEqual(offers, 1)
        XCTAssertEqual(editor.blocks.map(\.id), [last.id])
        XCTAssertEqual(editor.drawing.strokes.count, 1)
        XCTAssertEqual(try target.journalFiles(), files)
        XCTAssertEqual(try Data(contentsOf: target.url), original)
    }

    func testNewRevisionBetweenOpeningDecisionAndDecodeRejectsStaleReceipt() throws {
        try store.save(Board())
        let first = try store.journalFiles()
        XCTAssertTrue(first.fitsInlineBudget)
        let replacement = try store.save(Board(zoom: 2))
        XCTAssertThrowsError(try PagedOpening.complete(store, initial: first)) {
            XCTAssertTrue($0 is BoardStore.SaveConflict)
        }
        let (loaded, files) = try PagedOpening.complete(store)
        XCTAssertEqual(loaded.baseline, replacement)
        XCTAssertEqual(loaded.zoom, 2)
        XCTAssertEqual(files, try store.journalFiles())
    }

    func testOpeningSnapshotSeparatesRevisionChangeFromStableCorruptOrMissingData() throws {
        var revision = 1
        let snapshot = try PagedOpening.stableSnapshot(observe: { revision }, read: { "whole snapshot" })
        XCTAssertEqual(snapshot.0, "whole snapshot")
        XCTAssertEqual(snapshot.1, 1)

        XCTAssertThrowsError(try PagedOpening.stableSnapshot(observe: { revision }, read: {
            revision += 1
            return "too old to install"
        })) { XCTAssertTrue($0 is BoardStore.SaveConflict) }

        let corrupt = CocoaError(.fileReadCorruptFile), missing = CocoaError(.fileReadNoSuchFile)
        for error in [corrupt, missing] {
            XCTAssertThrowsError(try PagedOpening.stableSnapshot(observe: { revision }, read: { () throws -> String in
                throw error
            })) { XCTAssertEqual(($0 as? CocoaError)?.code, error.code) }
        }
        // If both happen, check the NEW snapshot, never the superseded one.
        // A real corruption error on the replacement will still be reported.
        XCTAssertThrowsError(try PagedOpening.stableSnapshot(observe: { revision }, read: { () throws -> String in
            revision += 1
            throw corrupt
        })) { XCTAssertTrue($0 is BoardStore.SaveConflict) }

        var budget = PagedOpening.CompleteReadBudget()
        XCTAssertFalse(budget.retry(after: corrupt))
        XCTAssertFalse(budget.retry(after: missing))
        XCTAssertFalse(budget.retry(after: CancellationError()))
        XCTAssertTrue(budget.retry(after: BoardStore.SaveConflict()))
        XCTAssertTrue(budget.retry(after: BoardStore.SaveConflict()))
        XCTAssertFalse(budget.retry(after: BoardStore.SaveConflict()))
    }

    func testOpeningWindowDoesNotPaintPartialViewportOrTreatReservedSheetAsWritable() {
        var pages = NotePages()
        pages.sheets = (0..<6).map { _ in .init() }
        let y = pages.frame(2).minY
        let inside = CGRect(x: 10, y: y + 30, width: 400, height: 500)
        XCTAssertEqual(pages.ownedSheetIndex(for: inside), 2)
        XCTAssertEqual(pages.coveredOpeningSheets(in: inside, resident: 1...3), [2])
        let wide = pages.frame(1).union(pages.frame(4))
        XCTAssertNil(pages.coveredOpeningSheets(in: wide, resident: 1...3))
        XCTAssertNil(pages.coveredOpeningSheets(in: wide, resident: 3...5))
        XCTAssertEqual(pages.coveredOpeningSheets(in: wide, resident: 1...4), [1, 2, 3, 4])
        let gutter = CGRect(x: 20, y: pages.frame(2).maxY + 2, width: 20, height: 4)
        XCTAssertNil(pages.ownedSheetIndex(for: gutter))
        XCTAssertNil(pages.coveredOpeningSheets(in: gutter, resident: 1...3))
        XCTAssertNil(pages.ownedSheetIndex(for: pages.frame(6).insetBy(dx: 40, dy: 40)))
        XCTAssertNil(pages.ownedSheetIndex(for: inside.offsetBy(dx: -11, dy: 0)))
    }

    @MainActor
    func testSharedV5AndColdPDFContinueThroughUntouchedCompleteEditorPath() throws {
        var target = try XCTUnwrap(store)
        target.bookID = UUID()
        let fm = FileManager.default
        try fm.createDirectory(at: target.assetFolder, withIntermediateDirectories: true)
        var pages = NotePages()
        pages.sheets = (0..<30).map { _ in .init() }
        let paper = CGRect(x: 0, y: 0, width: 200, height: 300)
        let data = UIGraphicsPDFRenderer(bounds: paper).pdfData { context in
            context.beginPage()
            ("cold PDF" as NSString).draw(at: CGPoint(x: 20, y: 20), withAttributes: [.font: UIFont.systemFont(ofSize: 16)])
        }
        let id = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let asset = target.assetFolder.appendingPathComponent(id)
        try data.write(to: asset, options: .atomic)
        let rect = paper.offsetBy(dx: 20, dy: pages.frame(29).minY + 40)
        let pdf = BoardBlock(kind: .pdf, frame: rect, data: data)
        let v4 = try BoardStore.encode(Board(center: CGPoint(x: 384, y: 500), blocks: [pdf], pages: pages))
        var v5 = try XCTUnwrap(PropertyListSerialization.propertyList(from: v4, options: [], format: nil)
            as? [String: Any])
        var blocks = try XCTUnwrap(v5["blocks"] as? [[String: Any]])
        blocks[0].removeValue(forKey: "data")
        v5["blocks"] = blocks
        v5["version"] = 5
        v5["assets"] = [pdf.id: id]
        let root = try PropertyListSerialization.data(fromPropertyList: v5, format: .binary, options: 0)
        try root.write(to: target.url, options: .atomic)

        let loaded = try target.load()
        XCTAssertTrue(loaded.hasSharedAssets)
        XCTAssertEqual(loaded.pages, pages)
        XCTAssertEqual(loaded.blocks.first?.id, pdf.id)
        XCTAssertEqual(loaded.blocks.first?.data, data)
        XCTAssertEqual(try BoardStore.readBackup(BoardStore.encode(loaded)).blocks.first?.data, data)
        XCTAssertEqual(try Data(contentsOf: target.url), root)
        XCTAssertEqual(try Data(contentsOf: asset), data)
    }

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
    func testMissingLibraryIndexDoesNotMaskOrphanedNotebooks() throws {
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root)
        try library.current.store.save(Board())
        try library.create(Board(zoom: 2), title: "Keep this notebook")
        let previous = library.current
        let index = root.appending(path: "Library.json")
        let backup = try Data(contentsOf: index)
        let notebook = try Data(contentsOf: previous.store.url)
        try FileManager.default.removeItem(at: index)

        let reopened = Library(root: root)
        XCTAssertTrue(reopened.books.isEmpty)
        XCTAssertNotNil(reopened.problem)
        XCTAssertFalse(FileManager.default.fileExists(atPath: index.path))
        XCTAssertEqual(try Data(contentsOf: previous.store.url), notebook)

        try backup.write(to: index)
        try reopened.activate(subject: "")
        XCTAssertEqual(reopened.current.id, previous.id)
        XCTAssertEqual(try reopened.current.store.load().zoom, 2)
    }

    @MainActor
    func testIndexlessRescueListsOnlyCanonicalLocalHistoryAndKeepsIdenticalNamesDistinct() async throws {
        let fm = FileManager.default, root = store.url.deletingLastPathComponent()
        let library = Library(root: root)
        let first = UUID(), second = UUID()
        let file = "123_manual_" + UUID().uuidString + ".mwpk"
        let history = root.appending(path: "History")
        let one = history.appending(path: first.uuidString), two = history.appending(path: second.uuidString)
        for dir in [one, two] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        let bytes1 = try BoardStore.encode(Board(zoom: 1.5)), bytes2 = try BoardStore.encode(Board(zoom: 2))
        try bytes1.write(to: one.appending(path: file))
        try bytes2.write(to: two.appending(path: file))
        try bytes1.write(to: root.appending(path: UUID().uuidString + ".mwpk"))
        try bytes1.write(to: one.appending(path: "999_tmp_" + UUID().uuidString + ".mwpk"))
        try fm.createSymbolicLink(at: history.appending(path: UUID().uuidString), withDestinationURL: two)
        try fm.createSymbolicLink(at: one.appending(path: "456_auto_" + UUID().uuidString + ".mwpk"),
                                  withDestinationURL: two.appending(path: file))

        // A real account can have history too; a guest rescue must not see it.
        try library.activate(subject: "other")
        try library.snapshotHistory(reason: "manual", scene: Board(zoom: 3))
        let index = root.appending(path: "Library.json")
        try fm.removeItem(at: index)
        let reopened = Library(root: root)
        let entries = try await reopened.recoveryEntries(for: "")
        XCTAssertEqual(Set(entries.map(\.book)), [first, second])
        XCTAssertEqual(Set(entries.map(\.id)).count, 2)
        let entry = try XCTUnwrap(entries.first { $0.book == second })
        let recovered = try await reopened.recoveryCopy(entry, for: "")
        XCTAssertEqual(recovered, bytes2)
        XCTAssertFalse(fm.fileExists(atPath: index.path))
        XCTAssertEqual(try Data(contentsOf: one.appending(path: file)), bytes1)
        XCTAssertEqual(try Data(contentsOf: two.appending(path: file)), bytes2)
        try reopened.activate(subject: "other")
        do { _ = try await reopened.recoveryCopy(entry, for: ""); XCTFail("Stale guest ticket") }
        catch { XCTAssertEqual((error as NSError).code, CocoaError.Code.fileReadNoPermission.rawValue) }
    }

    @MainActor
    func testCorruptAccountShelfRequiresItsOwnScopeAndAnIndependentlyReadableCopy() async throws {
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root)
        try library.activate(subject: "owner")
        let book = library.current
        try library.snapshotHistory(reason: "manual", scene: Board(zoom: 2, inkGroups: ["test": "group"]))
        let folder = book.directory.appending(path: "History").appending(path: book.id.uuidString)
        let bad = folder.appending(path: "1_auto_" + UUID().uuidString + ".mwpk")
        let corrupt = Data([0x42])
        try corrupt.write(to: bad)
        let index = book.directory.appending(path: "Library.json")
        try library.activate(subject: "")
        try corrupt.write(to: index)
        XCTAssertThrowsError(try library.activate(subject: "owner"))
        let owner = Library.key("owner")
        XCTAssertEqual(library.failedWorkspace, owner)
        do { _ = try await library.recoveryEntries(for: ""); XCTFail("Wrong workspace") }
        catch { XCTAssertEqual((error as NSError).code, CocoaError.Code.fileReadNoPermission.rawValue) }
        let entries = try await library.recoveryEntries(for: owner)
        XCTAssertEqual(entries.count, 2)
        let broken = try XCTUnwrap(entries.first { $0.date.timeIntervalSince1970 < 1 })
        do { _ = try await library.recoveryCopy(broken, for: owner); XCTFail("Unreadable backup") }
        catch { /* Kept for later; never exported or repaired in place. */ }
        let good = try XCTUnwrap(entries.first { $0.id != broken.id })
        let cancel = Task { @MainActor in try await library.recoveryCopy(good, for: owner) }
        cancel.cancel()
        do { _ = try await cancel.value; XCTFail("Cancelled selection") } catch is CancellationError { }
        let copy = try await library.recoveryCopy(good, for: owner)
        XCTAssertEqual(try BoardStore.readBackup(copy).inkGroups, ["test": "group"])
        XCTAssertEqual(try Data(contentsOf: index), corrupt)
        XCTAssertEqual(try Data(contentsOf: bad), corrupt)
        XCTAssertEqual(library.workspace, "")
        XCTAssertFalse(library.books.contains(book))
    }

    @MainActor
    func testNotabilityImportsEditableInkAndKeepsPreviousRevision() throws {
        // Same two-point curve as the web import test, wrapped in a .note ZIP.
        let data = try XCTUnwrap(Data(base64Encoded: "UEsDBBQAAAAAACZejV08LxatpQAAAKUAAAAWAAAAR2VvbWV0cnkvU2Vzc2lvbi5wbGlzdGJwbGlzdDAw0QECWCRvYmplY3RzoQPUBAUGBwgJCgtcY3VydmVzY29sb3JzXxAPY3VydmVzbnVtcG9pbnRzXGN1cnZlc3BvaW50c1tjdXJ2ZXN3aWR0aEQyHhT/RAIAAABPEBAAAEBBAACIQQAA4EEAAAxCRAAAQEAICxQWHyw+S1dcYXQAAAAAAAABAQAAAAAAAAAMAAAAAAAAAAAAAAAAAAAAeVBLAQIUAxQAAAAAACZejV08LxatpQAAAKUAAAAWAAAAAAAAAAAAAACAAQAAAABHZW9tZXRyeS9TZXNzaW9uLnBsaXN0UEsFBgAAAAABAAEARAAAANkAAAAAAA=="))
        let board = try Notability.board(data, name: "Geometry.NOTE")
        XCTAssertEqual(board.drawing.strokes.count, 1)
        XCTAssertEqual(board.drawing.strokes.first?.path.count, 2)
        XCTAssertThrowsError(try Notability.board(Data("broken".utf8), name: "Broken.note"))
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root)
        let first = library.current.id
        try library.importNote(board, title: "Geometry", source: "note:1")
        try library.importNote(board, title: "Geometry", source: "note:1")
        XCTAssertEqual(library.books.count, 2)
        XCTAssertEqual(library.current.id, first)
        let reopened = Library(root: root)
        try reopened.importNote(board, title: "Geometry", source: "note:1")
        try reopened.importNote(board, title: "Geometry", source: "note:2")
        XCTAssertEqual(reopened.books.count, 3)
        XCTAssertEqual(reopened.books.compactMap(\.notabilitySource).sorted(), ["note:1", "note:2"])
        let pdf = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 220, height: 320)).pdfData { $0.beginPage() }
        let document = try Notability.board(pdf, name: "Lecture.pdf")
        XCTAssertEqual(document.blocks.first?.data, pdf)
        XCTAssertEqual(document.blocks.first?.pdfSizes?.count, 1)
    }

    @MainActor
    func testAutomaticLocalTitleRespectsManualTitlesAndWorkspace() throws {
        let library = Library(root: store.url.deletingLastPathComponent())
        try library.create(Board(), title: "")
        let bookID = library.current.id
        let block = BoardBlock(kind: .text, title: "文字", text: " 几何方法\n第二行")
        try library.nameIfNeeded([block], id: UUID())
        XCTAssertTrue(library.current.waitingForName == true)
        try library.nameIfNeeded([block], id: bookID)
        XCTAssertEqual(library.current.name, "几何方法")
        try library.rename("手动名称")
        try library.nameIfNeeded([block], id: bookID)
        XCTAssertEqual(library.current.name, "手动名称")
    }

    override func setUp() {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        store = BoardStore(url: directory.appending(path: "test.mwpk"))
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: store.url.deletingLastPathComponent())
    }

    private func sample() -> PKDrawing {
        let points = (0..<12).map { index in
            PKStrokePoint(location: CGPoint(x: 4080 + index, y: 4100),
                          timeOffset: Double(index) / 120, size: CGSize(width: 3, height: 3),
                          opacity: 1, force: 0.6, azimuth: 0, altitude: .pi / 2)
        }
        let path = PKStrokePath(controlPoints: points, creationDate: Date())
        return PKDrawing(strokes: [PKStroke(ink: PKInk(.pen, color: .black), path: path)])
    }

    private func shelfBook() -> Notebook {
        Notebook(id: UUID(), name: "Synthetic", filename: store.url.lastPathComponent,
                 directory: store.url.deletingLastPathComponent())
    }

    func testShelfUsesFirstNotebookPageInsteadOfSavedScroll() async throws {
        let book = shelfBook()
        let worker = ShelfThumbnailWorker()
        var note = Board.notebook()
        note.pages?.sheets.append(.init())
        let y = NotePages.pitch + 60
        note.center = CGPoint(x: 120, y: y)
        let text = BoardBlock(kind: .text, frame: CGRect(x: 8, y: y, width: 200, height: 80), text: "Second page")
        note.blocks = [text]
        try store.save(note)
        let noCover = try await worker.image(for: book, dark: false)
        XCTAssertNil(noCover)
        note.blocks[0].frame.origin.y = 60
        try store.save(note)
        let newCover = try await worker.image(for: book, dark: false)
        let cover = try XCTUnwrap(newCover)
        XCTAssertLessThan(cover.size.width, cover.size.height)
        XCTAssertLessThanOrEqual(cover.size.height, 336)
    }

    func testShelfCarriesOnlyCertifiedBlankFirstPageAcrossLaterPageInk() async throws {
        let book = shelfBook(), worker = ShelfThumbnailWorker()
        var board = Board.notebook()
        var pages = try XCTUnwrap(board.pages)
        pages.sheets.append(contentsOf: (1..<20).map { _ in NotePages.Sheet() })
        board.pages = pages
        let base = try store.save(board), initial = try store.journalFiles()
        var witness: CGRect?
        let first = try ShelfCheckpoint.image(store, version: BoardFileVersion(book), dark: false) { witness = $0 }
        XCTAssertNil(first)
        XCTAssertEqual(witness, pages.frame(0))
        let old = try await worker.image(for: book, dark: false)
        XCTAssertNil(old)

        let session = UUID()
        func stroke(on index: Int) -> PKStroke {
            var ink = sample().strokes[0]
            let center = ink.renderBounds
            ink.transform = CGAffineTransform(translationX: pages.frame(index).midX - center.midX,
                                              y: pages.frame(index).midY - center.midY)
            return ink
        }
        func append(_ all: [PKStroke], new: PKStroke, previous: BoardStore.JournalFiles,
                    sequence: Int) throws -> NotebookChangeSet {
            try store.saveSuffix(all, zoom: 1, center: .zero, base: base, expected: previous)
            let next = try store.journalFiles()
            let region = try XCTUnwrap(NotebookChangeSet.Region.make([new.renderBounds], pages: pages))
            return .init(notebookID: book.id, url: store.url, session: session, sequence: sequence,
                         previousCheckpoint: base, contentRevision: sequence, commit:
                         .init(before: previous, after: next, checkpoint: base, scope: .appendedInk(region), center: .zero))
        }
        let last = stroke(on: 19), front = stroke(on: 0)
        let far = try append([last], new: last, previous: initial, sequence: 1)
        NotebookChangeSet.Ledger.shared.publish([far], at: store.url)
        let stillBlank = try await worker.image(for: book, dark: false)
        XCTAssertNil(stillBlank)
        let near = try append([last, front], new: front, previous: try XCTUnwrap(far.commit.after), sequence: 2)
        NotebookChangeSet.Ledger.shared.publish([far, near], at: store.url)
        let changed = try await worker.image(for: book, dark: false)
        XCTAssertNotNil(changed)
        var renamed = book
        renamed.name = "Different title"
        let same = try await worker.image(for: renamed, dark: false)
        XCTAssertTrue(try XCTUnwrap(changed) === XCTUnwrap(same))
    }

    func testShelfTracksJournalInkAndItsViewportWithoutOpeningAnEditor() async throws {
        let book = shelfBook(), worker = ShelfThumbnailWorker()
        let base = try store.save(Board(center: .zero))
        let empty = try await worker.image(for: book, dark: false)
        XCTAssertNil(empty)
        let center = CGPoint(x: 4086, y: 4100)
        try store.saveSuffix(sample().strokes, zoom: 2, center: center, base: base)
        let ink = try await worker.image(for: book, dark: false)
        XCTAssertNotNil(ink)
        try store.saveSuffix([], zoom: 1, center: .zero, base: UUID())
        let unrelated = try await worker.image(for: book, dark: false)
        XCTAssertNil(unrelated, "A suffix from another base must not provide the cover.")
    }

    func testShelfSkipsAudioAndRejectsLinkedCheckpoint() async throws {
        let book = shelfBook(), worker = ShelfThumbnailWorker()
        let tone = Data([0, 0, 0, 24]) + Data("ftypM4A ".utf8) + Data(repeating: 7, count: 2048)
        let recording = Recording(clips: [.init(duration: 1, audio: tone)])
        let area = CGRect(x: 4050, y: 4040, width: 260, height: 100)
        var board = Board(blocks: [BoardBlock(kind: .recording, frame: area, recording: recording)])
        try store.save(board)
        let hidden = try await worker.image(for: book, dark: false)
        XCTAssertNil(hidden)
        board.blocks += [BoardBlock(kind: .text, frame: area, text: "Saved note")]
        try store.save(board)
        try FileManager.default.removeItem(at: store.url.appendingPathExtension("audio"))
        let text = try await worker.image(for: book, dark: false)
        XCTAssertNotNil(text, "The preview must not even need the recording sidecar.")
        let link = store.url.deletingLastPathComponent().appending(path: "link.mwpk")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: store.url)
        var linked = book
        linked.filename = link.lastPathComponent
        do {
            _ = try await worker.image(for: linked, dark: false)
            XCTFail("A shelf preview must not follow a linked checkpoint.")
        } catch {}
    }

    func testShelfNeverExtractsCopyRestrictedPDF() async throws {
        let book = shelfBook(), worker = ShelfThumbnailWorker()
        let bounds = CGRect(x: 0, y: 0, width: 200, height: 280)
        func pdf(_ copy: Bool) -> Data {
            let format = UIGraphicsPDFRendererFormat()
            if !copy { format.documentInfo = [kCGPDFContextOwnerPassword as String: "fixture",
                                                kCGPDFContextAllowsCopying as String: false] }
            return UIGraphicsPDFRenderer(bounds: bounds, format: format).pdfData { renderer in
                renderer.beginPage()
                ("Study" as NSString).draw(at: .zero, withAttributes: [.font: UIFont.systemFont(ofSize: 16)])
            }
        }
        var note = Board.notebook()
        note.blocks = [BoardBlock(kind: .pdf, frame: bounds, data: pdf(false), pdfSizes: [bounds.size])]
        try store.save(note)
        let protected = try await worker.image(for: book, dark: false)
        XCTAssertNil(protected)
        var witness: CGRect?
        _ = try ShelfCheckpoint.image(store, version: BoardFileVersion(book), dark: false) { witness = $0 }
        XCTAssertNil(witness, "A restricted PDF is not a proven blank first page.")
        note.blocks[0].data = pdf(true)
        try store.save(note)
        let allowed = try await worker.image(for: book, dark: false)
        XCTAssertNotNil(allowed)
    }

    func testShelfAppearanceAndOversizedCheckpointNeverReuseOldImage() async throws {
        let book = shelfBook(), worker = ShelfThumbnailWorker()
        try store.save(Board(drawing: sample(), paper: .dots))
        let day = try await worker.image(for: book, dark: false)
        let night = try await worker.image(for: book, dark: true)
        XCTAssertNotEqual(try XCTUnwrap(day?.pngData()), try XCTUnwrap(night?.pngData()))
        let file = try FileHandle(forWritingTo: store.url)
        try file.truncate(atOffset: UInt64(ShelfCheckpoint.baseLimit + 1))
        try file.close()
        let tooLarge = try await worker.image(for: book, dark: true)
        XCTAssertNil(tooLarge)
    }

    @MainActor
    func testLegacyRecoveryPairStillRestoresAsACopy() throws {
        let library = Library(root: store.url.deletingLastPathComponent())
        let book = library.current
        let checkpoint = try book.store.save(Board(drawing: sample()))
        try book.store.saveSuffix(sample().strokes, zoom: 2, center: .zero, base: checkpoint)
        let legacy = book.store.previousURL
        try FileManager.default.copyItem(at: book.store.url, to: legacy)
        try FileManager.default.copyItem(at: book.store.url.appendingPathExtension("ink"),
                                         to: legacy.appendingPathExtension("ink"))
        try library.recoverPrevious(book)
        XCTAssertNotEqual(book.id, library.current.id)
        XCTAssertEqual(try library.current.store.load().drawing.strokes.count, 2)
    }

    @MainActor
    func testUnpublishedRecoverySlotCannotReplaceCompletePriorRevision() throws {
        let library = Library(root: store.url.deletingLastPathComponent())
        let book = library.current
        let original = try book.store.save(Board(drawing: sample()))
        try book.store.saveSuffix(sample().strokes, zoom: 2, center: .zero, base: original)
        try book.store.save(Board(zoom: 3))
        let marker = book.store.previousURL.appendingPathExtension("slot")
        let published = try XCTUnwrap(Data(contentsOf: marker).first)
        XCTAssertEqual(published & 2, 2) // The published recovery generation requires its ink journal.
        let inactive = book.store.previousURL.appendingPathExtension((published & 1) == 0 ? "1" : "0")
        // Process killed after staging a base but before linking its tail and swapping the pointer.
        try FileManager.default.linkItem(at: book.store.url, to: inactive)
        XCTAssertEqual(try book.store.load().zoom, 3)
        // Even a fully prepared predecessor and manifest must not supersede
        // the old recovery pair when the corresponding live write never commits.
        try Data([((published & 1) == 0 ? 1 : 0)]).write(to: marker.appendingPathExtension("stage"), options: .atomic)
        try library.recoverPrevious(book)
        let copy = try library.current.store.load()
        XCTAssertEqual(copy.zoom, 2)
        XCTAssertEqual(copy.drawing.strokes.count, 2)
        XCTAssertEqual(try book.store.load().zoom, 3)
    }

    @MainActor
    func testPublishedRecoveryWithMissingRequiredInkFailsClosed() throws {
        let library = Library(root: store.url.deletingLastPathComponent())
        let book = library.current
        let id = try book.store.save(Board(drawing: sample()))
        try book.store.saveSuffix(sample().strokes, zoom: 2, center: .zero, base: id)
        try book.store.save(Board(zoom: 4))
        let bits = try XCTUnwrap(Data(contentsOf: book.store.previousURL.appendingPathExtension("slot")).first)
        let active = book.store.previousURL.appendingPathExtension(String(bits & 1))
        try FileManager.default.removeItem(at: active.appendingPathExtension("ink"))
        XCTAssertThrowsError(try library.recoverPrevious(book))
        XCTAssertEqual(library.current.id, book.id)
        XCTAssertEqual(try book.store.load().zoom, 4)
    }

    @MainActor
    func testLateDriveInstallCannotAcknowledgeOrOverwriteAChangedJournal() throws {
        let library = Library(root: store.url.deletingLastPathComponent())
        try library.activate(subject: "revision-fixture")
        let book = library.current
        let (base, before) = try book.store.saveRevision(Board(drawing: sample()))
        let local = try book.store.saveSuffix(sample().strokes, zoom: 3, center: .zero, base: base, expected: before)
        let canvasBefore = library.canvasID
        XCTAssertThrowsError(try library.installSync(Board(zoom: 5), title: "Stale", expected: book,
                                                     reason: "merge", replacing: before)) {
            XCTAssertTrue($0 is BoardStore.SaveConflict)
        }
        XCTAssertEqual(library.canvasID, canvasBefore)
        XCTAssertEqual(library.current.name, book.name)
        XCTAssertEqual(try book.store.journalFiles(), local)
        XCTAssertEqual(try book.store.load().drawing.strokes.count, 2)
        XCTAssertTrue(try library.revisions().isEmpty)
    }

    func testLateSaveReceiptNeverAdoptsAnotherWritersCheckpoint() throws {
        let old = try store.saveRevision(Board(zoom: 2))
        let next = try store.saveRevision(Board(zoom: 3), expected: old.files)
        XCTAssertNotEqual(old.files, next.files)
        XCTAssertThrowsError(try store.saveRevision(Board(zoom: 4), expected: old.files)) {
            XCTAssertTrue($0 is BoardStore.SaveConflict)
        }
        XCTAssertEqual(try store.journalFiles(), next.files)
        XCTAssertEqual(try store.load().zoom, 3)
    }

    func testTwoWritersFromOneObservedRevisionHaveOnlyOneWinner() async throws {
        let destination = try XCTUnwrap(store)
        let observed = try destination.saveRevision(Board()).files
        let winners = try await withThrowingTaskGroup(of: CGFloat?.self) { group in
            for zoom in [CGFloat(2), CGFloat(3)] {
                group.addTask {
                    do {
                        _ = try destination.saveRevision(Board(zoom: zoom), expected: observed)
                        return zoom
                    } catch is BoardStore.SaveConflict { return nil }
                }
            }
            var accepted: [CGFloat] = []
            for try await result in group { if let result { accepted.append(result) } }
            return accepted
        }
        XCTAssertEqual(winners.count, 1)
        XCTAssertEqual(try destination.load().zoom, try XCTUnwrap(winners.first))
    }

    func testFirstOpenThenSaveAndReopen() throws {
        XCTAssertTrue(try store.load().drawing.strokes.isEmpty)
        try store.save(Board(drawing: sample(), zoom: 2, center: CGPoint(x: 2048, y: 2000)))
        let loaded = try store.load()
        XCTAssertEqual(loaded.drawing.strokes.count, 1)
        XCTAssertEqual(loaded.drawing.strokes.first?.path.count, 12)
        XCTAssertEqual(loaded.zoom, 2)
        XCTAssertEqual(loaded.offset(in: CGSize(width: 800, height: 600)), CGPoint(x: 3696, y: 3700))
        try store.save(Board())
        XCTAssertTrue(try store.load().drawing.strokes.isEmpty)
    }

}

// MARK: - Experimental NotebookChunkLab (independent of production history recovery)
extension BoardTests {
    func testChunkLabRetainsUnchangedInkAndLeavesBaseAndJournalUntouched() async throws {
        let root = store.url.deletingLastPathComponent()
        let id = UUID()
        let book = Notebook(id: id, name: "Trial", filename: id.uuidString + ".mwpk", directory: root)
        let cache = root.appending(path: "isolated-cache")
        let mark = try XCTUnwrap(sample().strokes.first)
        let base = try book.store.save(Board(drawing: PKDrawing(strokes: Array(repeating: mark, count: 128))),
                                       sharePDF: false)
        try book.store.saveSuffix([mark], zoom: 2, center: .zero, base: base)
        let checkpoint = try Data(contentsOf: book.store.url)
        let journalURL = book.store.url.appendingPathExtension("ink")
        let journal = try Data(contentsOf: journalURL)
        let first = try await NotebookChunkLab().capture(book: book, scope: "", root: cache)
        XCTAssertEqual(first.inkChunks, 3)
        let again = try await NotebookChunkLab().capture(book: book, scope: "", root: cache)
        XCTAssertGreaterThanOrEqual(again.reused, 3)
        XCTAssertEqual(try Data(contentsOf: book.store.url), checkpoint)
        XCTAssertEqual(try Data(contentsOf: journalURL), journal)
        XCTAssertEqual(try book.store.load().drawing.strokes.count, 129)
    }

    func testRevisionHistoryReopensSharesInkPrunesAndReturnsTheRequestedVersion() async throws {
        let root = store.url.deletingLastPathComponent()
        let id = UUID()
        let book = Notebook(id: id, name: "Synthetic", filename: id.uuidString + ".mwpk", directory: root)
        let cache = root.appending(path: "synthetic-history")
        let ink = try XCTUnwrap(sample().strokes.first)
        var captures: [NotebookChunkLab.Summary] = []
        for index in 1...4 {
            let board = Board(drawing: PKDrawing(strokes: Array(repeating: ink, count: 64 + index)), zoom: CGFloat(index))
            try book.store.save(board, sharePDF: false)
            let item = try await NotebookChunkLab().capture(book: book, scope: "", root: cache)
            captures.append(item)
            XCTAssertEqual(item.retained, min(index, 3))
            if index > 1 { XCTAssertGreaterThanOrEqual(item.reused, 1) }
        }
        let unchanged = try await NotebookChunkLab().capture(book: book, scope: "", root: cache)
        XCTAssertEqual(unchanged.written, 0)
        XCTAssertEqual(unchanged.revision, captures[3].revision)
        let versions = try await NotebookChunkLab().revisions(book: book, scope: "", root: cache)
        XCTAssertEqual(versions, captures.suffix(3).reversed().map(\.revision))
        for index in 1...3 {
            let data = try await NotebookChunkLab().portableRevision(captures[index].revision, book: book, scope: "", root: cache)
            let result = try BoardStore.readBackup(data)
            XCTAssertEqual(result.drawing.strokes.count, 65 + index)
            XCTAssertEqual(result.zoom, CGFloat(index + 1))
        }
        do {
            _ = try await NotebookChunkLab().portableRevision(captures[0].revision, book: book, scope: "", root: cache)
            XCTFail("A pruned revision must not return the newest notebook")
        } catch NotebookChunkLab.Failure.invalid {}
        XCTAssertEqual(try book.store.load().drawing.strokes.count, 68)
    }

    func testAttachmentLivesUntilLastRetainedManifestDropsIt() async throws {
        let root = store.url.deletingLastPathComponent()
        let id = UUID()
        let book = Notebook(id: id, name: "Resource GC", filename: id.uuidString + ".mwpk", directory: root)
        let cache = root.appending(path: "synthetic-resources")
        let bytes = Data([0x6d, 0x77, 0x70, 0x6b, 0xa2])
        let image = BoardBlock(kind: .image, data: bytes, thumbnail: bytes)
        var first: NotebookChunkLab.Revision?
        for index in 1...4 {
            let blocks = index == 1 ? [image] : []
            try book.store.save(Board(zoom: CGFloat(index), blocks: blocks), sharePDF: false)
            let item = try await NotebookChunkLab().capture(book: book, scope: "", root: cache)
            if index == 1 { first = item.revision }
            let parent = cache.appending(path: "MWRevisionShadow-v2")
            let dir = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil).first)
            // Exact payload, counted in the immutable store (not occurrence count in a manifest).
            func copies() throws -> Int {
                var db: OpaquePointer?
                var query: OpaquePointer?
                defer { if let query { sqlite3_finalize(query) }; if let db { sqlite3_close(db) } }
                guard sqlite3_open_v2(dir.appending(path: "chunks.sqlite").path, &db,
                                      SQLITE_OPEN_READONLY | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK,
                      sqlite3_prepare_v2(db, "SELECT count(*) FROM chunk WHERE payload=X'6d77706ba2'", -1, &query, nil) == SQLITE_OK,
                      sqlite3_step(query) == SQLITE_ROW else { throw CocoaError(.fileReadCorruptFile) }
                return Int(sqlite3_column_int(query, 0))
            }
            XCTAssertEqual(try copies(), index < 4 ? 1 : 0)
            if index == 3 {
                let receipt = try XCTUnwrap(first)
                let data = try await NotebookChunkLab().portableRevision(receipt, book: book, scope: "", root: cache)
                XCTAssertEqual(try BoardStore.readBackup(data).blocks, [image])
            }
        }
    }

    func testFailedRevisionCollectionRollsBackPruneAndNeverTouchesSource() async throws {
        let root = store.url.deletingLastPathComponent()
        let id = UUID()
        let book = Notebook(id: id, name: "Fault injection", filename: id.uuidString + ".mwpk", directory: root)
        let cache = root.appending(path: "synthetic-failure")
        var saved: [NotebookChunkLab.Revision] = []
        for zoom in 1...3 {
            try book.store.save(Board(zoom: CGFloat(zoom)), sharePDF: false)
            let sample = try await NotebookChunkLab().capture(book: book, scope: "", root: cache)
            saved.append(sample.revision)
        }
        // Inject a synthetic failure *after* pruning the oldest revision, not
        // at admission. The candidate, its blobs and the prune must roll back.
        let parent = cache.appending(path: "MWRevisionShadow-v2")
        let dir = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil).first)
        let url = dir.appending(path: "chunks.sqlite")
        func interruptGC() throws {
            var db: OpaquePointer?
            defer { if let db { sqlite3_close(db) } }
            guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK,
                  sqlite3_exec(db, "CREATE TRIGGER synthetic BEFORE DELETE ON chunk BEGIN SELECT RAISE(ABORT,'synthetic'); END",
                               nil, nil, nil) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
        }
        try interruptGC()
        try book.store.save(Board(zoom: 4), sharePDF: false)
        let canonical = try Data(contentsOf: book.store.url)
        do {
            _ = try await NotebookChunkLab().capture(book: book, scope: "", root: cache)
            XCTFail("Expected staged GC to fail")
        } catch NotebookChunkLab.Failure.database {}
        let retained = try await NotebookChunkLab().revisions(book: book, scope: "", root: cache)
        XCTAssertEqual(retained, Array(saved.reversed()))
        let oldest = try await NotebookChunkLab().portableRevision(saved[0], book: book, scope: "", root: cache)
        XCTAssertEqual(try BoardStore.readBackup(oldest).zoom, 1)
        XCTAssertEqual(try Data(contentsOf: book.store.url), canonical)
    }

    func testChunkLabRejectsWrongWorkspaceAndPrivateExternalAudio() async throws {
        let root = store.url.deletingLastPathComponent()
        let id = UUID()
        let book = Notebook(id: id, name: "Trial", filename: id.uuidString + ".mwpk", directory: root)
        let cache = root.appending(path: "isolated-cache")
        let bytes = Data([0, 0, 0, 24]) + Data("ftypM4A ".utf8) + Data(repeating: 77, count: 4096)
        let clip = Recording.Clip(duration: 1, audio: bytes)
        try book.store.save(Board(blocks: [.init(kind: .recording, recording: Recording(clips: [clip]))]), sharePDF: false)
        let original = try Data(contentsOf: book.store.url)
        for key in ["", String(repeating: "a", count: 64)] {
            do {
                _ = try await NotebookChunkLab().capture(book: book, scope: key, root: cache)
                XCTFail("External clips and mismatched workspace IDs must not be mirrored")
            } catch { /* expected: fail before opening the database */ }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.path))
        XCTAssertEqual(try Data(contentsOf: book.store.url), original)
        XCTAssertEqual(try book.store.load().blocks.first?.recording?.clips.first?.audio, bytes)
    }

}

extension BoardTests {
    func testClampAtBoardEdges() {
        let board = Board(zoom: 0.25, center: CGPoint(x: -500, y: 9000))
        XCTAssertEqual(board.offset(in: CGSize(width: 800, height: 600)), CGPoint(x: 0, y: 1448))
    }

    @MainActor
    private func openBoard() -> CanvasController {
        let controller = CanvasController(store: store)
        controller.view.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        return controller
    }

    @MainActor
    private func canvasEditor(in board: CanvasController, window: UIWindow) throws -> UITextView {
        // The real UIKit editor is the child of the board's per-session undo host.
        // Do not search other windows, fall back to a different text input, or accept duplicates.
        let matches = board.view.subviews.flatMap(\.subviews).compactMap { $0 as? UITextView }
            .filter { $0.accessibilityIdentifier == "canvas-editor" }
        let input = try XCTUnwrap(matches.count == 1 ? matches.first : nil, "Expected one inline canvas editor.")
        let host = try XCTUnwrap(input.superview)
        XCTAssertTrue(host.superview === board.view)
        XCTAssertTrue(board.view.window === window && input.window === window)
        return input
    }

    @MainActor
    func testNativeCommandUndoAndRedoStayInTheActiveInlineEditor() async throws {
        try store.save(Board.notebook())
        let board = openBoard()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let prior = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = board
        window.makeKeyAndVisible()
        defer { window.isHidden = true; prior?.makeKey() }
        window.layoutIfNeeded()
        board.instrument = .text
        let page = try XCTUnwrap(board.pages).frame(0)
        board.beginCanvasText(at: CGPoint(x: page.midX, y: page.midY))
        let input = try canvasEditor(in: board, window: window)
        let editorHistory = try XCTUnwrap(input.undoManager)
        let notebook = try XCTUnwrap(board.undoManager)
        XCTAssertFalse(editorHistory === notebook)
        XCTAssertTrue(input.isFirstResponder)
        let original = input.text
        input.insertText("x")
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { done.resume() }
        }
        XCTAssertEqual(input.text, "x")
        XCTAssertTrue(editorHistory.canUndo)
        func dispatch(_ modifiers: UIKeyModifierFlags) throws {
            let command = try XCTUnwrap(input.keyCommands?.first {
                $0.input == "z" && $0.modifierFlags == modifiers && $0.wantsPriorityOverSystemBehavior
            })
            // Nil target starts at the current responder, exactly as a keyboard action does.
            let action = try XCTUnwrap(command.action)
            XCTAssertTrue(UIApplication.shared.sendAction(action, to: nil, from: command, for: nil))
            XCTAssertTrue(input.isFirstResponder)
            XCTAssertFalse(notebook.canUndo || notebook.canRedo)
        }
        try dispatch(.command)
        XCTAssertEqual(input.text, original)
        XCTAssertTrue(editorHistory.canRedo)
        try dispatch([.command, .shift])
        XCTAssertEqual(input.text, "x")
        board.finishCanvasText()
        XCTAssertEqual(board.blocks.map(\.text), ["x"])
        board.undo()
        XCTAssertTrue(board.blocks.isEmpty)
    }

    @MainActor
    func testCanvasTypingCheckpointsOneBlockAndOneUndo() throws {
        let board = openBoard()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let prior = scene.windows.first(where: { $0.isKeyWindow })
        let window = UIWindow(windowScene: scene)
        window.rootViewController = board
        window.makeKeyAndVisible()
        defer { window.isHidden = true; prior?.makeKey() }
        window.layoutIfNeeded()
        let p = board.boardCenter
        let notebookUndo = try XCTUnwrap(board.undoManager)
        let windowUndo = try XCTUnwrap(window.undoManager)
        board.instrument = .text
        func editor() throws -> UITextView {
            let input = try canvasEditor(in: board, window: window)
            let editingUndo = try XCTUnwrap(input.undoManager)
            XCTAssertFalse(editingUndo === notebookUndo)
            XCTAssertFalse(editingUndo === windowUndo)
            return input
        }
        func type(_ text: String, into input: UITextView) {
            input.text = text
            input.delegate?.textViewDidChange?(input)
        }
        board.beginCanvasText(at: p)
        board.finishCanvasText()
        XCTAssertTrue(board.blocks.isEmpty)
        board.beginCanvasText(at: p)
        let input = try editor()
        XCTAssertTrue(input.isFirstResponder)
        XCTAssertFalse(board.canvas.canBecomeFirstResponder)
        board.viewDidAppear(false)
        XCTAssertTrue(input.isFirstResponder)
        let firstEditingUndo = try XCTUnwrap(input.undoManager)
        type("第一行", into: input)
        board.save() // a synchronous navigation/save checkpoint need not dismiss the keyboard
        let first = try XCTUnwrap(store.load().blocks.first)
        XCTAssertEqual(first.text, "第一行")
        type("第一行\nsecond", into: input)
        XCTAssertFalse(notebookUndo.canUndo, "Editing and checkpointing must not add a notebook undo before committing.")
        board.instrument = .pen
        board.save()
        let saved = try XCTUnwrap(store.load().blocks.first)
        XCTAssertEqual(saved.id, first.id)
        XCTAssertEqual(saved.text, "第一行\nsecond")
        XCTAssertFalse(board.typingOnCanvas)
        board.undo()
        XCTAssertTrue(board.blocks.isEmpty)
        board.redo()
        XCTAssertEqual(board.blocks.first, saved)
        board.beginCanvasText(saved, existing: true)
        let reopened = try editor()
        XCTAssertTrue(reopened.isFirstResponder)
        XCTAssertFalse(try XCTUnwrap(reopened.undoManager) === firstEditingUndo)
        XCTAssertTrue(board.undoManager === notebookUndo)
        type("temporary", into: reopened)
        board.save()
        board.finishCanvasText(cancel: true)
        board.save()
        XCTAssertEqual(try store.load().blocks.first, saved)
        board.undo() // Escape, even after a durable checkpoint, did not consume an undo slot.
        XCTAssertTrue(board.blocks.isEmpty)
        board.redo()
        XCTAssertEqual(board.blocks.first, saved)
    }

    @MainActor
    func testCanvasTypingPresentationOnlyUsesReadableInkAndSeparatesDockedKeyboard() {
        let dark = Paper.dark.background
        let light = Paper(pattern: .blank, tone: .white).background
        let savedInk = UIColor(inkHex: "#282828")
        XCTAssertTrue(CanvasController.canvasTypingInk(savedInk, on: dark).isEqual(UIColor.white))
        XCTAssertTrue(CanvasController.canvasTypingInk(.white, on: light).isEqual(UIColor.black))
        XCTAssertTrue(CanvasController.canvasTypingInk(savedInk, on: light).isEqual(savedInk))
        let viewport = CGRect(x: 0, y: 0, width: 800, height: 700)
        let dock = CGRect(x: 0, y: 500, width: 800, height: 200)
        XCTAssertEqual(CanvasController.canvasHorizontalCaretOffset(CGRect(x: -32, y: 200, width: 2, height: 24), in: viewport), -42)
        XCTAssertEqual(CanvasController.canvasHorizontalCaretOffset(CGRect(x: 820, y: 200, width: 2, height: 24), in: viewport), 32)
        XCTAssertEqual(CanvasController.canvasHorizontalCaretOffset(CGRect(x: 400, y: 200, width: 2, height: 24), in: viewport), 0)
        let offscreen = CGRect(x: 98, y: 850, width: 1, height: 24)
        XCTAssertEqual(CanvasController.canvasCaretOffset(offscreen, in: viewport, keyboard: dock, docked: true), 384)
        XCTAssertEqual(CanvasController.canvasCaretOffset(offscreen, in: viewport, keyboard: nil, docked: false), 184)
        let aboveViewport = CGRect(x: 210, y: -160, width: 2, height: 24)
        XCTAssertEqual(CanvasController.canvasCaretOffset(aboveViewport, in: viewport, keyboard: nil, docked: false), -170)
        XCTAssertEqual(CanvasController.canvasCaretOffset(aboveViewport, in: viewport, keyboard: dock, docked: true), -170)
        let floating = CGRect(x: 180, y: 400, width: 250, height: 160)
        XCTAssertEqual(CanvasController.canvasCaretOffset(CGRect(x: 20, y: 430, width: 2, height: 24), in: viewport,
                                                          keyboard: floating, docked: false), 0)
        XCTAssertEqual(CanvasController.canvasCaretOffset(CGRect(x: 210, y: 430, width: 2, height: 24), in: viewport,
                                                          keyboard: floating, docked: false), 64)
        XCTAssertEqual(CanvasController.canvasCaretOffset(CGRect(x: 210, y: 530, width: 2, height: 24), in: viewport,
                                                          keyboard: floating, docked: false), -40)
    }

    @MainActor
    func testCanvasTextStartupRecoveryIsConsumedOnlyOnceBeforeKeyboardOrInput() {
        var startup = CanvasTextFocusStartup()
        let now = ContinuousClock.now
        XCTAssertNil(startup.consumeEarlyLoss(empty: true, at: now))

        startup.begin(at: now)
        let loss = now.advanced(by: .milliseconds(920))
        let handoff = startup.consumeEarlyLoss(empty: true, at: loss)
        XCTAssertEqual(handoff, loss.advanced(by: .seconds(2)))
        XCTAssertTrue(handoff.map { now.advanced(by: .milliseconds(1500)) < $0 } == true)
        XCTAssertNil(startup.consumeEarlyLoss(empty: true, at: loss))

        startup.begin(at: now)
        startup.settle() // a visible keyboard or a change reached the active editor
        XCTAssertNil(startup.consumeEarlyLoss(empty: true, at: now))

        startup.begin(at: now)
        XCTAssertNil(startup.consumeEarlyLoss(empty: false, at: now))
        XCTAssertNil(startup.consumeEarlyLoss(empty: true, at: now))

        startup.begin(at: now)
        XCTAssertNil(startup.consumeEarlyLoss(empty: true, at: now.advanced(by: .seconds(1))))
    }

    @MainActor
    func testCanvasTextFocusWaitsForTheViewUpdateAndCannotReopenAnEndedDraft() async throws {
        try store.save(Board.notebook())
        let board = openBoard()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let prior = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = board
        window.makeKeyAndVisible()
        defer { window.isHidden = true; prior?.makeKey() }
        window.layoutIfNeeded()
        board.instrument = .text
        let page = try XCTUnwrap(board.pages).frame(0)
        let point = CGPoint(x: page.midX, y: page.midY)
        func editor() throws -> UITextView {
            try canvasEditor(in: board, window: window)
        }
        func afterViewUpdate() async {
            await withCheckedContinuation { (next: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.async { next.resume() }
            }
        }

        board.beginCanvasText(at: point, afterViewUpdate: true)
        let opened = try editor()
        XCTAssertFalse(opened.isFirstResponder)
        await afterViewUpdate()
        XCTAssertTrue(opened.isFirstResponder)
        XCTAssertNotNil(opened.window)
        board.finishCanvasText()

        board.beginCanvasText(at: point, afterViewUpdate: true)
        let left = try editor()
        board.instrument = .pen
        await afterViewUpdate()
        XCTAssertFalse(left.isFirstResponder)
        XCTAssertNil(left.superview)
        XCTAssertFalse(board.typingOnCanvas)
        XCTAssertTrue(board.blocks.isEmpty)
        XCTAssertFalse(board.undoManager?.canUndo ?? true)

        // A native control in the same window may intentionally take focus.
        // The canvas must not regain it or save an empty object.
        board.instrument = .text
        board.beginCanvasText(at: point, afterViewUpdate: true)
        let relinquished = try editor()
        await afterViewUpdate()
        XCTAssertTrue(relinquished.isFirstResponder)
        let field = UITextField(frame: CGRect(x: 16, y: 16, width: 120, height: 44))
        board.view.addSubview(field)
        XCTAssertTrue(field.becomeFirstResponder())
        await afterViewUpdate()
        XCTAssertTrue(field.isFirstResponder)
        XCTAssertFalse(board.typingOnCanvas)
        XCTAssertNil(relinquished.superview)
        XCTAssertTrue(board.blocks.isEmpty)
        field.resignFirstResponder()
        field.removeFromSuperview()

        board.beginCanvasText(at: point, afterViewUpdate: true)
        let written = try editor()
        await afterViewUpdate()
        XCTAssertTrue(written.isFirstResponder)
        written.text = "保留这段"
        written.delegate?.textViewDidChange?(written)
        XCTAssertTrue(written.resignFirstResponder())
        await afterViewUpdate()
        XCTAssertFalse(board.typingOnCanvas)
        XCTAssertFalse(written.isFirstResponder)
        XCTAssertEqual(board.blocks.map(\.text), ["保留这段"])
    }

    @MainActor
    func testCanvasTextRetriesOneEarlyUIKitFocusLossButHonorsItsOwnDismissButton() async throws {
        try store.save(Board.notebook())
        let board = openBoard()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let prior = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = board
        window.makeKeyAndVisible()
        defer { window.isHidden = true; prior?.makeKey() }
        window.layoutIfNeeded()
        board.instrument = .text
        let page = try XCTUnwrap(board.pages).frame(0)

        func nextViewUpdate() async {
            await withCheckedContinuation { (next: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.async { next.resume() }
            }
        }

        func beginWithoutSoftwareKeyboard() throws -> (UITextView, UIButton) {
            board.beginCanvasText(at: CGPoint(x: page.midX, y: page.midY), afterViewUpdate: true)
            let input = try canvasEditor(in: board, window: window)
            let accessory = try XCTUnwrap(input.inputAccessoryView)
            let button = try XCTUnwrap(accessory.subviews.flatMap(\.subviews).compactMap { $0 as? UIButton }
                .first { $0.accessibilityIdentifier == "rich-keyboard.chevron.compact.down" })
            // Model hardware input without a docked keyboard or suggestions.
            // UIKit still owns the actual responder session and delegate.
            input.inputView = UIView(frame: .zero)
            input.inputAccessoryView = nil
            input.inputAssistantItem.leadingBarButtonGroups = []
            input.inputAssistantItem.trailingBarButtonGroups = []
            return (input, button)
        }

        let (lost, _) = try beginWithoutSoftwareKeyboard()
        await nextViewUpdate()
        XCTAssertTrue(lost.isFirstResponder)
        XCTAssertTrue(lost.resignFirstResponder())
        await nextViewUpdate()
        XCTAssertTrue(lost.isFirstResponder)
        XCTAssertTrue(lost.resignFirstResponder())
        await nextViewUpdate()
        XCTAssertFalse(lost.isFirstResponder)
        XCTAssertNil(lost.superview)
        XCTAssertFalse(board.typingOnCanvas)

        let (interrupted, _) = try beginWithoutSoftwareKeyboard()
        await nextViewUpdate()
        XCTAssertTrue(interrupted.isFirstResponder)
        XCTAssertFalse(board.canvas.becomeFirstResponder())
        await nextViewUpdate()
        XCTAssertTrue(interrupted.isFirstResponder)
        board.finishCanvasText()

        let (yielding, _) = try beginWithoutSoftwareKeyboard()
        await nextViewUpdate()
        XCTAssertTrue(yielding.isFirstResponder)
        let embedded = UITextField(frame: CGRect(x: 16, y: 16, width: 120, height: 44))
        board.canvas.addSubview(embedded)
        XCTAssertTrue(embedded.becomeFirstResponder())
        await nextViewUpdate()
        XCTAssertTrue(embedded.isFirstResponder)
        XCTAssertFalse(board.typingOnCanvas)
        embedded.resignFirstResponder()
        embedded.removeFromSuperview()

        let (dismissed, button) = try beginWithoutSoftwareKeyboard()
        await nextViewUpdate()
        XCTAssertTrue(dismissed.isFirstResponder)
        button.sendActions(for: .touchUpInside)
        await nextViewUpdate()
        XCTAssertFalse(dismissed.isFirstResponder)
        XCTAssertNil(dismissed.superview)
        XCTAssertFalse(board.typingOnCanvas)
        XCTAssertTrue(board.blocks.isEmpty)
        XCTAssertFalse(board.undoManager?.canUndo ?? true)
    }

    @MainActor
    func testCanvasTypingCanScrollOriginalMarkdownSourceWithoutChangingBlock() async throws {
        let raw = "[Open](https://example.com/" + String(repeating: "long-path/", count: 80) + ")"
        let block = BoardBlock(kind: .text, frame: CGRect(x: 4040, y: 3980, width: 120, height: 35), text: raw)
        try store.save(Board(blocks: [block]))
        let board = openBoard()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let prior = scene.windows.first(where: { $0.isKeyWindow })
        let window = UIWindow(windowScene: scene)
        window.rootViewController = board
        window.makeKeyAndVisible()
        defer { window.isHidden = true; prior?.makeKey() }
        window.layoutIfNeeded()
        board.beginCanvasText(block, existing: true)
        let input = try canvasEditor(in: board, window: window)
        XCTAssertEqual(input.text, raw)
        XCTAssertTrue(input.isEditable)
        XCTAssertTrue(input.isFirstResponder)
        XCTAssertTrue(input.isScrollEnabled)

        // Cover a controller appearance that completes after editing begins.
        // The canvas must not reclaim the keyboard from the embedded editor.
        board.viewDidAppear(false)
        XCTAssertTrue(input.isFirstResponder)
        XCTAssertTrue(board.typingOnCanvas)

        func selectCaret(at location: Int) async throws -> CGFloat {
            let selection = NSRange(location: location, length: 0)
            input.selectedRange = selection
            // Programmatic selection doesn't have to call the delegate on
            // every UIKit version. Deliver it and drain the queued app reveal.
            input.delegate?.textViewDidChangeSelection?(input)
            await withCheckedContinuation { (next: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.async { next.resume() }
            }
            XCTAssertEqual(input.selectedRange, selection)
            let range = try XCTUnwrap(input.selectedTextRange)
            let caret = input.caretRect(for: range.end)
            XCTAssertFalse(caret.isEmpty)
            XCTAssertTrue(input.bounds.insetBy(dx: -1, dy: -1).contains(CGPoint(x: caret.midX, y: caret.midY)))
            return input.contentOffset.y
        }
        let start = try await selectCaret(at: 0)
        let end = try await selectCaret(at: raw.utf16.count)
        XCTAssertGreaterThan(end, start, "The original source must scroll inside the editor, not only pan the canvas.")
        XCTAssertTrue(input.isFirstResponder)
        board.finishCanvasText()
        board.save()
        XCTAssertEqual(try store.load().blocks, [block])
        XCTAssertFalse(board.undoManager?.canUndo ?? true)
    }

    @MainActor
    func testCanvasTypingSettlesBeforeContextActionAndDoesNotReviveClearedText() throws {
        let board = openBoard()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let prior = scene.windows.first(where: { $0.isKeyWindow })
        let window = UIWindow(windowScene: scene)
        window.rootViewController = board
        window.makeKeyAndVisible()
        defer { window.isHidden = true; prior?.makeKey() }
        window.layoutIfNeeded()
        let initial = BoardBlock(kind: .text, title: "Heading", text: "old", color: "#282828")
        board.apply(initial)
        func edit(_ value: String) throws {
            let block = try XCTUnwrap(board.blocks.first)
            board.beginCanvasText(block, existing: true)
            let input = try canvasEditor(in: board, window: window)
            input.text = value
            input.delegate?.textViewDidChange?(input)
        }
        try edit("new before any checkpoint")
        let current = try XCTUnwrap(board.canvasBlockForAction(initial.id))
        XCTAssertEqual(current.text, "new before any checkpoint")
        XCTAssertEqual(current.color, initial.color)
        board.save()
        XCTAssertEqual(try store.load().blocks.first?.color, initial.color)
        try edit("")
        XCTAssertNil(board.canvasBlockForAction(initial.id))
        XCTAssertTrue(board.blocks.isEmpty)
    }

    @MainActor
    func testCanvasTypingReservePromotionRollsBackOnlyForItsOwnEmptyPage() throws {
        try store.save(Board.notebook())
        let board = openBoard()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let prior = scene.windows.first(where: { $0.isKeyWindow })
        let window = UIWindow(windowScene: scene)
        window.rootViewController = board
        window.makeKeyAndVisible()
        defer { window.isHidden = true; prior?.makeKey() }
        window.layoutIfNeeded()
        let original = try XCTUnwrap(board.pages)
        let virtual = original.frame(original.sheets.count)
        let p = CGPoint(x: virtual.midX, y: virtual.midY)
        board.instrument = .text
        func typeAndCheckpoint() throws {
            board.beginCanvasText(at: p)
            let input = try canvasEditor(in: board, window: window)
            input.text = "临时文字"
            input.delegate?.textViewDidChange?(input)
            board.save()
            XCTAssertEqual(try store.load().pages?.sheets.count, original.sheets.count + 1)
        }
        try typeAndCheckpoint()
        board.finishCanvasText(cancel: true)
        board.save()
        XCTAssertEqual(try store.load().pages, original)
        XCTAssertTrue(try store.load().blocks.isEmpty)

        try typeAndCheckpoint()
        let extra = BoardBlock(kind: .text, frame: CGRect(x: virtual.minX + 24, y: virtual.minY + 24,
                                                          width: 240, height: 40), text: "Different object")
        board.change(extra.id, to: extra)
        board.finishCanvasText(cancel: true)
        board.save()
        XCTAssertEqual(try store.load().pages?.sheets.count, original.sheets.count + 1)
        XCTAssertEqual(try store.load().blocks.map(\.id), [extra.id])
    }

    @MainActor
    func testPencilPanAndFingerOptIn() {
        let controller = openBoard()
        controller.setFingerDrawing(false)
        XCTAssertEqual(controller.canvas.drawingPolicy, .pencilOnly)
        XCTAssertEqual(controller.canvas.panGestureRecognizer.minimumNumberOfTouches, 1)
        controller.setFingerDrawing(true)
        XCTAssertEqual(controller.canvas.drawingPolicy, .anyInput)
        XCTAssertEqual(controller.canvas.panGestureRecognizer.minimumNumberOfTouches, 2)
    }

    @MainActor
    func testAutosaveAndRecovery() async throws {
        let controller = openBoard()
        controller.canvas.drawing = sample()
        controller.canvas.zoomScale = 2
        controller.canvas.contentOffset = CGPoint(x: 500, y: 650)
        controller.canvasViewDrawingDidChange(controller.canvas)
        let start = ContinuousClock.now
        while controller.status == .pending && start.duration(to: .now) < .seconds(15) {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(controller.status, .saved)
        let restored = openBoard()
        XCTAssertEqual(restored.canvas.drawing.strokes.count, 1)
        XCTAssertEqual(restored.canvas.zoomScale, 2, accuracy: 0.01)
        XCTAssertEqual(restored.canvas.contentOffset.x, 500, accuracy: 1)
        XCTAssertEqual(restored.canvas.contentOffset.y, 650, accuracy: 1)
    }

    @MainActor
    func testSaveBeforeSwitchWinsAgainstQueuedSnapshot() async throws {
        let writes = OSAllocatedUnfairLock(initialState: 0)
        store.beforeWrite = { _ in writes.withLock { $0 += 1 } }
        let c = openBoard()
        c.canvas.drawing = sample()
        c.canvasViewDrawingDidChange(c.canvas)
        // The writer is serial. Keep MainActor occupied until the second save
        // commits so the first completion is guaranteed to arrive stale.
        c.saveForInactivity()
        c.canvas.drawing = PKDrawing()
        c.canvas.zoomScale = 1.5
        c.canvasViewDrawingDidChange(c.canvas)
        c.save()
        XCTAssertEqual(c.status, .saved)
        let file = try store.load()
        XCTAssertEqual(file.zoom, 1.5, accuracy: 0.01)
        XCTAssertTrue(file.drawing.strokes.isEmpty)
        XCTAssertEqual(writes.withLock { $0 }, 2)
        let committed = try store.journalFiles()
        await withCheckedContinuation { (next: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { next.resume() }
        }
        XCTAssertEqual(c.status, .saved)
        XCTAssertEqual(try store.journalFiles(), committed)
        XCTAssertEqual(try store.load().zoom, 1.5, accuracy: 0.01)
        XCTAssertTrue(try store.load().drawing.strokes.isEmpty)
    }

    @MainActor
    func testBrokenFileCannotBeOverwrittenByBackgroundSave() throws {
        try store.save(Board())
        let damaged = Data([1, 2, 3])
        try damaged.write(to: store.url)
        let controller = openBoard()
        XCTAssertEqual(controller.status, .unreadable)
        controller.save()
        XCTAssertEqual(try Data(contentsOf: store.url), damaged)
    }

    @MainActor
    func testHistoryKeepsEditsAndRedoAfterReplacingDrawing() throws {
        let controller = CanvasController(store: store)
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        controller.view.layoutIfNeeded()
        controller.restore()
        controller.replaceInk(sample())
        XCTAssertEqual(controller.canvas.drawing.strokes.count, 1)
        controller.undo()
        XCTAssertTrue(controller.canvas.drawing.strokes.isEmpty)
        controller.redo()
        XCTAssertEqual(controller.canvas.drawing.strokes.count, 1)
        controller.undo()
        controller.apply(BoardBlock(kind: .text, frame: CGRect(x: 0, y: 0, width: 180, height: 64), text: "test"))
        XCTAssertFalse(try XCTUnwrap(controller.undoManager).canRedo)
        controller.undo()
        XCTAssertTrue(controller.blocks.isEmpty)
        controller.redo()
        XCTAssertEqual(controller.blocks.first?.text, "test")
        controller.save()
    }
}

extension BoardTests {
    @MainActor
    func testOptionalInkGroupTable() throws {
        var board = Board(drawing: sample())
        let old = try BoardStore.encode(board)
        XCTAssertTrue(try BoardStore.decode(old).inkGroups.isEmpty)
        board.inkGroups = ["1000.005": UUID().uuidString]
        XCTAssertEqual(try BoardStore.decode(BoardStore.encode(board)).inkGroups, board.inkGroups)
    }

    @MainActor
    func testAccountWorkspacesKeepGuestAndRemoteCopiesSeparate() throws {
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root)
        let guest = library.current
        XCTAssertEqual(guest.store.url, root.appending(path: "Notebook.mwpk"))
        try guest.store.save(Board(zoom: 2))
        let original = try Data(contentsOf: guest.store.url)
        try library.activate(subject: "account-a")
        XCTAssertNotEqual(library.current.store.url, guest.store.url)
        XCTAssertTrue(try library.current.store.load().drawing.strokes.isEmpty)
        try library.create(Board(zoom: 3), title: "private")
        let privateBoard = library.current
        let copy = try library.appendRemote(Board(zoom: 1.5), title: "remote")
        XCTAssertEqual(library.current, privateBoard)
        XCTAssertThrowsError(try library.open(guest))
        try library.activate(subject: "account-b")
        XCTAssertFalse(library.books.contains(copy))
        XCTAssertThrowsError(try library.open(privateBoard))
        XCTAssertThrowsError(try library.archive(privateBoard))
        XCTAssertEqual(library.books.count, 1)
        try library.activate(subject: "")
        XCTAssertEqual(guest, library.current)
        XCTAssertEqual(try Data(contentsOf: guest.store.url), original)
        let reopened = Library(root: root)
        try reopened.activate(subject: "account-a")
        XCTAssertEqual(reopened.current, privateBoard)
        XCTAssertEqual(try reopened.current.store.load().zoom, 3)
        XCTAssertEqual(reopened.books.last, copy)
        XCTAssertEqual(try copy.store.load().zoom, 1.5)
    }

    @MainActor
    func testCorruptWorkspaceDoesNotReplaceActiveLibrary() throws {
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root)
        let guest = library.current
        try library.activate(subject: "account")
        let index = library.current.directory.appending(path: "Library.json")
        try library.activate(subject: "")
        let invalid = Data("invalid".utf8)
        try invalid.write(to: index)
        XCTAssertThrowsError(try library.activate(subject: "account"))
        XCTAssertEqual(library.workspace, "")
        XCTAssertEqual(library.current, guest)
        XCTAssertEqual(try Data(contentsOf: index), invalid)
    }

    @MainActor
    func testSessionLossStopsAtUnsavedNotebookAndRetries() throws {
        let library = Library(root: store.url.deletingLastPathComponent())
        let guest = library.current
        try library.activate(subject: "account")
        let privateBoard = library.current
        let account = CloudAccount()
        var canSave = false
        account.configureSync(id: privateBoard.id, title: privateBoard.name, library: library,
                              save: { canSave }) { XCTFail("Must not export"); return Data() }
        XCTAssertTrue(account.workspaceLocked)
        XCTAssertFalse(account.backupEnabled)
        XCTAssertEqual(library.current, privateBoard)
        canSave = true
        account.retryWorkspace()
        XCTAssertFalse(account.workspaceLocked)
        XCTAssertEqual(library.current, guest)
        XCTAssertFalse(account.hasSource)
    }
}

extension BoardTests {
    @MainActor
    func testChooseGuestCopyWithoutChangingGuestOrActiveBoard() async throws {
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root)
        try library.create(Board(zoom: 2.5, inkGroups: ["1": "group"]), title: "选中的画板")
        let guest = library.current
        let source = try Data(contentsOf: guest.store.url)
        try library.create(Board(), title: "已归档")
        let archived = library.current
        try library.archive(archived)
        try library.create(Board(), title: "未选中")
        let untouched = library.current
        let index = root.appending(path: "Library.json")
        let initial = try Data(contentsOf: index)
        try library.activate(subject: "owner")
        let active = library.current
        let candidates = try library.guestCandidates()
        XCTAssertTrue(candidates.contains(guest))
        XCTAssertFalse(candidates.contains(archived))
        let added = try await library.copyGuests([guest.id], into: Library.key("owner")) { true }
        let copy = try XCTUnwrap(added.first)
        XCTAssertEqual(added.count, 1)
        XCTAssertEqual(library.current, active)
        XCTAssertNotEqual(copy.id, guest.id)
        XCTAssertNotEqual(copy.directory, guest.directory)
        XCTAssertEqual(copy.name, guest.name)
        XCTAssertEqual(try Data(contentsOf: copy.store.url), source)
        XCTAssertEqual(try copy.store.load().inkGroups, ["1": "group"])
        XCTAssertFalse(library.books.contains { $0.name == untouched.name })
        XCTAssertEqual(try Data(contentsOf: guest.store.url), source)
        XCTAssertEqual(try Data(contentsOf: index), initial)
        try library.activate(subject: "another-account")
        XCTAssertFalse(library.books.contains(copy))
    }

    @MainActor
    func testGuestCopyCancelledAfterStagingAndFailedBatchLeaveNoVisibleOrOrphanedCopies() async throws {
        let library = Library(root: store.url.deletingLastPathComponent())
        try library.create(Board(), title: "second")
        let second = library.current
        try library.create(Board(), title: "first")
        let first = library.current
        let original = try Data(contentsOf: first.store.url)
        try library.activate(subject: "owner")
        let directory = library.current.directory
        let before = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        let owner = library.workspace
        var checks = 0
        do {
            try await library.copyGuests([first.id], into: owner) {
                checks += 1
                return checks < 3
            }
            XCTFail("A stale confirmation must cancel before indexing")
        } catch is CancellationError {}
        XCTAssertEqual(checks, 3)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted(), before)
        let damaged = Data([0, 1, 2, 3])
        try damaged.write(to: second.store.url)
        do {
            try await library.copyGuests([first.id, second.id], into: owner) { true }
            XCTFail("A corrupt file must reject the entire selection")
        } catch {}
        XCTAssertEqual(library.books.count, 1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted(), before)
        XCTAssertEqual(try Data(contentsOf: first.store.url), original)
        XCTAssertEqual(try Data(contentsOf: second.store.url), damaged)
        try library.activate(subject: "other")
        do {
            try await library.copyGuests([first.id], into: owner) { true }
            XCTFail("A different account must not accept a previous selection")
        } catch is CancellationError {}
        XCTAssertEqual(library.books.count, 1)
    }
}

extension BoardTests {
    @MainActor
    func testSyncHistoryKeepsNativeInkRecoverableAndScoped() throws {
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root)
        try library.activate(subject: "fixture-a")
        let first = library.current
        let original = Board(drawing: sample(), zoom: 3, inkGroups: ["sample": "group"])
        try first.store.save(original)
        let oldCanvas = library.canvasID
        try library.installSync(Board(zoom: 2), title: "远端", expected: first, reason: "merge")
        XCTAssertNotEqual(library.canvasID, oldCanvas)
        XCTAssertEqual(library.current.id, first.id)
        XCTAssertEqual(library.current.name, "远端")
        XCTAssertEqual(try first.store.load().zoom, 2)
        let entry = try XCTUnwrap(library.revisions().first)
        let restore = try library.restore(entry)
        XCTAssertNotEqual(restore.id, first.id)
        XCTAssertEqual(try restore.store.load().drawing.strokes.count, 1)
        XCTAssertEqual(try restore.store.load().inkGroups, original.inkGroups)
        XCTAssertEqual(try restore.store.load().zoom, 3)
        XCTAssertEqual(library.current.id, first.id)
        XCTAssertThrowsError(try library.installSync(Board(), title: "过时", expected: first, reason: "merge"))
        try library.activate(subject: "fixture-b")
        XCTAssertTrue(try library.revisions().isEmpty)
        XCTAssertThrowsError(try library.restore(entry))
        XCTAssertEqual(try first.store.load().zoom, 2)
    }
}


extension BoardTests {
    @MainActor
    func testIndexedNotebookWithNoCheckpointStaysUnreadableUntilTheOriginalReturns() throws {
        let fm = FileManager.default
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root)
        let pdfFrame = CGRect(x: 0, y: 0, width: 240, height: 300)
        let pdf = UIGraphicsPDFRenderer(bounds: pdfFrame).pdfData { $0.beginPage() }
        let attachment = BoardBlock(kind: .pdf, frame: pdfFrame, data: pdf, pdfSizes: [pdfFrame.size])
        try library.create(Board(drawing: sample(), blocks: [attachment]), title: "Synthetic lesson")
        let original = library.current
        let destination = original.store.url
        XCTAssertEqual(destination.lastPathComponent, original.id.uuidString + ".mwpk")
        let originalBytes = try Data(contentsOf: destination)
        let index = root.appending(path: "Library.json")
        let indexBytes = try Data(contentsOf: index)
        let receipt = try original.store.journalFiles()
        XCTAssertNotNil(receipt.base)
        XCTAssertNil(receipt.suffix)
        XCTAssertFalse(original.store.hasPrevious)

        let held = root.appending(path: "HeldCheckpoint")
        try fm.moveItem(at: destination, to: held)
        let reopened = Library(root: root)
        XCTAssertEqual(reopened.current.id, original.id)
        XCTAssertThrowsError(try reopened.current.store.load()) { error in
            let code = (error as? CocoaError)?.code
            XCTAssertTrue(code == .fileReadNoSuchFile || code == .fileNoSuchFile)
        }
        let editor = CanvasController(store: reopened.current.store)
        editor.view.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        editor.view.setNeedsLayout()
        editor.view.layoutIfNeeded()
        editor.restore()
        XCTAssertEqual(editor.status, .unreadable)
        XCTAssertFalse(editor.ready)
        XCTAssertFalse(editor.canvas.isUserInteractionEnabled)

        let note = BoardBlock(kind: .text, text: "Do not write onto a missing notebook")
        editor.change(note.id, to: note)
        editor.saveForInactivity()
        editor.save()
        XCTAssertFalse(fm.fileExists(atPath: destination.path))
        let absent = try reopened.current.store.journalFiles()
        XCTAssertNil(absent.base)
        XCTAssertNil(absent.suffix)
        XCTAssertEqual(try Data(contentsOf: held), originalBytes)
        XCTAssertEqual(try Data(contentsOf: index), indexBytes)
        XCTAssertThrowsError(try reopened.snapshotHistory(reason: "manual"))
        XCTAssertTrue(try reopened.revisions().isEmpty)
        XCTAssertFalse(fm.fileExists(atPath: root.appending(path: "History").path))

        try fm.moveItem(at: held, to: destination)
        editor.restore()
        XCTAssertTrue(editor.ready)
        XCTAssertEqual(editor.status, .saved)
        XCTAssertTrue(editor.canvas.isUserInteractionEnabled)
        XCTAssertEqual(editor.drawing.strokes.first?.path.count, 12)
        XCTAssertEqual(editor.allBlocks.first(where: { $0.id == attachment.id })?.data, pdf)
        XCTAssertNil(editor.allBlocks.first(where: { $0.id == note.id }))
        XCTAssertEqual(reopened.current.id, original.id)
        XCTAssertEqual(try Data(contentsOf: destination), originalBytes)
        XCTAssertEqual(try Data(contentsOf: index), indexBytes)
        try reopened.snapshotHistory(reason: "manual")
        let history = try XCTUnwrap(reopened.revisions().first)
        let restored = try reopened.restore(history)
        XCTAssertNotEqual(restored.id, original.id)
        let copy = try restored.store.load()
        XCTAssertEqual(copy.drawing.strokes.count, 1)
        XCTAssertEqual(copy.blocks.first(where: { $0.id == attachment.id })?.data, pdf)
        XCTAssertEqual(reopened.current.id, original.id)
        XCTAssertEqual(try Data(contentsOf: destination), originalBytes)
    }

    @MainActor
    func testFreshLegacyDefaultAndARealEmptyCheckpointStillOpen() throws {
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root)
        let first = library.current
        XCTAssertEqual(first.filename, "Notebook.mwpk")
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.store.url.path))
        let new = try first.store.load()
        XCTAssertTrue(new.blocks.isEmpty && new.drawing.strokes.isEmpty)
        try library.snapshotHistory(reason: "manual")
        XCTAssertEqual(try library.revisions().count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.store.url.path))
        try first.store.save(Board(drawing: sample()))
        XCTAssertEqual(try first.store.load().drawing.strokes.count, 1)

        let detachedID = UUID()
        let detached = BoardStore(url: root.appending(path: detachedID.uuidString + ".mwpk"), bookID: detachedID)
        XCTAssertTrue(try detached.load().blocks.isEmpty)

        try library.create(.notebook(), title: "Empty saved notebook")
        let empty = library.current
        let reopened = Library(root: root)
        XCTAssertEqual(reopened.current.id, empty.id)
        XCTAssertNotNil(try reopened.current.store.journalFiles().base)
        let loaded = try reopened.current.store.load()
        XCTAssertTrue(loaded.blocks.isEmpty && loaded.drawing.strokes.isEmpty)
        XCTAssertNotNil(loaded.pages)
    }

    @MainActor
    func testMissingPrimaryIsNotAnEmptyNotebookAndRecoveryPreservesPDFAndInk() throws {
        let library = Library(root: store.url.deletingLastPathComponent())
        let book = library.current
        let page = CGRect(x: 0, y: 0, width: 240, height: 300)
        let pdf = UIGraphicsPDFRenderer(bounds: page).pdfData { $0.beginPage() }
        var file = BoardBlock(kind: .pdf, frame: page, data: pdf, pdfSizes: [page.size])
        let drawing = sample()
        var note = try XCTUnwrap(drawing.strokes.first)
        note.transform = CGAffineTransform(translationX: -4000, y: -4000)
        file.pageInk = [0: PKDrawing(strokes: [note]).dataRepresentation()]
        try book.store.save(Board(drawing: drawing, blocks: [file]))
        try book.store.save(Board())
        try FileManager.default.removeItem(at: book.store.url)

        XCTAssertThrowsError(try book.store.load()) { error in
            XCTAssertEqual((error as? CocoaError)?.code, .fileReadCorruptFile)
        }
        try library.recoverPrevious(book)
        XCTAssertNotEqual(library.current.id, book.id)
        let restored = try library.current.store.load()
        XCTAssertEqual(restored.drawing.strokes.first?.path.count, 12)
        let document = try XCTUnwrap(restored.blocks.first)
        XCTAssertEqual(document.id, file.id)
        XCTAssertEqual(document.data, pdf)
        let pageInk = try PKDrawing(data: XCTUnwrap(document.pageInk?[0]))
        XCTAssertEqual(pageInk.strokes.first?.path.count, 12)
        XCTAssertEqual(pageInk.strokes.first?.transform, note.transform)
        XCTAssertFalse(FileManager.default.fileExists(atPath: book.store.url.path))
    }
}


extension BoardTests {
    @MainActor
    func testCategoriesPersistAndCannotCrossWorkspaces() throws {
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root)
        let original = library.current
        try library.categorize(original, as: "  数学  ")
        let again = Library(root: root)
        XCTAssertEqual(again.categories, ["数学"])
        XCTAssertEqual(again.current.category, "数学")
        try again.categorize(again.current, as: nil)
        XCTAssertTrue(again.categories.isEmpty)
        try again.activate(subject: "other-workspace")
        XCTAssertThrowsError(try again.categorize(original, as: "English"))
    }
}

extension BoardTests {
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

    @MainActor
    func testShelfRestoreKeepsCurrentEditorAndTheOriginalNotebooks() throws {
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root)
        let first = library.current
        try library.create(.notebook(), title: "Other")
        let other = library.current
        try library.create(.notebook(), title: "Stay here")
        let active = library.current
        var lecture = Board.notebook()
        lecture.blocks = [BoardBlock(kind: .text, text: "Original lecture")]
        try library.create(lecture, title: "Lecture")
        try library.categorize(library.current, as: "Math")
        let original = library.current
        let bytes = try Data(contentsOf: original.store.url)
        try library.archive(original)
        let archived = try XCTUnwrap(library.books.first)
        XCTAssertEqual(archived.id, original.id)
        XCTAssertTrue(archived.archived)
        XCTAssertEqual(library.books.map(\.id), [original.id, active.id, other.id, first.id])
        XCTAssertEqual(library.current, active)
        let editorID = library.canvasID
        var currentEvents = 0
        let observer = library.$current.dropFirst().sink { _ in currentEvents += 1 }
        defer { observer.cancel() }

        try library.restoreToShelf(archived)
        XCTAssertEqual(library.current, active)
        XCTAssertEqual(library.canvasID, editorID)
        XCTAssertEqual(currentEvents, 0)
        XCTAssertEqual(library.books.map(\.id), [active.id, original.id, other.id, first.id])
        let restored = try XCTUnwrap(library.books.first { $0.id == original.id })
        XCTAssertFalse(restored.archived)
        XCTAssertEqual(restored.name, "Lecture")
        XCTAssertEqual(restored.category, "Math")
        XCTAssertEqual(try Data(contentsOf: restored.store.url), bytes)
        let reloaded = Library(root: root)
        XCTAssertEqual(reloaded.current.id, active.id)
        XCTAssertEqual(reloaded.books, library.books)

        let settled = library.books
        XCTAssertThrowsError(try library.restoreToShelf(archived))
        XCTAssertEqual(library.books, settled)
        XCTAssertEqual(library.canvasID, editorID)
        XCTAssertEqual(currentEvents, 0)

        try library.archive(restored)
        let guestRetry = try XCTUnwrap(library.books.first { $0.id == original.id })
        try library.activate(subject: "other-synthetic-workspace")
        let otherSpace = library.books
        let otherEditor = library.canvasID
        let eventsAfterSwitch = currentEvents
        XCTAssertThrowsError(try library.restoreToShelf(guestRetry))
        XCTAssertEqual(library.books, otherSpace)
        XCTAssertEqual(library.canvasID, otherEditor)
        XCTAssertEqual(currentEvents, eventsAfterSwitch)

        let lastRoot = root.appending(path: "isolated-last-notebook", directoryHint: .isDirectory)
        let last = Library(root: lastRoot)
        let only = last.current
        try only.store.save(lecture)
        let onlyBytes = try Data(contentsOf: only.store.url)
        try last.archive(only)
        let replacement = last.current
        XCTAssertNotEqual(replacement.id, only.id)
        var writtenReplacement = Board.notebook()
        writtenReplacement.blocks = [BoardBlock(kind: .text, text: "Keep work in the replacement")]
        try replacement.store.save(writtenReplacement)
        let replacementBytes = try Data(contentsOf: replacement.store.url)
        let lastEditor = last.canvasID
        let originalOrder = last.books.map(\.id)
        let removedOnly = try XCTUnwrap(last.books.first { $0.id == only.id })

        try last.restoreToShelf(removedOnly)
        XCTAssertEqual(last.books.map(\.id), originalOrder)
        XCTAssertEqual(last.current, replacement)
        XCTAssertEqual(last.canvasID, lastEditor)
        XCTAssertEqual(try Data(contentsOf: replacement.store.url), replacementBytes)
        XCTAssertEqual(try Data(contentsOf: only.store.url), onlyBytes)
        let cold = Library(root: lastRoot)
        XCTAssertEqual(cold.current.id, replacement.id)
        XCTAssertEqual(Set(cold.books.filter { !$0.archived }.map(\.id)), [replacement.id, only.id])
    }

    #if DEBUG
    @MainActor
    func testLastNotebookArchivePublishesOnlyTheFinalShelfAndKeepsTheOldShelfOnFailure() throws {
        enum Injected: Error { case index }
        let fm = FileManager.default
        let root = store.url.deletingLastPathComponent().appending(path: "last-archive-" + UUID().uuidString,
                                                                  directoryHint: .isDirectory)
        let library = Library(root: root)
        let neighboring = library.current
        try neighboring.store.save(.notebook())
        var originalScene = Board.notebook()
        originalScene.drawing = sample()
        originalScene.blocks = [BoardBlock(kind: .text, text: "Original lesson")]
        try library.create(originalScene, title: "Only active notebook")
        try library.categorize(library.current, as: "Math")
        let original = library.current
        try library.archive(neighboring)
        let baseline = library.books
        let owner = library.canvasID
        let archivedNeighbor = try XCTUnwrap(baseline.first { $0.id == neighboring.id })
        XCTAssertTrue(archivedNeighbor.archived)
        XCTAssertEqual(baseline.filter { !$0.archived }, [original])
        let indexURL = root.appending(path: "Library.json")
        let indexBytes = try Data(contentsOf: indexURL)
        let originalBytes = try Data(contentsOf: original.store.url)
        let neighboringBytes = try Data(contentsOf: neighboring.store.url)
        let originalInk = try original.store.load().drawing.strokes.map(\.groupKey)
        XCTAssertFalse(originalInk.isEmpty)
        func bodyNames() throws -> Set<String> {
            Set(try fm.contentsOfDirectory(atPath: root.path).filter { $0.hasSuffix(".mwpk") })
        }
        let baselineNames = try bodyNames()
        var shelves: [[Notebook]] = [], currents: [Notebook] = []
        let shelfObserver = library.$books.dropFirst().sink { shelves.append($0) }
        let currentObserver = library.$current.dropFirst().sink { currents.append($0) }
        defer { shelfObserver.cancel(); currentObserver.cancel(); library.beforeIndexWrite = nil }

        func assertUnchanged(_ info: StaticString = #filePath, _ line: UInt = #line) throws {
            XCTAssertEqual(library.books, baseline, file: info, line: line)
            XCTAssertEqual(library.current, original, file: info, line: line)
            XCTAssertEqual(library.canvasID, owner, file: info, line: line)
            XCTAssertTrue(shelves.isEmpty && currents.isEmpty, file: info, line: line)
            XCTAssertEqual(try Data(contentsOf: indexURL), indexBytes, file: info, line: line)
            XCTAssertEqual(try Data(contentsOf: original.store.url), originalBytes, file: info, line: line)
            XCTAssertEqual(try Data(contentsOf: neighboring.store.url), neighboringBytes, file: info, line: line)
            XCTAssertEqual(try original.store.load().drawing.strokes.map(\.groupKey), originalInk, file: info, line: line)
            let cold = Library(root: root)
            XCTAssertEqual(cold.books, baseline, file: info, line: line)
            XCTAssertEqual(cold.current, original, file: info, line: line)
            XCTAssertEqual(cold.current.category, "Math", file: info, line: line)
        }

        var proposals: [[Notebook]] = []
        var proposedReplacement: Notebook?
        library.beforeIndexWrite = { proposal in
            proposals.append(proposal)
            // On the old two-write path the first proposal would succeed and
            // publish a blank notebook; only fail the proposal archiving A.
            guard let archivedOriginal = proposal.first(where: { $0.id == original.id }),
                  archivedOriginal.archived else { return }
            var expectedOriginal = original
            expectedOriginal.archived = true
            let replacement = try XCTUnwrap(proposal.first)
            proposedReplacement = replacement
            XCTAssertNotEqual(replacement.id, original.id)
            XCTAssertFalse(replacement.archived)
            XCTAssertEqual(replacement.directory, original.directory)
            XCTAssertEqual(proposal, [replacement, expectedOriginal, archivedNeighbor])
            XCTAssertTrue(shelves.isEmpty && currents.isEmpty)
            XCTAssertEqual(try Library.index(at: root), baseline)
            XCTAssertEqual(try replacement.store.load().blocks.count, 0)
            throw Injected.index
        }
        XCTAssertThrowsError(try library.archive(original)) { XCTAssertTrue($0 is Injected) }
        XCTAssertEqual(proposals.count, 1)
        let refused = try XCTUnwrap(proposedReplacement)
        XCTAssertFalse(fm.fileExists(atPath: refused.store.url.path))
        XCTAssertEqual(try bodyNames(), baselineNames)
        try assertUnchanged()

        // Failure before a replacement body can be prepared must not reach persist.
        proposals.removeAll()
        let parked = root.deletingLastPathComponent().appending(path: UUID().uuidString)
        let blockerURL = root.deletingLastPathComponent().appending(path: root.lastPathComponent, directoryHint: .notDirectory)
        do {
            try fm.moveItem(at: root, to: parked)
            let blocker = Data("synthetic regular file".utf8)
            defer {
                if (try? Data(contentsOf: blockerURL)) == blocker { try? fm.removeItem(at: blockerURL) }
                try? fm.moveItem(at: parked, to: root)
            }
            try blocker.write(to: blockerURL, options: .withoutOverwriting)
            XCTAssertThrowsError(try library.archive(original))
            XCTAssertTrue(proposals.isEmpty)
        }
        try assertUnchanged()
        XCTAssertEqual(try bodyNames(), baselineNames)

        // A different inode put at the unpublished UUID is not ours to remove.
        let foreignBytes = Data("independent synthetic file".utf8)
        var foreignURL: URL?
        library.beforeIndexWrite = { proposal in
            let replacement = try XCTUnwrap(proposal.first)
            XCTAssertNotEqual(replacement.id, original.id)
            let path = replacement.store.url
            try fm.removeItem(at: path)
            try foreignBytes.write(to: path, options: .withoutOverwriting)
            foreignURL = path
            throw Injected.index
        }
        XCTAssertThrowsError(try library.archive(original)) { XCTAssertTrue($0 is Injected) }
        let foreign = try XCTUnwrap(foreignURL)
        XCTAssertEqual(try Data(contentsOf: foreign), foreignBytes)
        try assertUnchanged()
        try fm.removeItem(at: foreign)

        proposals.removeAll()
        library.beforeIndexWrite = { proposals.append($0) }
        try library.archive(original)
        let replacement = library.current
        let archivedOriginal = try XCTUnwrap(library.books.first { $0.id == original.id })
        XCTAssertNotEqual(replacement.id, original.id)
        XCTAssertEqual(replacement.waitingForName, true)
        XCTAssertEqual(proposals, [[replacement, archivedOriginal, archivedNeighbor]])
        XCTAssertEqual(shelves, proposals)
        XCTAssertEqual(currents, [replacement])
        XCTAssertEqual(archivedOriginal.category, "Math")
        XCTAssertTrue(archivedOriginal.archived)
        XCTAssertEqual(Library(root: root).current, replacement)
        XCTAssertEqual(try replacement.store.load().drawing.strokes.count, 0)
        XCTAssertEqual(try bodyNames(), baselineNames.union([replacement.filename]))
        var work = Board.notebook()
        work.blocks = [BoardBlock(kind: .text, text: "Keep the replacement")]
        try replacement.store.save(work)
        let replacementBytes = try Data(contentsOf: replacement.store.url)
        let replacementEditor = library.canvasID

        library.beforeIndexWrite = nil
        try library.restoreToShelf(archivedOriginal)
        XCTAssertEqual(library.current, replacement)
        XCTAssertEqual(library.canvasID, replacementEditor)
        XCTAssertEqual(currents, [replacement])
        let cold = Library(root: root)
        XCTAssertEqual(cold.current, replacement)
        XCTAssertEqual(cold.books.filter { !$0.archived }, [replacement, original])
        XCTAssertEqual(try Data(contentsOf: original.store.url), originalBytes)
        XCTAssertEqual(try Data(contentsOf: replacement.store.url), replacementBytes)

        // With two active notebooks the ordinary path does not create another.
        let withTwo = try bodyNames()
        try library.archive(original)
        XCTAssertEqual(try bodyNames(), withTwo)
        XCTAssertEqual(library.current, replacement)
        XCTAssertEqual(library.books, [replacement, archivedOriginal, archivedNeighbor])
        XCTAssertEqual(try Data(contentsOf: original.store.url), originalBytes)
        XCTAssertEqual(try Data(contentsOf: neighboring.store.url), neighboringBytes)
    }
    #endif

    @MainActor
    func testShelfCategoryLabelsKeepMatchingCustomAndUncategorizedNotebooksDistinctAfterReopen() throws {
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root)
        let uncategorized = library.current
        var looseScene = Board()
        looseScene.blocks = [BoardBlock(kind: .text, text: "Ungrouped sample")]
        try uncategorized.store.save(looseScene)
        var groupedScene = Board()
        groupedScene.blocks = [BoardBlock(kind: .text, text: "Grouped sample")]
        try library.create(groupedScene, title: "Grouped notebook")
        let categorized = library.current
        let looseBytes = try Data(contentsOf: uncategorized.store.url)
        let groupedBytes = try Data(contentsOf: categorized.store.url)
        let cases: [(locale: String, systemName: String, customName: String, copy: HomeCopy)] = [
            ("zh-Hans", "未分类", "未分类", .simplified),
            ("zh-Hant-HK", "未分類", "未分類", .traditional),
            ("en", "Uncategorized", "uncategorized", .english)
        ]

        for example in cases {
            let current = try XCTUnwrap(library.books.first { $0.id == categorized.id })
            try library.categorize(current, as: example.customName)
            let reopened = Library(root: root)
            let all = ShelfInventory(reopened.books, selected: nil)
            XCTAssertEqual(all.counts[""], 1)
            XCTAssertEqual(all.counts[example.customName], 1)
            XCTAssertEqual(ShelfInventory(reopened.books, selected: "").visibleIDs, [uncategorized.id])
            XCTAssertEqual(ShelfInventory(reopened.books, selected: example.customName).visibleIDs, [categorized.id])

            let locale = Locale(identifier: example.locale)
            let labels = ShelfCategoryLabels(all, copy: example.copy, locale: locale)
            let system = labels.caption(for: "", defaultName: "")
            let custom = labels.caption(for: example.customName, defaultName: "")
            XCTAssertEqual(system.name, example.systemName)
            XCTAssertEqual(custom.name, example.customName)
            XCTAssertEqual(system.source, example.copy.shelfCategorySystem)
            XCTAssertEqual(custom.source, example.copy.shelfCategoryCustom)
            XCTAssertNotEqual(system.spokenName, custom.spokenName)
            XCTAssertNil(labels.caption(for: nil, defaultName: example.copy.boards).source)
            XCTAssertNil(labels.caption(for: "Other", defaultName: "").source)

            let original = try XCTUnwrap(reopened.books.first { $0.id == uncategorized.id })
            let grouped = try XCTUnwrap(reopened.books.first { $0.id == categorized.id })
            XCTAssertNil(original.category)
            XCTAssertEqual(grouped.category, example.customName)
            XCTAssertEqual(grouped.name, categorized.name)
            XCTAssertEqual(try Data(contentsOf: original.store.url), looseBytes)
            XCTAssertEqual(try Data(contentsOf: grouped.store.url), groupedBytes)
            let onlyCustom = ShelfCategoryLabels(ShelfInventory([grouped], selected: example.customName),
                                               copy: example.copy, locale: locale)
            XCTAssertNil(onlyCustom.caption(for: example.customName, defaultName: "").source)
        }
    }

    @MainActor
    func testShelfRenameDoesNotSwitchOrReviveAnotherBoard() throws {
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root)
        let first = library.current
        try library.categorize(first, as: "音乐")
        try library.create(Board(), title: "Reading")
        let active = library.current
        try library.rename(first, to: "  乐理  ")
        XCTAssertEqual(library.current, active)
        let renamed = try XCTUnwrap(library.books.first { $0.id == first.id })
        XCTAssertEqual(renamed.name, "乐理")
        XCTAssertEqual(renamed.category, "音乐")
        XCTAssertEqual(renamed.waitingForName, false)
        try library.rename(renamed, to: "  \n ")
        let reloaded = Library(root: root)
        XCTAssertEqual(reloaded.current, active)
        XCTAssertEqual(reloaded.books.last, renamed)
        try library.archive(renamed)
        XCTAssertThrowsError(try library.rename(renamed, to: "Archived"))
        try library.activate(subject: "other-workspace")
        XCTAssertThrowsError(try library.rename(active, to: "Cross-workspace"))
    }
}

extension BoardTests {
    func testJournalReplaysOnceAndCannotFollowANewerCheckpoint() throws {
        let id = try store.save(Board(drawing: sample()))
        let before = try Data(contentsOf: store.url)
        let tail = store.url.appendingPathExtension("ink")
        try store.saveSuffix(sample().strokes, zoom: 2, center: .zero, base: id)
        XCTAssertEqual(try Data(contentsOf: store.url), before)
        XCTAssertEqual(try store.load().drawing.strokes.count, 2)
        let interrupted = try Data(contentsOf: tail)
        try store.save(store.load())
        try interrupted.write(to: tail)
        XCTAssertEqual(try store.load().drawing.strokes.count, 2)
        XCTAssertEqual(try store.load().zoom, 2)
        XCTAssertThrowsError(try store.save(Board(zoom: .nan)))
        XCTAssertEqual(try store.load().drawing.strokes.count, 2)
    }

    @MainActor
    func testAutomaticHistoryBoundAndIsolation() throws {
        let library = Library(root: store.url.deletingLastPathComponent())
        let book = library.current
        try book.store.save(Board(drawing: sample()))
        try library.snapshotHistory(reason: "manual")
        for i in 0..<15 {
            try book.store.archiveAutosave(now: Date().addingTimeInterval(Double(i) * 301))
        }
        let history = try library.revisions()
        XCTAssertEqual(history.filter { $0.reason == "auto" }.count, 12)
        XCTAssertTrue(history.contains { $0.reason == "manual" })
        let entry = try XCTUnwrap(history.first)
        let copy = try library.restore(entry)
        XCTAssertEqual(try copy.store.load().drawing.strokes.count, 1)
        XCTAssertEqual(library.current.id, book.id)
        try library.activate(subject: "other")
        XCTAssertThrowsError(try library.restore(entry))
    }
}

extension BoardTests {
    func testInkLayoutAndMathPreserveInput() throws {
        let original = sample()
        var second = sample().strokes[0]
        second.transform = CGAffineTransform(translationX: 25, y: 60)
        let ink = PKDrawing(strokes: original.strokes + [second])
        let output = InkArrangement(ink, groups: [:]).arranged(.lines, factor: 1)
        XCTAssertEqual(output.strokes[0].renderBounds.minX, output.strokes[1].renderBounds.minX, accuracy: 0.01)
        XCTAssertEqual(output.strokes.map(\.groupKey), ink.strokes.map(\.groupKey))
        XCTAssertEqual(ink.strokes[1].transform.tx, 25)
        XCTAssertEqual(InkMath.latex("√(x−1)"), "\\sqrt{x-1}")
        XCTAssertEqual(InkMath.latex("a/b"), "\\frac{a}{b}")
        let points = InkMath.curve("f(x)=\\sqrt{x+1}")
        XCTAssertEqual(points.count, 241)
        XCTAssertEqual(points.dropFirst(120).first ?? nil, 1)
        XCTAssertTrue(InkMath.curve("x+alert(1)").isEmpty)
    }
}

extension BoardTests {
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
}

extension BoardTests {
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

    @MainActor
    func testCorruptJournalRecoversPreviousBaseAndSuffixWithoutOverwriting() throws {
        let library = Library(root: store.url.deletingLastPathComponent())
        let book = library.current
        let base = try book.store.save(Board(drawing: sample()))
        try book.store.saveSuffix(sample().strokes, zoom: 3, center: .zero, base: base)
        let next = try book.store.save(Board(drawing: sample()))
        try book.store.saveSuffix([], zoom: 4, center: .zero, base: next)
        let current = try Data(contentsOf: book.store.url)
        let tail = book.store.url.appendingPathExtension("ink")
        let damaged = Data([1, 2])
        try damaged.write(to: tail, options: .atomic)
        XCTAssertThrowsError(try book.store.load())
        try library.recoverPrevious(book)
        XCTAssertNotEqual(library.current.id, book.id)
        let restored = try library.current.store.load()
        XCTAssertEqual(restored.zoom, 3)
        XCTAssertEqual(restored.drawing.strokes.count, 2)
        XCTAssertEqual(try Data(contentsOf: book.store.url), current)
        XCTAssertEqual(try Data(contentsOf: tail), damaged)
        XCTAssertThrowsError(try library.recoverPrevious(book))
    }
}

extension BoardTests {
    func testGraphPowerBindsBeforeUnarySignWithoutChangingSpreadsheets() {
        let values = InkMath.curve("y=-x^2")
        XCTAssertEqual(values.count, 241)
        XCTAssertEqual(values.dropFirst(160).first ?? nil, -4)
        XCTAssertEqual(SheetFormula.curveValue("(-2)^2"), 4)
        XCTAssertEqual(SheetFormula.curveValue("2^-2"), 0.25)
        XCTAssertEqual(SheetFormula.curveValue("2^3^2"), 512)
        XCTAssertEqual(SheetFormula.arithmetic("-2^2"), 4)
    }

    func testSpacedAndTabularLayoutKeepSeparatedGroupMembersTogether() {
        let left = sample().strokes[0]
        var right = sample().strokes[0]
        right.transform = CGAffineTransform(translationX: 150, y: 0)
        let group = [left.groupKey: "one"].merging([right.groupKey: "one"]) { old, _ in old }
        let layout = InkArrangement(PKDrawing(strokes: [left, right]), groups: group)
        for mode in [InkArrangement.Mode.spacing, .table] {
            let result = layout.arranged(mode, factor: 2).strokes
            XCTAssertEqual(result[1].transform.tx - result[0].transform.tx, 150, accuracy: 0.01)
        }
    }

    @MainActor
    func testSystemNavigationWaitsForLoadButCanLeaveDamagedBoard() throws {
        try FileManager.default.createDirectory(at: store.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([0]).write(to: store.url)
        let c = CanvasController(store: store)
        XCTAssertFalse(c.isViewLoaded)
        XCTAssertTrue(c.canLeaveWithoutLoading)
        XCTAssertFalse(c.canLeaveAfterLoad)
        c.loadViewIfNeeded()
        XCTAssertFalse(c.canLeaveWithoutLoading)
        c.restore()
        XCTAssertFalse(c.ready)
        XCTAssertTrue(c.canLeaveAfterLoad)
        XCTAssertEqual(try Data(contentsOf: store.url), Data([0]))
    }

    @MainActor
    func testInactivitySavePersistsLatestEditAcrossTransition() async throws {
        try store.save(Board())
        let controller = CanvasController(store: store)
        controller.view.frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        controller.view.layoutIfNeeded()
        if !controller.ready { controller.restore() }
        var block = BoardBlock(kind: .text, text: "before inactivity")
        controller.apply(block)
        controller.saveForInactivity()
        block.text = "latest after first save started"
        controller.apply(block, centerNew: false)
        controller.saveForInactivity()
        for _ in 0..<80 {
            if controller.status == .saved { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(controller.status, .saved)
        XCTAssertEqual(try store.load().blocks.map(\.text), [block.text])
    }

    @MainActor
    func testPendingAutosaveAndSynchronousSaveCannotAdoptAnExternalCheckpoint() throws {
        try store.save(Board())
        let controller = openBoard()
        if !controller.ready { controller.restore() }
        let local = BoardBlock(kind: .text, text: "uncommitted local edit")
        controller.apply(local)
        let external = BoardBlock(kind: .text, text: "external replacement")
        try store.save(Board(blocks: [external]))
        let externalFiles = try store.journalFiles()

        // Queue the stale autosave, then force a synchronous save before its
        // main-queue completion can run. Neither may adopt the external ticket.
        controller.saveForInactivity()
        controller.save()
        XCTAssertEqual(controller.status, .failed)
        XCTAssertEqual(controller.saveFailure, .conflict)
        XCTAssertEqual(try store.journalFiles(), externalFiles)
        XCTAssertEqual(try store.load().blocks.map(\.text), [external.text])
        XCTAssertEqual(controller.allBlocks.map(\.text), [local.text])
    }

    @MainActor
    func testAutosaveCheckpointsRestoredPageInkBeforeNewStrokes() async throws {
        let rect = CGRect(x: 0, y: 0, width: 240, height: 300)
        let pdf = UIGraphicsPDFRenderer(bounds: rect).pdfData { $0.beginPage() }
        var file = BoardBlock(kind: .pdf, frame: rect, data: pdf, pdfSizes: [rect.size])
        var note = sample().strokes[0]
        note.transform = CGAffineTransform(translationX: -4000, y: -4000)
        file.pageInk = [0: PKDrawing(strokes: [note]).dataRepresentation()]
        try store.save(Board(blocks: [file]))
        let c = CanvasController(store: store)
        c.view.frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        c.view.layoutIfNeeded()
        if !c.ready { c.restore() }
        XCTAssertEqual(c.drawing.strokes.count, 1)
        let point = CGPoint(x: c.drawing.bounds.midX, y: c.drawing.bounds.midY)
        var model = InkModel(zoom: 1, size: 4, angle: 0, instrument: .pen)
        model.update([InkSample(point: point, time: 0, force: 0.5, altitude: .pi / 2, azimuth: 0, roll: 0)], ending: true)
        c.appendInk(try XCTUnwrap(model.stroke(color: .blue)))
        for _ in 0..<100 {
            if c.status == .saved { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(c.status, .saved)
        let loaded = try store.load()
        XCTAssertNil(loaded.blocks.first?.pageInk)
        XCTAssertEqual(loaded.drawing.strokes.count, 2)
        XCTAssertTrue(loaded.drawing.strokes.last?.hasMilesFootprint == true)
    }
}

extension BoardTests {
    func testNativeJournalRequiresUnchangedPrefix() throws {
        let old = sample()
        let addition = sample()
        var current = old
        current.strokes.append(contentsOf: addition.strokes)
        let suffix = try XCTUnwrap(BoardStore.verifiedAppend(current, after: old))
        XCTAssertEqual(suffix.count, 1)
        let base = try store.save(Board(drawing: old))
        try store.saveSuffix(suffix, zoom: 1, center: Board().center, base: base)
        XCTAssertEqual(try store.load().drawing.strokes.count, 2)
        current.strokes[0].transform = CGAffineTransform(translationX: 40, y: 0)
        XCTAssertNil(BoardStore.verifiedAppend(current, after: old))
        XCTAssertNil(BoardStore.verifiedAppend(old, after: current))
        XCTAssertNil(BoardStore.verifiedAppend(old, after: old))
    }

    @MainActor
    private func awaitAutosave(_ board: CanvasController) async throws {
        for _ in 0..<100 where board.status != .saved {
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertEqual(board.status, .saved)
    }

    @MainActor
    func testNativeAppendAndViewportAutosavesKeepCumulativeInk() async throws {
        let seed = sample()
        try store.save(Board(drawing: seed))
        let checkpoint = try Data(contentsOf: store.url)
        let board = openBoard()
        if !board.ready { board.restore() }

        for dx in [CGFloat(32), 64] {
            board.canvasViewDidBeginUsingTool(board.canvas)
            var live = board.canvas.drawing
            let nib = sample().transformed(using: CGAffineTransform(translationX: board.inkOrigin.x + dx,
                                                                    y: board.inkOrigin.y)).strokes[0]
            live.strokes.append(nib)
            board.canvas.drawing = live
            board.canvasViewDrawingDidChange(board.canvas)
            board.canvasViewDidEndUsingTool(board.canvas)
            try await awaitAutosave(board)
            XCTAssertEqual(try Data(contentsOf: store.url), checkpoint)
            let saved = try store.load()
            XCTAssertEqual(saved.drawing.strokes.count, dx == 32 ? 2 : 3)
            let stroke = try XCTUnwrap(saved.drawing.strokes.last)
            let first = try XCTUnwrap(stroke.path.first)
            XCTAssertEqual(first.location.applying(stroke.transform).x, 4080 + dx, accuracy: 0.01)
        }

        let revision = board.savedContentRevision
        board.setZoom(1.75)
        try await awaitAutosave(board)
        XCTAssertEqual(try Data(contentsOf: store.url), checkpoint)
        let afterPan = try store.load()
        XCTAssertEqual(afterPan.drawing.strokes.count, 3)
        XCTAssertEqual(afterPan.zoom, 1.75, accuracy: 0.01)
        XCTAssertEqual(board.savedContentRevision, revision)
    }

    @MainActor
    func testNativeAppendWithCorrectionInSavedTailWritesNewCheckpoint() async throws {
        try store.save(Board(drawing: sample()))
        let checkpoint = try Data(contentsOf: store.url)
        let board = openBoard()
        if !board.ready { board.restore() }

        board.canvasViewDidBeginUsingTool(board.canvas)
        var first = board.canvas.drawing
        first.strokes.append(sample().transformed(using: CGAffineTransform(
            translationX: board.inkOrigin.x, y: board.inkOrigin.y)).strokes[0])
        board.canvas.drawing = first
        board.canvasViewDrawingDidChange(board.canvas)
        board.canvasViewDidEndUsingTool(board.canvas)
        try await awaitAutosave(board)
        XCTAssertEqual(try Data(contentsOf: store.url), checkpoint)

        // Simulate a delayed correction on a previously journaled stroke
        // arriving in the same native transaction as an additional stroke.
        board.canvasViewDidBeginUsingTool(board.canvas)
        var corrected = board.canvas.drawing
        corrected.strokes[1].transform = corrected.strokes[1].transform.translatedBy(x: 25, y: 0)
        corrected.strokes.append(first.strokes[1])
        board.canvas.drawing = corrected
        board.canvasViewDrawingDidChange(board.canvas)
        board.canvasViewDidEndUsingTool(board.canvas)
        try await awaitAutosave(board)
        XCTAssertNotEqual(try Data(contentsOf: store.url), checkpoint)
        XCTAssertTrue(store.journalStamp.isEmpty)
        let loaded = try store.load()
        XCTAssertEqual(loaded.drawing.strokes.count, 3)
        let changed = loaded.drawing.strokes[1]
        XCTAssertEqual(try XCTUnwrap(changed.path.first).location.applying(changed.transform).x, 4105, accuracy: 0.01)
    }

    @MainActor
    func testViewportReusesExactCommittedInkAndRejectsStaleArchive() throws {
        let base = try store.save(Board())
        var brush = InkModel(zoom: 1, size: 4, angle: 0, instrument: .pen)
        brush.update([InkSample(point: .zero, time: 0, force: 0.5, altitude: .pi / 2, azimuth: 0, roll: 0)],
                     ending: true)
        let solid = try XCTUnwrap(brush.stroke(color: .blue))
        XCTAssertTrue(solid.hasMilesFootprint)
        let suffix = BoardStore.InkSuffix(sample().strokes + [solid])
        let first = try store.saveInkSuffix(suffix, zoom: 1, center: .zero, base: base,
                                            expected: store.journalFiles())
        let journal = store.url.appendingPathExtension("ink")
        func envelope() throws -> [String: Any] {
            let raw = try Data(contentsOf: journal)
            let header = Data(base.uuidString.utf8)
            XCTAssertTrue(raw.starts(with: header))
            let plist = try PropertyListSerialization.propertyList(from: Data(raw.dropFirst(header.count)),
                                                                    options: [], format: nil)
            return try XCTUnwrap(plist as? [String: Any])
        }
        let before = try envelope()
        let center = CGPoint(x: 75, y: 132)
        let moved = try store.saveInkSuffix(first.suffix, zoom: 2, center: center, base: base, expected: first.files)
        let after = try envelope()
        XCTAssertEqual(try XCTUnwrap(before["strokes"] as? Data), try XCTUnwrap(after["strokes"] as? Data))
        XCTAssertEqual(before["solidIndices"] as? [Int], [1])
        XCTAssertEqual(after["solidIndices"] as? [Int], [1])
        let board = try store.load()
        XCTAssertEqual(board.center, center)
        XCTAssertEqual(board.zoom, 2)
        XCTAssertEqual(board.drawing.strokes.count, suffix.strokes.count)
        // Neither the old receipt nor pairing an old ticket with a newer receipt may overwrite the new journal.
        for receipt in [first.files, moved.files] {
            XCTAssertThrowsError(try store.saveInkSuffix(first.suffix, zoom: 3, center: .zero, base: base,
                                                         expected: receipt)) { XCTAssertTrue($0 is BoardStore.SaveConflict) }
        }
        XCTAssertThrowsError(try store.saveInkSuffix(moved.suffix, zoom: 3, center: .zero, base: UUID(),
                                                     expected: moved.files))
        var otherBook = try XCTUnwrap(store)
        otherBook.bookID = UUID()
        XCTAssertThrowsError(try otherBook.saveInkSuffix(moved.suffix, zoom: 3, center: .zero, base: base,
                                                         expected: moved.files))
        XCTAssertEqual(try store.journalFiles(), moved.files)
    }

    func testJournalLimitIncludesExistingTailAndRejectsOldTicket() throws {
        let ink = sample()
        let base = try store.save(Board(drawing: ink))
        let oldTicket = try store.journalFiles()
        var larger = ink
        larger.strokes.append(contentsOf: ink.strokes)
        let last = try XCTUnwrap(ink.strokes.last)
        XCTAssertEqual(BoardStore.cumulativeSuffix(larger, after: ink,
                                                     keeping: Array(repeating: last, count: 127), origin: .zero)?.count, 128)
        XCTAssertNil(BoardStore.cumulativeSuffix(larger, after: ink,
                                                  keeping: Array(repeating: last, count: 128), origin: .zero))
        try store.saveSuffix(ink.strokes, zoom: 2, center: .zero, base: base, expected: oldTicket)
        XCTAssertThrowsError(try store.saveSuffix([], zoom: 3, center: .zero, base: base, expected: oldTicket))
        XCTAssertEqual(try store.load().drawing.strokes.count, 2)
        XCTAssertEqual(try store.load().zoom, 2)
        let previous = try store.journalFiles()
        _ = try store.save(Board(drawing: larger, zoom: 4))
        XCTAssertThrowsError(try store.saveSuffix([], zoom: 5, center: .zero, base: base, expected: previous))
        XCTAssertThrowsError(try store.save(Board(drawing: ink, zoom: 5), expected: previous)) {
            XCTAssertTrue($0 is BoardStore.SaveConflict)
        }
        XCTAssertEqual(try store.load().zoom, 4)
    }

    @MainActor
    func testReopenedJournalCompactsBeforeAnotherSave() async throws {
        let base = try store.save(Board(drawing: sample()))
        try store.saveSuffix(sample().strokes, zoom: 2, center: CGPoint(x: 4080, y: 4100), base: base)
        XCTAssertNil(try store.load().baseline)
        let reopened = openBoard()
        if !reopened.ready { reopened.restore() }
        reopened.setZoom(2.5)
        try await awaitAutosave(reopened)
        let saved = try store.load()
        XCTAssertEqual(saved.drawing.strokes.count, 2)
        XCTAssertEqual(saved.zoom, 2.5, accuracy: 0.01)
        XCTAssertTrue(store.journalStamp.isEmpty)
    }

    @MainActor
    func testViewportSaveDoesNotHidePendingContentOrTriggerIndexing() async throws {
        try store.save(Board())
        let board = openBoard()
        if !board.ready { board.restore() }
        for level in 1...20 { board.setZoom(1 + CGFloat(level) / 20) }
        board.save()
        XCTAssertEqual(board.savedContentRevision, 0)
        XCTAssertEqual(try store.load().zoom, 2, accuracy: 0.01)
        board.replaceInk(sample())
        board.setZoom(1.5)
        let start = ContinuousClock.now
        while board.status == .pending && start.duration(to: .now) < .seconds(8) {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(board.status, .saved)
        XCTAssertGreaterThan(board.savedContentRevision, 0)
        let saved = try store.load()
        XCTAssertEqual(saved.drawing.strokes.count, 1)
        XCTAssertEqual(saved.zoom, 1.5, accuracy: 0.01)
    }
}

extension BoardTests {
    func testQuickFormulaUsesFormalGraphExpression() throws {
        let curve = InkMath.curve("y=sin(x)")
        XCTAssertEqual(curve.count, 241)
        let graph = try XCTUnwrap(GraphFunction(GraphLayer(kind: .formula, text: "y=sin(x)"), MathGraph()))
        XCTAssertEqual(try XCTUnwrap(curve[140]), graph.eval(1), accuracy: 1e-9)
        XCTAssertNil(InkMath.curve("y=1/x")[120])
        XCTAssertNil(InkMath.curve("y=sqrt(x)")[100])
        XCTAssertTrue(InkMath.curve("x^2+y^2=4").isEmpty)
    }
}

extension BoardTests {
    @MainActor
    func testHistoryFileSummaryDoesNotCountUnknownOrOverflowAsFreeSpace() {
        var summary = NotebookHistoryFileSummary()
        summary.include(bytes: 100, reason: "auto"); summary.include(bytes: 200, reason: "manual")
        summary.include(bytes: 40, reason: "conflict"); summary.include(bytes: 10, reason: "legacy")
        XCTAssertEqual(summary.bytes, 350)
        XCTAssertEqual([summary.automatic, summary.manual, summary.other], [1, 1, 2])
        summary.include(bytes: 0, reason: "auto")
        summary.include(bytes: 30, reason: "auto")
        XCTAssertNil(summary.bytes)
        var overflow = NotebookHistoryFileSummary()
        overflow.include(bytes: Int.max, reason: "manual")
        overflow.include(bytes: 1, reason: "cloud")
        XCTAssertNil(overflow.bytes)
    }

    @MainActor
    func testLocalHistoryListingDistinguishesReadFailureEmptyAndRestorableSnapshots() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(root: root), original = library.current
        let empty = NotebookHistoryListing { try library.revisions() }
        guard case .ready(let first, _) = empty, first.isEmpty else { return XCTFail("Expected verified empty listing") }
        // Use a real local directory error, not a mock or permission modes that
        // vary by simulator volume. A file at the history root is not "no versions".
        let historyRoot = original.directory.appending(path: "History")
        try FileManager.default.createDirectory(at: original.directory, withIntermediateDirectories: true)
        try Data([1]).write(to: historyRoot, options: .withoutOverwriting)
        let failure = NotebookHistoryListing { try library.revisions() }
        guard case .failed = failure else { return XCTFail("Read error must not appear as an empty history") }
        try FileManager.default.removeItem(at: historyRoot) // Only this test's one-byte sentinel.
        // A stale directory link must not be classified as a verified empty history.
        try FileManager.default.createSymbolicLink(at: historyRoot, withDestinationURL: root.appending(path: "absent-fixture"))
        XCTAssertThrowsError(try library.revisions())
        try FileManager.default.removeItem(at: historyRoot)
        try original.store.save(Board(blocks: [BoardBlock(kind: .text, text: "Original fixture")]))
        try library.snapshotHistory(reason: "manual")
        try library.snapshotHistory(reason: "conflict")
        let before = try library.revisions()
        let read = NotebookHistoryListing { try library.revisions() }
        guard case .ready(let rows, let summary) = read else { return XCTFail("Expected verified history") }
        XCTAssertEqual(Set(rows.map(\.id)), Set(before.map(\.id)))
        XCTAssertEqual(summary.bytes, rows.reduce(Int64(0)) { $0 + Int64($1.size) })
        XCTAssertEqual([summary.automatic, summary.manual, summary.other], [0, 1, 1])
        let copy = try library.restore(XCTUnwrap(rows.first { $0.reason == "conflict" }))
        XCTAssertNotEqual(copy.id, original.id)
        XCTAssertEqual(try copy.store.load().blocks.first?.text, "Original fixture")
        XCTAssertEqual(try original.store.load().blocks.first?.text, "Original fixture")
    }
}

extension BoardTests {
    @MainActor
    func testFailedCheckpointOrJournalKeepsTheSavedCopyAndRetryCommitsOnce() async throws {
        for code in [CocoaError.Code.fileWriteOutOfSpace, .fileWriteNoPermission] {
            for point in [BoardStore.WritePoint.checkpoint, .journal] {
                store = BoardStore(url: store.url.deletingLastPathComponent().appending(path: UUID().uuidString))
                let block = BoardBlock(kind: .text, text: "before")
                let rect = CGRect(x: 0, y: 0, width: 240, height: 300)
                let data = UIGraphicsPDFRenderer(bounds: rect).pdfData { $0.beginPage() }
                let pdf = BoardBlock(kind: .pdf, frame: rect, data: data, pdfSizes: [rect.size])
                try store.save(Board(drawing: sample(), blocks: [block, pdf]))
                let old = try store.journalFiles()
                let fail = OSAllocatedUnfairLock(initialState: true)
                let attempts = OSAllocatedUnfairLock(initialState: 0)
                store.beforeWrite = { actual in
                    guard fail.withLock({ $0 }) else { return }
                    if attempts.withLock({ $0 }) == 0, actual != point { return }
                    attempts.withLock { $0 += 1 }
                    throw CocoaError(code)
                }
                let editor = openBoard()
                if !editor.ready { editor.restore() }
                if point == .checkpoint {
                    var edited = block
                    edited.text = "after"
                    editor.apply(edited)
                    editor.save()
                } else {
                    // Same append path as the native incremental drawing test.
                    editor.canvasViewDidBeginUsingTool(editor.canvas)
                    var drawing = editor.canvas.drawing
                    let origin = editor.inkOrigin
                    drawing.strokes.append(sample().transformed(using: .init(translationX: origin.x + 32,
                                                                              y: origin.y)).strokes[0])
                    editor.canvas.drawing = drawing
                    editor.canvasViewDrawingDidChange(editor.canvas)
                    editor.canvasViewDidEndUsingTool(editor.canvas)
                    let deadline = ContinuousClock.now + .seconds(5)
                    while editor.status == .pending && ContinuousClock.now < deadline {
                        try await Task.sleep(for: .milliseconds(20))
                    }
                }
                XCTAssertEqual(editor.status, .failed)
                XCTAssertEqual(attempts.withLock { $0 }, 1)
                XCTAssertEqual(try store.journalFiles(), old)
                XCTAssertEqual(try store.load().drawing.strokes.count, 1)
                XCTAssertEqual(try store.load().blocks.first?.text, "before")
                XCTAssertEqual(try store.load().blocks.last?.data, data)
                // Switching notebooks requires a synchronous checkpoint, even after a journal failure.
                editor.save()
                XCTAssertEqual(editor.status, .failed)
                XCTAssertEqual(attempts.withLock { $0 }, 2)
                XCTAssertEqual(try store.journalFiles(), old)
                editor.saveForInactivity()
                let limit = ContinuousClock.now + .seconds(5)
                while attempts.withLock({ $0 }) < 3 && ContinuousClock.now < limit {
                    try await Task.sleep(for: .milliseconds(20))
                }
                XCTAssertEqual(attempts.withLock { $0 }, 3)
                XCTAssertEqual(try store.journalFiles(), old)
                let text = point == .checkpoint ? "after" : "before"
                let count = point == .journal ? 2 : 1
                XCTAssertEqual(editor.blocks.first?.text, text)
                XCTAssertEqual(editor.drawing.strokes.count, count)
                fail.withLock { $0 = false }
                editor.save()
                XCTAssertEqual(editor.status, .saved)
                let saved = try store.load()
                XCTAssertEqual(saved.blocks.map(\.id), [block.id, pdf.id])
                XCTAssertEqual(saved.blocks.first?.text, text)
                XCTAssertEqual(saved.blocks.last?.data, data)
                XCTAssertEqual(saved.drawing.strokes.count, count)
            }
        }
    }

    @MainActor
    func testCompletedAudioRecoversOnceAcrossFailedSaveAndInterruptedCleanup() throws {
        let fm = FileManager.default
        let folder = store.url.appendingPathExtension("voice")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "00000.m4a")
        func writeClip() throws {
            let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64000]
            let writer = try AVAudioFile(forWriting: url, settings: settings)
            let audio = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: writer.processingFormat, frameCapacity: 22050))
            audio.frameLength = audio.frameCapacity
            let samples = try XCTUnwrap(audio.floatChannelData)[0]
            for n in 0..<Int(audio.frameLength) { samples[n] = 0.1 * sin(Float(n) * 0.0627) }
            try writer.write(from: audio)
        }
        try writeClip()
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
        XCTAssertEqual(try store.load().blocks.first?.recording?.clips.count, 1)
        XCTAssertEqual(try Data(contentsOf: url), clip.audio)
        store.beforeWrite = nil
        let retry = launch()
        XCTAssertEqual(retry.status, .saved)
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
}

extension BoardTests {
    func testLocalSaveFailureDoesNotGuessThatEveryErrorMeansFullDisk() {
        typealias Cause = CanvasController.SaveFailure
        XCTAssertEqual(Cause(CocoaError(.fileWriteOutOfSpace)), .space)
        XCTAssertEqual(Cause(CocoaError(.fileWriteNoPermission)), .access)
        XCTAssertEqual(Cause(NSError(domain: NSPOSIXErrorDomain, code: Int(EROFS))), .access)
        XCTAssertEqual(Cause(BoardStore.SaveConflict()), .conflict)
        XCTAssertEqual(Cause(CocoaError(.fileWriteUnknown)), .other)
    }

    @MainActor
    func testUnsavedRecoveryOpensTheNewCopyAndNeverReplacesTheSourceFile() throws {
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root), source = library.current
        let onDisk = BoardBlock(kind: .text, text: "Original")
        let inMemory = BoardBlock(kind: .text, text: "Not saved to original")
        try source.store.save(Board())
        let editor = CanvasController(store: source.store)
        editor.view.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        editor.view.setNeedsLayout(); editor.view.layoutIfNeeded()
        if !editor.ready { editor.restore() }
        editor.apply(inMemory)
        try source.store.save(Board(blocks: [onDisk]))
        let original = try source.store.journalFiles()
        editor.save()
        XCTAssertEqual(editor.saveFailure, .conflict)
        let copy = try library.openRecoveryCopy(editor.recoveryScene(for: source), of: source,
                                                workspace: library.workspace)
        XCTAssertEqual(editor.status, .failed)
        XCTAssertEqual(editor.allBlocks.map(\.text), [inMemory.text])
        XCTAssertThrowsError(try editor.recoveryScene(for: copy))
        XCTAssertNotEqual(copy.id, source.id)
        XCTAssertEqual(library.current.id, copy.id)
        XCTAssertEqual(try source.store.journalFiles(), original)
        XCTAssertEqual(try source.store.load().blocks.map(\.text), [onDisk.text])
        XCTAssertEqual(try copy.store.load().blocks.map(\.text), [inMemory.text])
        let count = library.books.count
        XCTAssertThrowsError(try library.openRecoveryCopy(Board(), of: copy, workspace: "wrong-space"))
        XCTAssertThrowsError(try library.openRecoveryCopy(Board(), of: source, workspace: library.workspace))
        XCTAssertEqual(library.books.count, count)
    }
}

extension BoardTests {
    @MainActor
    func testRecoveryCopyRollsBackOnlyItsNewAudioWhenShelfCannotCommit() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let library = Library(root: root), source = library.current
        let bytes = Data([0, 0, 0, 24]) + Data("ftypM4A ".utf8) + Data(repeating: 123, count: 2_048)
        let clip = Recording.Clip(duration: 1, audio: bytes)
        let recording = BoardBlock(kind: .recording, recording: Recording(clips: [clip]))
        let sheet = CGRect(x: 0, y: 0, width: 240, height: 300)
        let pdfBytes = UIGraphicsPDFRenderer(bounds: sheet).pdfData { renderer in
            renderer.beginPage()
            renderer.cgContext.fill(CGRect(x: 18, y: 27, width: 30, height: 18))
        }
        let pdf = BoardBlock(kind: .pdf, frame: sheet, data: pdfBytes, pdfSizes: [sheet.size])
        let original = Board(blocks: [recording, pdf, .init(kind: .text, text: "Original")])
        let stroke = try XCTUnwrap(sample().strokes.first)
        let edits = Board(drawing: PKDrawing(strokes: [
            stroke, try XCTUnwrap(sample().transformed(using: .init(translationX: 31, y: 0)).strokes.first)
        ]), blocks: [recording, pdf, .init(kind: .text, text: "Edited but not saved")])
        let checkpoint = try source.store.save(original, sharePDF: false)
        let checkpointReceipt = try source.store.journalFiles()
        let receipt = try source.store.saveSuffix([stroke], zoom: original.zoom, center: original.center,
                                                   base: checkpoint, expected: checkpointReceipt)
        XCTAssertNotNil(receipt.base)
        XCTAssertNotNil(receipt.suffix)
        let journal = source.store.url.appendingPathExtension("ink")
        let journalBytes = try Data(contentsOf: journal)
        let sourceAudio = source.store.url.appendingPathExtension("audio").appending(path: clip.digest + ".m4a")
        let shared = source.store.assetFolder
        try fm.createDirectory(at: shared, withIntermediateDirectories: true)
        let sentinel = shared.appending(path: "other-notebook-fixture")
        try Data([19, 20]).write(to: sentinel, options: .withoutOverwriting)
        let sourceBytes = try Data(contentsOf: source.store.url)

        // Make the final atomic manifest write fail on a real local directory,
        // not via chmod (which behaves differently on a simulator volume).
        let index = root.appending(path: "Library.json")
        let safeIndex = root.appending(path: "fixture-original-library.json")
        try fm.moveItem(at: index, to: safeIndex)
        try fm.createDirectory(at: index, withIntermediateDirectories: false)
        func entries() throws -> Set<String> { Set(try fm.contentsOfDirectory(atPath: root.path)) }
        let before = try entries()
        for _ in 0..<2 {
            XCTAssertThrowsError(try library.openRecoveryCopy(edits, of: source, workspace: library.workspace))
            XCTAssertEqual(try entries(), before, "A failed attempt must not leave a new notebook or its audio folder.")
            XCTAssertEqual(library.current.id, source.id)
            XCTAssertEqual(library.books.map(\.id), [source.id])
            XCTAssertEqual(try source.store.journalFiles(), receipt)
            XCTAssertEqual(try Data(contentsOf: source.store.url), sourceBytes)
            XCTAssertEqual(try Data(contentsOf: journal), journalBytes)
            XCTAssertEqual(try source.store.load().blocks.first(where: { $0.kind == .pdf })?.data, pdfBytes)
            XCTAssertEqual(try Data(contentsOf: sourceAudio), bytes)
            XCTAssertEqual(try Data(contentsOf: sentinel), Data([19, 20]))
        }
        try fm.removeItem(at: index) // only this fixture's own known empty directory
        try fm.moveItem(at: safeIndex, to: index)
        let copy = try library.openRecoveryCopy(edits, of: source, workspace: library.workspace)
        XCTAssertNotEqual(copy.id, source.id)
        let reopened = Library(root: root)
        XCTAssertEqual(reopened.current.id, copy.id)
        let saved = try reopened.current.store.load()
        XCTAssertEqual(saved.blocks.first?.recording?.clips.first?.audio, bytes)
        XCTAssertEqual(saved.blocks.first(where: { $0.kind == .pdf })?.data, pdfBytes)
        XCTAssertEqual(saved.blocks.last?.text, "Edited but not saved")
        XCTAssertEqual(saved.drawing.strokes.count, 2)
        XCTAssertEqual(try source.store.load().blocks.last?.text, "Original")
        XCTAssertEqual(try source.store.load().drawing.strokes.count, 1)
        XCTAssertEqual(try source.store.journalFiles(), receipt)
        XCTAssertEqual(try Data(contentsOf: source.store.url), sourceBytes)
        XCTAssertEqual(try Data(contentsOf: journal), journalBytes)
        XCTAssertEqual(try Data(contentsOf: sourceAudio), bytes)
    }
}

extension BoardTests {
    func testRecoveryPublicationNeverUnlinksAReplacedOrPreexistingItem() throws {
        let fm = FileManager.default, root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let stagedFolder = root.appending(path: "private-staging")
        try fm.createDirectory(at: stagedFolder, withIntermediateDirectories: true)
        let id = UUID(), filename = id.uuidString + ".mwpk"
        let candidate = BoardStore(url: root.appending(path: filename), bookID: id)
        let staged = BoardStore(url: stagedFolder.appending(path: filename), bookID: id)
        let destAudio = candidate.url.appendingPathExtension("audio")
        let other = root.appending(path: "other")
        try fm.createDirectory(at: other, withIntermediateDirectories: false)
        let witness = other.appending(path: "do-not-touch")
        try Data([21]).write(to: witness, options: .withoutOverwriting)
        let bytes = Data([0, 0, 0, 24]) + Data("ftypM4A ".utf8) + Data(repeating: 2, count: 32)
        let clip = Recording.Clip(duration: 1, audio: bytes)
        let edited = Board(blocks: [.init(kind: .recording, recording: Recording(clips: [clip]))])
        try staged.save(edited, sharePDF: false)
        try fm.createSymbolicLink(at: destAudio, withDestinationURL: other)
        XCTAssertThrowsError(try candidate.publishFreshRecovery(from: staged, clipDigests: [clip.digest]) {
            XCTFail("Never adopt an existing link.")
        })
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: destAudio.path), other.path)
        try fm.removeItem(at: destAudio) // remove only the fixture's verified link
        // A pre-existing archive blocks the final name *after* publishing
        // the audio. Only the transaction's earlier links may be rolled back.
        try Data([23]).write(to: candidate.url, options: .withoutOverwriting)
        XCTAssertThrowsError(try candidate.publishFreshRecovery(from: staged, clipDigests: [clip.digest]) {
            XCTFail("Never replace an existing archive.")
        })
        XCTAssertEqual(try Data(contentsOf: candidate.url), Data([23]))
        XCTAssertFalse(fm.fileExists(atPath: destAudio.path))
        try fm.removeItem(at: candidate.url) // our [23] sentinel, in this temporary root only
        // Missing attachment: fail before publishing the main checkpoint or
        // invoking the shelf commit. The temporary donor remains a valid fixture.
        let stagedAudio = staged.url.appendingPathExtension("audio").appending(path: clip.digest + ".m4a")
        let unavailable = stagedFolder.appending(path: "unavailable-audio-fixture")
        try fm.moveItem(at: stagedAudio, to: unavailable)
        XCTAssertThrowsError(try candidate.publishFreshRecovery(from: staged, clipDigests: [clip.digest]) {
            XCTFail("Cannot publish an incomplete copy.")
        })
        XCTAssertFalse(fm.fileExists(atPath: destAudio.path))
        XCTAssertFalse(fm.fileExists(atPath: candidate.url.path))
        XCTAssertEqual(try Data(contentsOf: unavailable), bytes)
        try fm.moveItem(at: unavailable, to: stagedAudio)
        let unknown = destAudio.appending(path: "not-ours")
        let replaced = destAudio.appending(path: clip.digest + ".m4a")
        XCTAssertThrowsError(try candidate.publishFreshRecovery(from: staged, clipDigests: [clip.digest]) { () -> Void in
            // Simulate replacement after publication. A same-named regular file
            // is not proof of ownership. Also leave an unrelated item in the directory.
            try fm.removeItem(at: replaced)
            try Data([22]).write(to: replaced, options: .withoutOverwriting)
            try fm.createSymbolicLink(at: unknown, withDestinationURL: witness)
            throw CocoaError(.fileWriteUnknown)
        })
        XCTAssertEqual(try Data(contentsOf: replaced), Data([22]))
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: unknown.path), witness.path)
        XCTAssertEqual(try Data(contentsOf: witness), Data([21]))
        XCTAssertFalse(fm.fileExists(atPath: candidate.url.path))
        XCTAssertEqual(try staged.load().blocks.first?.recording?.clips.first?.audio, bytes)
    }
}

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
            let deadline = ContinuousClock.now + .seconds(8)
            while editor.openingReadOnly && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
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

    func testEndingRecordingForNavigationNeverAppliesAnOldTakeOrAccountDecision() {
        let book = UUID(), source = NotebookBackupTicket(book: book, workspace: "example", generation: 5)
        let request = LiveRecordingNavigation(source: source, take: "one", open: {})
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
    func testOrdinaryEditorsRemainExclusiveAndRequireAnExplicitHandoff() {
        let ownership = EditorOwnership()
        var primary: EditorClaim? = EditorClaim(ownership: ownership)
        weak var previous = primary
        XCTAssertTrue(primary?.owns == true)
        XCTAssertTrue(ownership.occupied)

        let second = EditorClaim(ownership: ownership)
        XCTAssertFalse(second.owns)
        XCTAssertFalse(second.acquire())
        var other: EditorClaim? = EditorClaim(ownership: ownership)
        XCTAssertFalse(other?.owns == true)
        other = nil
        XCTAssertTrue(ownership.occupied)
        XCTAssertFalse(second.acquire(), "Closing a non-writer must not release the writer")

        primary = nil
        XCTAssertNil(previous)
        XCTAssertFalse(ownership.occupied)
        XCTAssertFalse(second.owns, "Releasing the writer cannot automatically transfer another window")
        XCTAssertTrue(second.acquire())
        XCTAssertTrue(second.acquire(), "The same window can retain its own exclusive claim")
        XCTAssertTrue(ownership.occupied)
        let later = EditorClaim(ownership: ownership)
        XCTAssertFalse(later.owns)
        XCTAssertFalse(later.acquire())
    }

    @MainActor
    func testOrdinaryWindowPublishesRealVacancyWithoutAcquiringForTheWaitingWindow() async {
        let ownership = EditorOwnership()
        let acquisition = XCTestExpectation(description: "initial writer was reported occupied")
        let vacancy = XCTestExpectation(description: "availability changed when the writer was released")
        var releasing = false
        let subscription = ownership.objectWillChange.sink {
            if releasing {
                if !ownership.occupied { vacancy.fulfill() }
            } else if ownership.occupied {
                acquisition.fulfill()
            }
        }
        defer { subscription.cancel() }

        var primary: EditorClaim? = EditorClaim(ownership: ownership)
        XCTAssertTrue(primary?.owns == true)
        let second = EditorClaim(ownership: ownership)
        let acquired = await XCTWaiter.fulfillment(of: [acquisition], timeout: 2)
        XCTAssertEqual(acquired, .completed)
        XCTAssertTrue(primary?.owns == true)
        XCTAssertTrue(ownership.occupied)
        // Drain the acquisition publication before testing the separate deinit event.
        releasing = true
        primary = nil
        let released = await XCTWaiter.fulfillment(of: [vacancy], timeout: 2)
        XCTAssertEqual(released, .completed)
        XCTAssertFalse(second.owns)
        XCTAssertTrue(second.acquire())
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

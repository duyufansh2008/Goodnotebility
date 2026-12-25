import Darwin
import PDFKit
import PencilKit
import QuartzCore
import UIKit
import XCTest
@testable import MilesWrite

extension BoardTests {
    @MainActor
    private func redirectedHistory(atRoot: Bool) throws -> (library: Library, outside: URL, link: URL) {
        let root = store.url.deletingLastPathComponent().appending(path: UUID().uuidString)
        let library = Library(root: root)
        try library.activate(subject: "history-links")
        let book = library.current
        try book.store.save(Board(zoom: 3), sharePDF: false)
        let outside = root.appending(path: "unrelated")
        let history = book.directory.appending(path: "History")
        let fm = FileManager.default
        try fm.createDirectory(at: outside, withIntermediateDirectories: false)
        if !atRoot { try fm.createDirectory(at: history, withIntermediateDirectories: false) }
        let link = atRoot ? history : history.appending(path: book.id.uuidString)
        try fm.createSymbolicLink(at: link, withDestinationURL: outside)
        return (library, outside, link)
    }

    @MainActor
    func testPortableHistoryAndSyncRefuseLinksAtBothHistoryDirectoryLevels() throws {
        let fm = FileManager.default
        for atRoot in [true, false] {
            let (library, outside, link) = try redirectedHistory(atRoot: atRoot)
            let book = library.current
            let files = try book.store.journalFiles()
            XCTAssertThrowsError(try library.revisions())
            XCTAssertThrowsError(try library.snapshotHistory(reason: "manual"))
            XCTAssertThrowsError(try library.snapshotHistory(reason: "cloud", scene: Board(zoom: 4)))
            XCTAssertThrowsError(try library.installSync(Board(zoom: 2), title: "Incoming", expected: book,
                                                         reason: "merge", replacing: files))
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: outside.path), [])
            XCTAssertEqual(try book.store.journalFiles(), files)
            XCTAssertEqual(try book.store.load().zoom, 3)
            XCTAssertEqual(try Library.index(at: book.directory), [book])
            XCTAssertEqual(library.current, book)

            try fm.moveItem(at: link, to: book.directory.appending(path: "detached-link"))
            try library.snapshotHistory(reason: "manual")
            XCTAssertEqual(try library.revisions().map(\.reason), ["manual"])
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: outside.path), [])
        }
    }

    @MainActor
    func testAutomaticHistoryNeitherLinksNorPrunesThroughRedirectedDirectories() throws {
        let fm = FileManager.default
        for atRoot in [true, false] {
            let (library, outside, link) = try redirectedHistory(atRoot: atRoot)
            let book = library.current
            let files = try book.store.journalFiles()
            let unrelated = atRoot ? outside.appending(path: book.id.uuidString) : outside
            if atRoot { try fm.createDirectory(at: unrelated, withIntermediateDirectories: false) }
            // More than the normal retention count, old enough to allow a new save.
            var sentinels = [String: Data]()
            for index in 0..<13 {
                let name = "\(1_700_000_000_000 + index)_auto_\(UUID().uuidString).mwpk"
                let bytes = Data([UInt8(index)])
                try bytes.write(to: unrelated.appending(path: name), options: .withoutOverwriting)
                sentinels[name] = bytes
            }
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            XCTAssertThrowsError(try book.store.archiveAutosave(now: now, expected: files))
            XCTAssertEqual(try book.store.journalFiles(), files)
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: unrelated.path).sorted(), sentinels.keys.sorted())
            for (name, bytes) in sentinels {
                XCTAssertEqual(try Data(contentsOf: unrelated.appending(path: name)), bytes)
            }

            try fm.moveItem(at: link, to: book.directory.appending(path: "detached-link"))
            try book.store.archiveAutosave(now: now, expected: files)
            let entries = try library.revisions()
            XCTAssertEqual(entries.map(\.reason), ["auto"])
            let entry = try XCTUnwrap(entries.first)
            let path = library.historyFolder(for: book).appending(path: entry.id)
            XCTAssertEqual(try BoardFileVersion.File(path), try XCTUnwrap(files.base))
            let copy = try library.restore(entry)
            XCTAssertEqual(try copy.store.load().zoom, 3)
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: unrelated.path).sorted(), sentinels.keys.sorted())
        }
    }

    @MainActor
    func testAutomaticRetentionLeavesUnrelatedBackupsInTheSameFolderAlone() throws {
        let library = Library(root: store.url.deletingLastPathComponent())
        let book = library.current
        try book.store.save(Board(zoom: 2))
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        try book.store.archiveAutosave(now: start)
        let folder = library.historyFolder(for: book)
        let backup = folder.appending(path: "0_auto_student.mwpk")
        let original = try BoardStore.encode(Board(zoom: 3))
        try original.write(to: backup, options: .withoutOverwriting)
        for step in 1...13 {
            try book.store.archiveAutosave(now: start.addingTimeInterval(301 * Double(step)))
        }
        XCTAssertEqual(try library.revisions().filter { $0.reason == "auto" }.count, 12)
        XCTAssertEqual(try Data(contentsOf: backup), original)
        XCTAssertEqual(try book.store.load().zoom, 2)
    }

    @MainActor
    func testNonregularAutomaticHistoryNamesNeitherThrottleNorEvictRealSnapshots() throws {
        let fm = FileManager.default
        let library = Library(root: store.url.deletingLastPathComponent())
        let book = library.current
        let saved = try book.store.saveRevision(Board(zoom: 2), sharePDF: false)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        try book.store.archiveAutosave(now: start, expected: saved.files)
        let folder = library.historyFolder(for: book)
        func entry(_ step: Int) -> URL {
            let stamp = 1_800_000_000_000 + 301_000 * step
            return folder.appending(path: "\(stamp)_auto_\(UUID().uuidString).mwpk")
        }
        let link = entry(1), directory = entry(2)
        try fm.createSymbolicLink(at: link, withDestinationURL: book.store.url)
        let destination = try fm.destinationOfSymbolicLink(atPath: link.path)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        let sentinel = directory.appending(path: "unrelated")
        try Data([7]).write(to: sentinel, options: .withoutOverwriting)

        for step in 1...13 {
            let date = start.addingTimeInterval(301 * Double(step))
            try book.store.archiveAutosave(now: date, expected: saved.files)
            if step <= 2 {
                try book.store.archiveAutosave(now: date.addingTimeInterval(1), expected: saved.files)
                XCTAssertEqual(try library.revisions().count, step + 1)
            }
        }
        let expected = (2...13).reversed().map { start.addingTimeInterval(301 * Double($0)) }
        XCTAssertEqual(try library.revisions().map(\.created), expected)
        XCTAssertTrue(try fm.destinationOfSymbolicLink(atPath: link.path) == destination)
        XCTAssertEqual(try Data(contentsOf: sentinel), Data([7]))
        XCTAssertEqual(try book.store.journalFiles(), saved.files)
    }

    @MainActor
    func testUnreadableCloudAlternativeCannotPublishHistoryAndAValidRetryRestoresACopy() throws {
        let library = Library(root: store.url.deletingLastPathComponent())
        let book = library.current
        let saved = try book.store.saveRevision(Board(zoom: 2), sharePDF: false)
        let invalid = Board(drawing: sample(), zoom: 0)
        let encoded = try BoardStore.encode(invalid)
        XCTAssertThrowsError(try BoardStore.readBackup(encoded))
        XCTAssertThrowsError(try library.snapshotHistory(reason: "cloud", scene: invalid))
        XCTAssertTrue(try library.revisions().isEmpty)
        XCTAssertEqual(try Library.index(at: book.directory), [book])

        // The retry includes one legacy page annotation which will move into
        // the canvas during decode, beside the original off-page stroke.
        let page = CGRect(x: 0, y: 0, width: 240, height: 300)
        let pdf = UIGraphicsPDFRenderer(bounds: page).pdfData { $0.beginPage() }
        let ink = sample().transformed(using: CGAffineTransform(translationX: -4000, y: -4000))
        let legacy = BoardBlock(kind: .pdf, frame: page, data: pdf, pageInk: [0: ink.dataRepresentation()])
        try library.snapshotHistory(reason: "cloud", scene: Board(drawing: sample(), zoom: 3, blocks: [legacy]))
        let entries = try library.revisions()
        XCTAssertEqual(entries.map(\.reason), ["cloud"])
        let copy = try library.restore(XCTUnwrap(entries.first))
        XCTAssertNotEqual(copy.id, book.id)
        let restored = try copy.store.load()
        XCTAssertEqual(restored.zoom, 3)
        XCTAssertEqual(restored.blocks.first?.pdfSizes, [page.size])
        XCTAssertNil(restored.blocks.first?.pageInk)
        XCTAssertEqual(restored.drawing.strokes.map { $0.path.count }, [12, 12])
        XCTAssertEqual(library.current, book)
        XCTAssertEqual(try book.store.journalFiles(), saved.files)
        XCTAssertEqual(try book.store.load().zoom, 2)
    }

    @MainActor
    func testHistoryPublicationRejectsAReplacedDirectoryEvenAtTheSamePath() throws {
        let fm = FileManager.default
        let library = Library(root: store.url.deletingLastPathComponent())
        let folder = library.historyFolder(for: library.current)
        let descriptor = try Library.openHistoryDirectory(folder)
        defer { _ = Darwin.close(descriptor) }
        try Library.recheckHistoryDirectory(folder, descriptor: descriptor)
        try fm.moveItem(at: folder, to: library.current.directory.appending(path: "held"))
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        XCTAssertThrowsError(try Library.recheckHistoryDirectory(folder, descriptor: descriptor))
    }

    @MainActor
    private func historyPDF() throws -> BoardBlock {
        let page = CGRect(x: 0, y: 0, width: 240, height: 300)
        var data = UIGraphicsPDFRenderer(bounds: page).pdfData { $0.beginPage() }
        // Pad with comments before the trailer offset, preserving all PDF objects.
        let marker = try XCTUnwrap(data.range(of: Data("startxref".utf8), options: .backwards))
        let line = "%" + String(repeating: "x", count: 126) + "\n"
        data.insert(contentsOf: String(repeating: line, count: 8192).utf8, at: marker.lowerBound)
        XCTAssertEqual(try Documents.document(data).pageCount, 1)
        return BoardBlock(kind: .pdf, frame: page, data: data, pdfSizes: [page.size])
    }

    @MainActor
    func testHistoryProofCostAndPortableBytesOnAnAnnotatedLecture() throws {
        let fm = FileManager.default
        let root = store.url.deletingLastPathComponent().appending(path: "history-cost")
        let library = Library(root: root)
        let paper = try historyPDF()
        let scene = Board(drawing: benchmarkInk(2000), blocks: [paper])
        let book = library.current
        try book.store.save(scene, sharePDF: false)
        XCTAssertTrue(try book.store.load().isSelfContained)
        let directory = library.historyFolder(for: book)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        var samples: [String] = []
        for kind in ["manual", "cloud"] {
            for trial in 1...4 {
                for verified in (trial.isMultiple(of: 2) ? [true, false] : [false, true]) {
                    let known = Set(try library.revisions().map(\.id))
                    let reference = root.appending(path: UUID().uuidString)
                    // Time the previous copy or encode operation and the full
                    // verified call. Keep directory setup, readback and logging out.
                    let start = CACurrentMediaTime()
                    if verified {
                        try library.snapshotHistory(reason: kind, scene: kind == "cloud" ? scene : nil)
                    } else if kind == "cloud" {
                        try BoardStore.encode(scene).write(to: reference, options: [.atomic, .completeFileProtectionUnlessOpen])
                    } else {
                        try fm.copyItem(at: book.store.url, to: reference)
                    }
                    let ms = (CACurrentMediaTime() - start) * 1000
                    var result = reference
                    if verified {
                        let added = try library.revisions().filter { !known.contains($0.id) }
                        XCTAssertEqual(added.count, 1)
                        XCTAssertEqual(added.first?.reason, kind)
                        result = directory.appending(path: try XCTUnwrap(added.first?.id))
                    }
                    let bytes = try Data(contentsOf: result)
                    let copy = try BoardStore.readBackup(bytes)
                    XCTAssertTrue(copy.isSelfContained)
                    XCTAssertEqual(copy.drawing.strokes.count, 2000)
                    XCTAssertEqual(copy.blocks, [paper])
                    samples.append("native-history-v1 kind=\(kind) trial=\(trial) verified=\(verified) ms=\(ms) bytes=\(bytes.count)")
                }
            }
        }
        for sample in samples { print(sample) }
    }

    @MainActor
    func testMissingSharedPDFStopsHistoryAndSyncUntilTheSourceReturns() throws {
        let fm = FileManager.default
        let pdf = try historyPDF()
        for paged in [false, true] {
            let root = store.url.deletingLastPathComponent().appending(path: UUID().uuidString)
            let library = Library(root: root)
            try library.activate(subject: "history-owner")
            let book = library.current
            let original = Board(drawing: sample(), blocks: [pdf], pages: paged ? NotePages() : nil)
            let saved = try book.store.saveRevision(original, sharePDF: true)
            let raw = try Data(contentsOf: book.store.url)
            XCTAssertTrue(try book.store.load().hasSharedAssets)
            XCTAssertNil(saved.files.suffix)
            let offline = root.appending(path: "offline")
            try fm.moveItem(at: book.store.assetFolder, to: offline)
            XCTAssertThrowsError(try library.snapshotHistory(reason: "manual"))
            XCTAssertThrowsError(try library.snapshotHistory(reason: "removed"))
            XCTAssertThrowsError(try library.installSync(Board(zoom: 2), title: "Incoming",
                                                         expected: book, reason: "conflict", replacing: saved.files))
            XCTAssertTrue(try library.revisions().isEmpty)
            XCTAssertEqual(library.current, book)
            XCTAssertEqual(try Library.index(at: book.directory), [book])
            XCTAssertEqual(try book.store.journalFiles(), saved.files)
            XCTAssertEqual(try Data(contentsOf: book.store.url), raw)

            try fm.moveItem(at: offline, to: book.store.assetFolder)
            try library.installSync(Board(zoom: 2), title: "Incoming", expected: book,
                                    reason: "conflict", replacing: saved.files)
            let entries = try library.revisions()
            XCTAssertEqual(entries.map(\.reason), ["conflict"])
            let prior = try XCTUnwrap(entries.first)
            XCTAssertEqual(try book.store.loadPrevious().blocks, [pdf])
            try fm.moveItem(at: book.store.assetFolder, to: offline)
            let path = library.historyFolder(for: book).appending(path: prior.id)
            let independent = try BoardStore.readBackup(Data(contentsOf: path))
            XCTAssertEqual(independent.pages, original.pages)
            XCTAssertEqual(independent.blocks, [pdf])
            XCTAssertEqual(independent.drawing.strokes.first?.path.count, 12)
            let restored = try library.restore(prior)
            XCTAssertNotEqual(restored.id, book.id)
            XCTAssertEqual(try restored.store.load().blocks, [pdf])
            XCTAssertEqual(try book.store.load().zoom, 2)
            XCTAssertEqual(library.current.name, "Incoming")
        }
    }

    @MainActor
    func testPortableHistoryRequiresOriginalAudioAndReplaysTheBoundJournal() throws {
        let fm = FileManager.default
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root), book = library.current
        let audio = Data([0, 0, 0, 24]) + Data("ftypM4A ".utf8) + Data(repeating: 123, count: 2048)
        let recording = Recording(clips: [.init(duration: 1, audio: audio)])
        let block = BoardBlock(kind: .recording, recording: recording)
        let saved = try book.store.saveRevision(Board(blocks: [block]), sharePDF: false)
        let offline = root.appending(path: "offline")
        try fm.moveItem(at: book.store.audioFolder, to: offline)
        XCTAssertThrowsError(try library.snapshotHistory(reason: "manual"))
        XCTAssertTrue(try library.revisions().isEmpty)
        XCTAssertEqual(try book.store.journalFiles(), saved.files)

        try fm.moveItem(at: offline, to: book.store.audioFolder)
        try library.snapshotHistory(reason: "manual")
        let after = try book.store.saveSuffix(sample().strokes, zoom: 2, center: CGPoint(x: 5, y: 7),
                                              base: saved.checkpoint, expected: saved.files)
        try library.snapshotHistory(reason: "removed")
        XCTAssertEqual(try book.store.journalFiles(), after)
        try fm.moveItem(at: book.store.audioFolder, to: offline)
        let entries = try library.revisions()
        XCTAssertEqual(entries.map(\.reason).sorted(), ["manual", "removed"])
        for entry in entries {
            let path = library.historyFolder(for: book).appending(path: entry.id)
            let independent = try BoardStore.readBackup(Data(contentsOf: path))
            XCTAssertEqual(independent.blocks.first?.recording?.clips.first?.audio, audio)
            XCTAssertEqual(independent.drawing.strokes.count, entry.reason == "manual" ? 0 : 1)
            XCTAssertEqual(independent.zoom, entry.reason == "manual" ? 1 : 2)
        }
    }

    @MainActor
    func testLegacyLocalHistoryCanBeRescuedWithoutTheShelfIndexOrSharedFolder() async throws {
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root), book = library.current
        let peer = try library.appendRemote(Board(), title: "Peer")
        let pdf = try historyPDF()
        try peer.store.save(Board(blocks: [pdf]), sharePDF: true)
        XCTAssertTrue(try peer.store.load().hasSharedAssets)

        let bytes = try BoardStore.encode(Board(drawing: sample(), zoom: 2))
        var plist = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: bytes, options: [], format: nil) as? [String: Any])
        plist["version"] = 1
        let legacy = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        try legacy.write(to: book.store.url, options: .atomic)
        XCTAssertThrowsError(try BoardStore.readBackup(legacy))
        XCTAssertEqual(try book.store.load().drawing.strokes.count, 1)
        try library.snapshotHistory(reason: "manual", book: book)
        XCTAssertEqual(try Data(contentsOf: book.store.url), legacy)
        XCTAssertEqual(try peer.store.load().blocks, [pdf])

        let offline = root.appending(path: "Offline")
        try FileManager.default.moveItem(at: peer.store.assetFolder, to: offline)
        let index = root.appending(path: "Library.json")
        try FileManager.default.removeItem(at: index)
        let reopened = Library(root: root)
        let entries = try await reopened.recoveryEntries(for: "")
        let entry = try XCTUnwrap(entries.first { $0.book == book.id })
        let recovered = try await reopened.recoveryCopy(entry, for: "")
        let restored = try BoardStore.readBackup(recovered)
        XCTAssertEqual(restored.zoom, 2)
        XCTAssertEqual(restored.drawing.strokes.count, 1)
        XCTAssertEqual(try Data(contentsOf: book.store.url), legacy)
        XCTAssertFalse(FileManager.default.fileExists(atPath: index.path))
        try FileManager.default.moveItem(at: offline, to: peer.store.assetFolder)
        XCTAssertEqual(try peer.store.load().blocks, [pdf])
    }

    @MainActor
    func testArchivedPeerUsingSharedPDFDoesNotReencodeAnInlineHistory() throws {
        let library = Library(root: store.url.deletingLastPathComponent()), book = library.current
        try book.store.save(Board(drawing: sample()), sharePDF: false)
        let raw = try Data(contentsOf: book.store.url)
        let peer = try library.appendRemote(Board(), title: "Peer")
        let pdf = try historyPDF()
        try peer.store.save(Board(blocks: [pdf]), sharePDF: true)
        try library.archive(peer)
        XCTAssertTrue(try peer.store.load().hasSharedAssets)
        try library.snapshotHistory(reason: "manual")
        let entry = try XCTUnwrap(library.revisions().first)
        let path = library.historyFolder(for: book).appending(path: entry.id)
        XCTAssertEqual(try Data(contentsOf: path), raw)
        XCTAssertEqual(try peer.store.load().blocks, [pdf])
    }
}

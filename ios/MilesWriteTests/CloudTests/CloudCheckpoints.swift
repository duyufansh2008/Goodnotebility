import PencilKit
import CryptoKit
import XCTest
@testable import MilesWrite

extension CloudTests {
    func testImmutablePendingPDFAndResumeValidation() throws {
        var state = CloudCheckpoint()
        func document(_ text: String) throws -> Data {
            let file: [String: Any] = ["format": "miles-write", "version": 4,
                "strokes": [["id": "pdf", "tool": "document", "text": text]]]
            let bytes = try JSONSerialization.data(withJSONObject: file)
            return try XCTUnwrap(CloudArchive.delta(title: "Title", board: bytes, checkpoint: &state).last)
        }
        let first = try document("original")
        state.pending.remove("")
        XCTAssertEqual(try document("original"), first)
        XCTAssertNotEqual(try document("edited"), first)
        XCTAssertEqual(try CloudDrive.received(nil, total: 33), 0)
        XCTAssertEqual(try CloudDrive.received("bytes=0-7", total: 33), 8)
        for malformed in ["bytes=5-8", "bytes=0--1", "bytes=0-32", "bytes=0-99999999999999999999"] {
            XCTAssertThrowsError(try CloudDrive.received(malformed, total: 33))
        }
        XCTAssertNil(CloudDrive.sessionURL("https://invalid.example/upload/drive/v3/files?upload_id=1"))
        XCTAssertNil(CloudDrive.sessionURL("https://www.googleapis.com/drive/v3/files?upload_id=1"))
    }

    func testLocalPDFPoolAndPortableCopy() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let one = BoardStore(url: dir.appending(path: "one.mwpk"), bookID: UUID())
        let two = BoardStore(url: dir.appending(path: "two.mwpk"), bookID: UUID())
        let blob = Data(repeating: 18, count: 1_100_000)
        var file = BoardBlock(kind: .pdf, data: blob)
        file.mode = "single"
        file.pdfSizes = [CGSize(width: 72, height: 100)]
        let scene = Board(blocks: [file])
        try one.save(scene, sharePDF: true)
        try two.save(scene, sharePDF: true)
        let urls = try FileManager.default.contentsOfDirectory(at: one.assetFolder, includingPropertiesForKeys: nil)
        XCTAssertEqual(urls.count, 1)
        XCTAssertEqual(try two.load().blocks.first?.data, blob)
        XCTAssertThrowsError(try BoardStore.decode(Data(contentsOf: one.url)))
        let standalone = try BoardStore.encode(one.load())
        let shared = try XCTUnwrap(urls.first)
        try Data(repeating: 42, count: blob.count).write(to: shared, options: .atomic)
        XCTAssertThrowsError(try one.load())
        XCTAssertEqual(try BoardStore.decode(standalone).blocks.first?.data, blob)
        try two.save(scene, sharePDF: false)
        XCTAssertEqual(try BoardStore.decode(Data(contentsOf: two.url)).blocks.first?.data, blob)
    }

    @MainActor
    func testDriveWorkerReusesOnlyExportedViewportSuffixAndSameTitle() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let book = Notebook(id: UUID(), name: "Notebook", filename: "test.mwpk", directory: folder)
        let store = book.store, worker = DriveSnapshotWorker(), session = UUID()
        let ledger = NotebookChangeSet.Ledger.shared
        defer { ledger.publish([], at: store.url) }
        let checkpoint = try store.save(Board(blocks: [BoardBlock(kind: .text, text: "Original")]))
        let version = try BoardFileVersion(book)
        let converted = try await worker.export(book, version: version)
        XCTAssertNotNil(converted)
        let moved = CGPoint(x: 220, y: 360)
        try store.saveSuffix([], zoom: 2, center: moved, base: checkpoint, expected: version.journalFiles)
        let viewport = try BoardFileVersion(book)
        func publish(_ scope: NotebookChangeSet.Scope) {
            let event = NotebookChangeSet(notebookID: book.id, url: store.url, session: session,
                sequence: 1, previousCheckpoint: checkpoint, contentRevision: 0,
                commit: .init(before: version.journalFiles, after: viewport.journalFiles,
                              checkpoint: checkpoint, scope: scope, center: moved))
            ledger.publish([event], at: store.url)
        }
        let missed = try await worker.hasSameDriveRecords(book, previouslyExported: version, current: viewport)
        XCTAssertFalse(missed)
        publish(.viewport)
        let carried = try await worker.hasSameDriveRecords(book, previouslyExported: version, current: viewport)
        let notExported = try await worker.hasSameDriveRecords(book, previouslyExported: nil, current: viewport)
        XCTAssertTrue(carried)
        XCTAssertFalse(notExported)
        var renamed = book
        renamed.name = "Changed title"
        let renamedVersion = try BoardFileVersion(renamed)
        let renamedCarried = try await worker.hasSameDriveRecords(renamed, previouslyExported: version, current: renamedVersion)
        XCTAssertFalse(renamedCarried)
        publish(.all)
        let dirty = try await worker.hasSameDriveRecords(book, previouslyExported: version, current: viewport)
        XCTAssertFalse(dirty)
    }

    func testDriveRecordProjectionIgnoresCameraButNotContentInBothEnvelopes() throws {
        let scene = Board(blocks: [BoardBlock(kind: .text, text: "Original")])
        for segmented in [false, true] {
            func encode(_ scene: Board, visible: CGRect) throws -> Data {
                try WebBoard.encode(scene, visible: visible, forceVersion5: segmented) { _ in nil }
            }
            let initial = try encode(scene, visible: .zero)
            var receipt = CloudCheckpoint()
            XCTAssertFalse(try CloudArchive.delta(title: "Same", board: initial, checkpoint: &receipt).isEmpty)
            receipt.pending.removeAll() // remote acknowledgement in this fixture
            let clock = receipt.clock, hashes = receipt.hashes, versions = receipt.versions
            var moved = scene
            moved.center = CGPoint(x: 4000, y: 5800)
            moved.zoom = 2
            let panned = try encode(moved, visible: CGRect(x: 1000, y: 2200, width: 200, height: 300))
            XCTAssertNotEqual(initial, panned)
            XCTAssertTrue(try CloudArchive.delta(title: "Same", board: panned, checkpoint: &receipt).isEmpty)
            XCTAssertEqual(receipt.clock, clock)
            XCTAssertEqual(receipt.hashes, hashes)
            XCTAssertEqual(receipt.versions, versions)
            XCTAssertTrue(receipt.pending.isEmpty)
            var retry = receipt
            retry.pending.insert("")
            XCTAssertFalse(try CloudArchive.delta(title: "Same", board: panned, checkpoint: &retry).isEmpty)
            moved.blocks[0].text = "Real edit"
            XCTAssertFalse(try CloudArchive.delta(title: "Same", board: encode(moved, visible: .zero), checkpoint: &receipt).isEmpty)
        }
    }

    @MainActor
    func testSnapshotPrefersSegmentsOnlyForMultipleBatches() throws {
        let block = BoardBlock(kind: .text, text: "a")
        let small = Board(blocks: [block])
        let plain = try WebBoard.export(small, visible: .zero)
        XCTAssertEqual(try WebBoard.export(small, visible: .zero, preferSegments: true), plain)
        let signature = Data("MilesWrite/5\n".utf8)
        XCTAssertTrue(try WebBoard.export(small, visible: .zero, forceVersion5: true).starts(with: signature))
        let multi = Board(blocks: (0..<33).map { _ in BoardBlock(kind: .text, text: String(repeating: "x", count: 1000)) })
        let snapshot = try WebBoard.export(multi, visible: .zero, preferSegments: true)
        XCTAssertTrue(snapshot.starts(with: signature))
        var counts = [Int]()
        try CloudArchive.enumerate(snapshot) { counts.append($0.count) }
        XCTAssertEqual(counts, [32, 1])
    }

    func testMerkleCheckpointKeepsRetriesAndDeletionEquivalent() throws {
        func board(_ names:[String]) throws -> Data {
            let chunks = names.map { Data("[{\"id\":\"\($0)\",\"tool\":\"text\"}]".utf8) }
            let header = try JSONSerialization.data(withJSONObject: ["sizes":chunks.map(\.count)])
            return Data(("MilesWrite/5\n"+String(format:"%08d",header.count)).utf8) + header + chunks.reduce(Data(),+)
        }
        var a = CloudCheckpoint()
        let first = try board(["a","b","c"])
        _ = try CloudArchive.delta(title:"X",board:first,checkpoint:&a)
        let original = try XCTUnwrap(a.merkle?.root)
        a.pending = []
        XCTAssertTrue(try CloudArchive.delta(title:"X",board:first,checkpoint:&a).isEmpty)
        XCTAssertEqual(original,a.merkle?.root)
        a.pending = ["a"]
        var b = a
        b.merkle = nil
        let changed = try board(["z","c","a"]) // shifted leaf, shifted pending retry, removal
        let fast = try CloudArchive.delta(title:"X",board:changed,checkpoint:&a)
        let baseline = try CloudArchive.delta(title:"X",board:changed,checkpoint:&b)
        XCTAssertEqual(fast,baseline)
        XCTAssertEqual(a.pending,Set(["a","z","b"]))
        XCTAssertNotEqual(a.merkle?.root,original)
        XCTAssertEqual(a.merkle?.root,b.merkle?.root)
    }
}

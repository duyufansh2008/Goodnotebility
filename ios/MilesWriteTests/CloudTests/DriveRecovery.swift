import PencilKit
import CryptoKit
import XCTest
@testable import MilesWrite

extension CloudTests {
    func testDriveBatchMetadataPreservesBoundsAndOptionalChecksum() throws {
        for size in [1, CloudArchive.limit] {
            let item = try CloudDrive.BatchFile(id: "A_-19", reportedSize: String(size), sha256Checksum: nil)
            XCTAssertEqual(item.size, size)
            XCTAssertNil(item.sha256Checksum)
        }
        let item = try CloudDrive.BatchFile(id: "B", reportedSize: "0003", sha256Checksum: "as-listed")
        XCTAssertEqual(item.id, "B")
        XCTAssertEqual(item.size, 3)
        XCTAssertEqual(item.sha256Checksum, "as-listed")
        let rejected: [(String, String?)] = [("", "1"), ("x/y", "1"), ("空", "1"), ("x", nil),
                                             ("x", "-1"), ("x", "0"), ("x", "1.5"),
                                             ("x", String(CloudArchive.limit + 1))]
        for (id, size) in rejected {
            XCTAssertThrowsError(try CloudDrive.BatchFile(id: id, reportedSize: size, sha256Checksum: nil)) {
                guard case CloudFailure.exceeded = $0 else { return XCTFail("unexpected error: \($0)") }
            }
        }
    }

    @MainActor
    func testColdDriveDiscoveryRestoresEachNotebookWithinOwnBudget() async throws {
        try await withDriveFixture { account, _, _ in
            var first = CloudCheckpoint()
            var second = CloudCheckpoint()
            let firstPacks = try CloudArchive.delta(title: "A", board: textBoard(["a": "One"]), checkpoint: &first)
            let secondPacks = try CloudArchive.delta(title: "B", board: textBoard(["b": "Two"]), checkpoint: &second)
            let firstSize = firstPacks.reduce(0) { $0 + $1.count }
            let secondSize = secondPacks.reduce(0) { $0 + $1.count }
            let cap = max(firstSize, secondSize)
            XCTAssertGreaterThan(firstSize + secondSize, cap)
            DriveSessionStub.configureRecovery(firstPacks + secondPacks)
            let client = try await account.driveClient(interactive: false)
            let index = try await client.recoveryIndex()
            XCTAssertEqual(Set(index.keys), [first.board, second.board])
            let aFiles = try XCTUnwrap(index[first.board])
            let bFiles = try XCTUnwrap(index[second.board])
            let a = try await client.recoveryCopy(id: first.board, files: aFiles, limit: cap)
            let b = try await client.recoveryCopy(id: second.board, files: bFiles, limit: cap)
            XCTAssertEqual(try texts(XCTUnwrap(a)), ["a": "One"])
            XCTAssertEqual(try texts(XCTUnwrap(b)), ["b": "Two"])
            do {
                _ = try await client.recoveryCopy(id: first.board, files: aFiles, limit: firstSize - 1)
                XCTFail("A single notebook must still respect its recovery memory budget")
            } catch CloudFailure.exceeded {}
        }
    }

    @MainActor
    func testLegacyBackupCopiesLocallyWithoutACloudLink() async throws {
        try await withDriveFixture { account, library, _ in
            let original = library.current
            try original.store.save(Board())
            let bytes = try textBoard(["a": "Restored"])
            let recovered = try WebBoard.readLegacyBackup(bytes)
            XCTAssertThrowsError(try WebBoard.readLegacyBackup(Data("{\"strokes\":[]}".utf8)))
            try account.restoreLegacyBackup(recovered, title: "Local copy", to: library)
            let copy = library.current
            let key = "Drive.deleted." + library.workspace + "." + copy.id.uuidString
            defer { UserDefaults.standard.removeObject(forKey: key) }
            XCTAssertNotEqual(copy.id, original.id)
            XCTAssertTrue(library.books.contains(original))
            XCTAssertEqual(try copy.store.load().blocks.first?.text, "Restored")
            XCTAssertTrue(UserDefaults.standard.bool(forKey: key))
            XCTAssertNil(account.handoffKey(copy.id))
            XCTAssertTrue(DriveSessionStub.transfers.methods.isEmpty)
        }
    }

    @MainActor
    func testShelfSkipsOnlyUnchangedReceiptedFiles() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var book = Notebook(id: UUID(), name: "original", filename: "one", directory: root)
        let checkpointURL = root.appending(path: "checkpoint")
        var scene = Board()
        var ink = InkModel(zoom: 1, size: 3, angle: 0, instrument: .pen)
        ink.update([InkSample(point: CGPoint(x: 12, y: 24), time: 1, force: 0.6,
                              altitude: 1, azimuth: 0, roll: 0)], ending: true)
        scene.drawing.strokes.append(try XCTUnwrap(ink.stroke(color: .black)))
        let base = try book.store.save(scene)
        let version = try BoardFileVersion(book)
        let worker = DriveSnapshotWorker()
        let snapshot = try await worker.export(book, version: version)
        let reference = try WebBoard.export(book.store.load(), visible: .zero)
        XCTAssertEqual(snapshot, reference)
        let decoded = try WebBoard.read(reference, viewport: CGSize(width: 640, height: 480))
        XCTAssertEqual(decoded.drawing.strokes.count, 1, "A visible dot must survive web export and import")
        XCTAssertNil(try BoardFileVersion.File.optional(checkpointURL))
        var checkpoint = CloudCheckpoint()
        checkpoint.exportedVersion = version
        try PropertyListEncoder().encode(checkpoint).write(to: checkpointURL, options: .atomic)
        let stamp = try BoardFileVersion.File(checkpointURL)
        var cache = ShelfInspection()
        cache.remember(book, board: checkpoint.board, local: version, checkpoint: stamp)
        let saved = try PropertyListDecoder().decode(CloudCheckpoint.self, from: Data(contentsOf: checkpointURL))
        XCTAssertEqual(saved.exportedVersion, version)
        cache.advance(changed: ["unrelated"], current: UUID())
        XCTAssertTrue(cache.canSkip(book, local: version, checkpoint: stamp))
        book.name = "new title"
        let stale = try await worker.export(book, version: version)
        XCTAssertNil(stale)
        XCTAssertFalse(cache.canSkip(book, local: try BoardFileVersion(book), checkpoint: stamp))
        book.name = "original"
        try book.store.saveSuffix([], zoom: 2, center: .zero, base: base)
        XCTAssertFalse(cache.canSkip(book, local: try BoardFileVersion(book), checkpoint: stamp))
        XCTAssertFalse(cache.canSkip(book, local: version, checkpoint: nil))
        cache.advance(changed: [checkpoint.board], current: UUID())
        XCTAssertFalse(cache.canSkip(book, local: version, checkpoint: stamp))
        cache.remember(book, board: checkpoint.board, local: version, checkpoint: stamp)
        cache.advance(changed: [], current: book.id)
        XCTAssertFalse(cache.canSkip(book, local: version, checkpoint: stamp))
    }

    @MainActor
    func testVerifiedUnrelatedDriveBatchSkipsOnlyRedundantMediaReads() async throws {
        try await withDriveFixture { account, _, _ in
            var source = CloudCheckpoint()
            let packs = try CloudArchive.delta(title: "A", board: textBoard(["a": "One"]), checkpoint: &source)
            let data = try XCTUnwrap(packs.first)
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            DriveSessionStub.update(data, offline: false, checksum: digest)
            let client = try await account.driveClient(interactive: false)
            let (_, firstCursor) = try await client.changes(after: "initial")
            XCTAssertEqual(DriveSessionStub.mediaReads, 1)
            let other = UUID().uuidString.lowercased()
            let (empty, secondCursor) = try await client.changes(after: "initial", only: other)
            XCTAssertTrue(empty.affectedIDs.isEmpty)
            XCTAssertEqual(firstCursor, secondCursor)
            XCTAssertEqual(DriveSessionStub.mediaReads, 1)
            let (positive, _) = try await client.changes(after: "initial", only: source.board)
            XCTAssertTrue(positive.affectedIDs.contains(source.board))
            XCTAssertEqual(DriveSessionStub.mediaReads, 2)

            DriveSessionStub.update(data, offline: false) // no trusted metadata
            _ = try await client.changes(after: "initial", only: other)
            XCTAssertEqual(DriveSessionStub.mediaReads, 1)
            DriveSessionStub.update(data, offline: false, checksum: String(repeating: "0", count: 64))
            do {
                _ = try await client.changes(after: "initial", only: other)
                XCTFail("changed checksum must be verified, never skipped")
            } catch CloudFailure.invalid { }
            XCTAssertEqual(DriveSessionStub.mediaReads, 1)
        }
    }
}

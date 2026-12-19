import XCTest
@testable import MilesWrite

final class NotebookMirrorTests: XCTestCase {
    func testOnlyExactBaseOrFirstWriteMayPublish() {
        XCTAssertTrue(MirrorReceipt.allow(previous: nil, remote: nil))
        XCTAssertTrue(MirrorReceipt.allow(previous: "unchanged", remote: "unchanged"))
        XCTAssertFalse(MirrorReceipt.allow(previous: nil, remote: "created elsewhere"))
        XCTAssertFalse(MirrorReceipt.allow(previous: "local base", remote: "new server version"))
        XCTAssertFalse(MirrorReceipt.allow(previous: "deleted elsewhere", remote: nil))
    }
    func testPrivateZoneChangesForEitherIdentity() throws {
        let a = String(repeating: "a", count: 64), b = String(repeating: "b", count: 64)
        let alice = ICloudBackupOwner(id: "synthetic-one"), bob = ICloudBackupOwner(id: "synthetic-two")
        let aa = try MirrorScope(owner: alice, workspace: a)
        let ab = try MirrorScope(owner: alice, workspace: b)
        let ba = try MirrorScope(owner: bob, workspace: a)
        XCTAssertNotEqual(aa.fingerprint, ab.fingerprint)
        XCTAssertNotEqual(aa.fingerprint, ba.fingerprint)
        XCTAssertEqual(aa.zone.ownerName, alice.id)
        XCTAssertTrue(aa.zone.zoneName.hasPrefix("mirror-v1-"))
        XCTAssertThrowsError(try MirrorScope(owner: alice, workspace: ""))
        XCTAssertThrowsError(try MirrorScope(owner: alice, workspace: "../sibling"))
    }
}

extension NotebookMirrorTests {
    func testAcknowledgedWriteRepairsLostReceiptAndRejectsChangedPreview() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let book = Notebook(id: UUID(), name: "Mirror", filename: "note.mwpk", directory: root)
        try book.store.save(Board(blocks: [BoardBlock(kind: .text, text: "original")]))
        let stamp = try XCTUnwrap(ICloudBackupSnapshot.stamp(book))
        let snap = try ICloudBackupSnapshot.fromDisk(book, stamp: stamp)
        let remote = MirrorHead(id: book.id, name: snap.title, hash: snap.digest, bytes: snap.data.count,
                                tag: "new", date: Date())
        var receipts = [MirrorHead]()
        let repaired = try await MirrorReceipt.reconcile(remote, previous: "older", snapshot: snap,
            verify: {}, persist: { receipts.append($0) })
        XCTAssertTrue(repaired)
        XCTAssertEqual(receipts, [remote])
        do {
            _ = try await MirrorReceipt.reconcile(remote, previous: nil, snapshot: snap,
                verify: { throw MirrorFailure.unavailable }, persist: { receipts.append($0) })
            XCTFail("Stale identity")
        } catch MirrorFailure.unavailable {}
        let changed = MirrorHead(id: book.id, name: "changed", hash: snap.digest, bytes: snap.data.count,
                                 tag: "newer", date: Date())
        do {
            _ = try await MirrorReceipt.reconcile(changed, previous: "new", snapshot: snap,
                verify: {}, persist: { receipts.append($0) })
            XCTFail("Concurrent write")
        } catch MirrorFailure.conflict {}
        XCTAssertEqual(receipts, [remote])
        try MirrorReceipt.requireCurrent(remote, latest: remote)
        XCTAssertThrowsError(try MirrorReceipt.requireCurrent(remote, latest: changed))
        XCTAssertThrowsError(try MirrorReceipt.requireCurrent(remote, latest: nil))
        XCTAssertEqual(try ICloudBackupSnapshot.stamp(book), stamp)
    }
}

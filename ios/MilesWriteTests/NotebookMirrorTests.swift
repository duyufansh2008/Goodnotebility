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

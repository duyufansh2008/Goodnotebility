#if DEBUG
import Foundation
import XCTest
@testable import MilesWrite

final class DriveV2ReplayTests: XCTestCase {
    typealias Lab = DriveV2Lab
    private func withRoot(_ action: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try action(root)
    }
    private func apply(_ packet: Lab.Packet, to db: DriveV2Replay) throws -> Data {
        try db.begin(packet.descriptor, expectedRevision: packet.revision)
        for id in try db.missing(for: packet.revision) {
            try db.stage(try XCTUnwrap(packet.payloads[id]), chunk: id, for: packet.revision)
        }
        return try db.finish(packet.revision)
    }

    func testStagingRequiresSupportedScopedImmutableLinkAndUnambiguousIDs() throws {
        let scope = try Lab.Scope(subject: "fake-owner", book: UUID())
        let packet = try Lab.Packet(snapshot: Data(repeating: 7, count: Lab.chunkSize * 2), scope: scope)
        func link(_ version: Int, _ next: String, _ ids: [String]) -> DriveV2Staging.Link {
            .init(wire: version, owner: scope.owner, book: scope.book, successor: next,
                  descriptor: packet.descriptor, files: ids)
        }
        XCTAssertNoThrow(try link(2, "next", ["one", "one"]).validate(in: scope, occupied: "here"))
        XCTAssertThrowsError(try link(3, "next", ["one", "one"]).validate(in: scope, occupied: "here"))
        XCTAssertThrowsError(try link(2, "here", ["one", "one"]).validate(in: scope, occupied: "here"))
        XCTAssertThrowsError(try link(2, "next", ["one", "two"]).validate(in: scope, occupied: "here"))
        XCTAssertThrowsError(try link(2, "next", ["next", "next"]).validate(in: scope, occupied: "here"))
        XCTAssertThrowsError(try link(2, "../other", ["one", "one"]).validate(in: scope, occupied: "here"))
        let another = try Lab.Scope(subject: "other-owner", book: scope.book)
        XCTAssertThrowsError(try link(2, "next", ["one", "one"]).validate(in: another, occupied: "here"))
    }

    func testStagingRetryReusesFirstDurablePlanAndIsNotABackupReceipt() throws {
        let scope = try Lab.Scope(subject: "fixture", book: UUID())
        let key = Lab.digest(Data("reserved slot + parent + candidate".utf8))
        let first = Data("first-generated-ids".utf8)
        try withRoot { root in
            do {
                let store = try DriveV2Replay(scope: scope, privateRoot: root)
                XCTAssertNil(try store.outbound(key: key, candidate: nil))
                XCTAssertEqual(try store.outbound(key: key, candidate: first), first)
            }
            let reopened = try DriveV2Replay(scope: scope, privateRoot: root)
            XCTAssertEqual(try reopened.outbound(key: key, candidate: Data("different".utf8)), first)
            XCTAssertThrowsError(try reopened.finish(key))
        }
    }

    func testGoldenFramingAndUnsupportedInputs() throws {
        let book = try XCTUnwrap(UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
        let scope = try Lab.Scope(subject: "sample", book: book)
        let packet = try Lab.Packet(snapshot: Data("abc".utf8), scope: scope)
        XCTAssertEqual(packet.descriptor.count, 142)
        XCTAssertEqual(packet.revision.map { String(format: "%02x", $0) }.joined(),
                       "48125a12d8d14c96dfdb85cbe1f99c3f36d95b6c6ed8fd08a416249139ccbbff")
        try withRoot { root in
            let db = try DriveV2Replay(scope: scope, privateRoot: root)
            var unknown = packet.descriptor
            unknown[4] = 3
            for bad in [unknown, Data(packet.descriptor.dropLast()), packet.descriptor + Data([0])] {
                XCTAssertThrowsError(try db.begin(bad, expectedRevision: Lab.digest(bad)))
            }
            XCTAssertThrowsError(try db.begin(packet.descriptor, expectedRevision: Data(repeating: 0, count: 32)))
            XCTAssertThrowsError(try Lab.Packet(snapshot: Data(), scope: scope))
            XCTAssertThrowsError(try Lab.Packet(snapshot: Data([1]), scope: scope, parent: Data([1])))
        }
    }

    func testInterruptedReplayOnlyNeedsMissingUniqueChunksAfterReopen() throws {
        let scope = try Lab.Scope(subject: "fixture-A", book: UUID())
        let a = Data(repeating: 11, count: Lab.chunkSize), b = Data([22])
        let snapshot = a + a + b
        let packet = try Lab.Packet(snapshot: snapshot, scope: scope)
        let aid = Lab.digest(a), bid = Lab.digest(b)
        try withRoot { root in
            do {
                let db = try DriveV2Replay(scope: scope, privateRoot: root)
                try db.begin(packet.descriptor, expectedRevision: packet.revision)
                XCTAssertEqual(try db.missing(for: packet.revision), [aid, bid])
                try db.stage(a, chunk: aid, for: packet.revision)
                try db.stage(a, chunk: aid, for: packet.revision)
                XCTAssertThrowsError(try db.stage(Data([23]), chunk: bid, for: packet.revision))
                XCTAssertThrowsError(try db.finish(packet.revision))
            }
            let db = try DriveV2Replay(scope: scope, privateRoot: root)
            try db.begin(packet.descriptor, expectedRevision: packet.revision)
            XCTAssertEqual(try db.missing(for: packet.revision), [bid])
            XCTAssertEqual(try apply(packet, to: db), snapshot)
            XCTAssertEqual(try apply(packet, to: db), snapshot)
            XCTAssertEqual(try db.missing(for: packet.revision), [])
        }
    }

    func testScopeIsolationBodyIntegrityAndSiblings() throws {
        let book = UUID()
        let scope = try Lab.Scope(subject: "A", book: book)
        let prefix = Data(repeating: 5, count: Lab.chunkSize)
        let base = try Lab.Packet(snapshot: prefix + Data([0]), scope: scope)
        let lhs = try Lab.Packet(snapshot: prefix + Data([1]), scope: scope, parent: base.revision)
        let rhs = try Lab.Packet(snapshot: prefix + Data([2]), scope: scope, parent: base.revision)
        try withRoot { root in
            let db = try DriveV2Replay(scope: scope, privateRoot: root)
            XCTAssertThrowsError(try db.begin(lhs.descriptor, expectedRevision: lhs.revision))
            _ = try apply(base, to: db)
            try db.begin(lhs.descriptor, expectedRevision: lhs.revision)
            XCTAssertEqual(try db.missing(for: lhs.revision), [Lab.digest(Data([1]))])
            XCTAssertThrowsError(try db.compare(lhs.revision, with: base.revision))
            _ = try apply(lhs, to: db)
            _ = try apply(rhs, to: db)
            XCTAssertEqual(try db.compare(lhs.revision, with: lhs.revision), .identical)
            XCTAssertEqual(try db.compare(lhs.revision, with: base.revision), .directChild)
            XCTAssertEqual(try db.compare(lhs.revision, with: rhs.revision), .keepBoth)
            XCTAssertEqual(try db.finish(lhs.revision), prefix + Data([1]))
            XCTAssertEqual(try db.finish(rhs.revision), prefix + Data([2]))

            var invalid = base.descriptor
            // 5-byte header + 68-byte scope + 1-byte root flag + 4-byte size.
            invalid[78] ^= 1
            let invalidID = Lab.digest(invalid)
            try db.begin(invalid, expectedRevision: invalidID)
            XCTAssertEqual(try db.missing(for: invalidID), [])
            XCTAssertThrowsError(try db.finish(invalidID))
            XCTAssertThrowsError(try db.compare(invalidID, with: base.revision))

            for other in [try Lab.Scope(subject: "B", book: book), try Lab.Scope(subject: "A", book: UUID())] {
                let isolated = try DriveV2Replay(scope: other, privateRoot: root)
                XCTAssertThrowsError(try isolated.begin(base.descriptor, expectedRevision: base.revision))
                XCTAssertThrowsError(try isolated.finish(base.revision))
            }
        }
    }
}
#endif

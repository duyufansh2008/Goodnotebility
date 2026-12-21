import PencilKit
import CryptoKit
import XCTest
@testable import MilesWrite

extension CloudTests {
    func testCloudV1BatchesReplayAndDeletion() throws {
        let items = (1...55).map { n -> [String: Any] in
            ["id": "note-\(n)", "tool": "text", "x": 10, "y": 20, "color": "#121212",
             "size": 20, "width": 200, "text": "画板内容"]
        }
        let input: [String: Any] = ["format": "miles-write", "version": 4, "strokes": items]
        let board = try JSONSerialization.data(withJSONObject: input)
        let packs = try CloudArchive.packs(title: "试写", board: board)
        XCTAssertEqual(packs.count, 2)
        var archive = CloudArchive()
        for pack in packs.reversed() { try archive.apply(pack) }
        try archive.apply(packs[0])
        let copy = try XCTUnwrap(archive.copies().first)
        XCTAssertEqual(copy.title, "试写")
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: copy.data) as? [String: Any])
        XCTAssertEqual((payload["strokes"] as? [[String: Any]])?.count, 55)
        let deletion: [String: Any] = [
            "key": [copy.id, ""],
            "stamp": ["n": 2, "writer": UUID().uuidString] as [String: Any],
            "value": ["uuid": copy.id, "title": "", "manual": true, "deleted": true] as [String: Any]
        ]
        let pack: [String: Any] = ["format": "miles-write-drive", "version": 1, "changes": [deletion]]
        try archive.apply(JSONSerialization.data(withJSONObject: pack))
        try archive.apply(packs[0])
        XCTAssertTrue(try archive.copies().isEmpty)
        XCTAssertTrue(archive.affectedIDs.contains(copy.id))
    }

    func testCloudCopiesRejectDuplicateKeysAndUnknownVersions() throws {
        let item = ["id": "same", "tool": "pencil"]
        let input: [String: Any] = ["format": "miles-write", "version": 4, "strokes": [item, item]]
        let board = try JSONSerialization.data(withJSONObject: input)
        XCTAssertThrowsError(try CloudArchive.packs(title: "重复标识", board: board))
        var archive = CloudArchive()
        XCTAssertThrowsError(try archive.apply(Data("{}".utf8)))
    }

    func testIncrementalBackupAndInterruptedInsert() throws {
        var cp = CloudCheckpoint()
        func snapshot(_ ids: [String]) throws -> Data {
            let items = ids.map { ["id": $0, "tool": "text"] }
            let file: [String: Any] = ["format": "miles-write", "version": 4, "strokes": items]
            return try JSONSerialization.data(withJSONObject: file)
        }
        let first = try CloudArchive.delta(title: "画板", board: snapshot(["a"]), checkpoint: &cp)
        XCTAssertEqual(first.count, 1)
        try cp.checkChanges(first[0])
        cp.pending = []
        let second = try CloudArchive.delta(title: "画板", board: snapshot(["a"]), checkpoint: &cp)
        XCTAssertTrue(second.isEmpty)
        _ = try CloudArchive.delta(title: "画板", board: snapshot(["a", "b"]), checkpoint: &cp)
        XCTAssertEqual(cp.pending, ["b"])
        let deletion = try CloudArchive.delta(title: "画板", board: snapshot(["a"]), checkpoint: &cp)
        let batch = try XCTUnwrap(JSONSerialization.jsonObject(with: deletion[0]) as? [String: Any])
        let changes = try XCTUnwrap(batch["changes"] as? [[String: Any]])
        XCTAssertEqual(changes.count, 1)
        XCTAssertTrue(changes[0]["value"] is NSNull)
        var foreign = CloudCheckpoint()
        foreign.board = cp.board
        let edit = try CloudArchive.delta(title: "异地", board: snapshot(["a"]), checkpoint: &foreign)
        XCTAssertThrowsError(try cp.checkChanges(edit[0]))
    }

    func testDeltaReplaysPendingOnlyDeletionsInSortedBatches() throws {
        let obsolete = (0..<60).map { "gone-\($0)" } + ["late"]
        func snapshot(_ ids: [String]) throws -> Data {
            try JSONSerialization.data(withJSONObject: [
                "format": "miles-write", "version": 4,
                "strokes": ids.map { ["id": $0, "tool": "text"] }
            ] as [String: Any])
        }
        func unpack(_ packs: [Data], checkpoint: CloudCheckpoint) throws -> [[(key: String, deleted: Bool)]] {
            try packs.map { data in
                try checkpoint.checkChanges(data)
                let pack = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                return try XCTUnwrap(pack["changes"] as? [[String: Any]]).map { change in
                    let key = try XCTUnwrap((change["key"] as? [String])?.last)
                    return (key, change["value"] is NSNull)
                }
            }
        }

        var checkpoint = CloudCheckpoint()
        _ = try CloudArchive.delta(title: "笔记", board: snapshot(["keep"] + obsolete), checkpoint: &checkpoint)
        checkpoint.pending = ["late"] // "late" is both in the old hashes and still pending.
        let first = try CloudArchive.delta(title: "笔记", board: snapshot(["keep"]), checkpoint: &checkpoint)
        let deletions = try unpack(first, checkpoint: checkpoint)
        XCTAssertEqual(deletions.map(\.count), [48, 13])
        XCTAssertTrue(deletions.joined().allSatisfy { $0.deleted })
        XCTAssertEqual(deletions.joined().map { $0.key }, obsolete.sorted())
        XCTAssertEqual(checkpoint.pending, Set(obsolete))
        XCTAssertTrue(obsolete.allSatisfy { checkpoint.hashes[$0] == nil })

        // Keep the unacknowledged deletions through relaunch, but upload any restored key as a live record.
        checkpoint = try PropertyListDecoder().decode(CloudCheckpoint.self, from: PropertyListEncoder().encode(checkpoint))
        let restored = obsolete[0]
        let pendingDeletions = obsolete.filter { $0 != restored } + ["keep"]
        let retry = try CloudArchive.delta(title: "笔记", board: snapshot([restored]), checkpoint: &checkpoint)
        let edits = try unpack(retry, checkpoint: checkpoint)
        XCTAssertEqual(edits.map(\.count), [48, 14])
        XCTAssertEqual(edits.joined().filter { !$0.deleted }.map { $0.key }, [restored])
        XCTAssertEqual(edits.joined().filter { $0.deleted }.map { $0.key }, pendingDeletions.sorted())
        XCTAssertEqual(checkpoint.pending, Set(pendingDeletions + [restored]))
        XCTAssertNotNil(checkpoint.hashes[restored])

        checkpoint.pending.removeAll() // Simulate matching remote acknowledgements.
        XCTAssertTrue(try CloudArchive.delta(title: "笔记", board: snapshot([restored]), checkpoint: &checkpoint).isEmpty)
    }

    private func board(_ records: [[String: String]]) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["format": "miles-write", "version": 4, "strokes": records] as [String: Any])
    }

    func testLinkedDrawingDoesNotReuploadConvertedInkAndKeepsRemoteKeys() throws {
        let wire = try board([["tool": "pencil", "id": "web-a"], ["tool": "text", "id": "note", "text": "first"]])
        let remote = CloudCopy(id: "home", title: "练习", data: wire, revision: 18)
        let converted = try board([["tool": "text", "id": "note", "text": "first"], ["tool": "pencil", "id": "local-hash"]])
        let baseline = try CloudCheckpoint.linked(remote, native: converted, cursor: "page1")
        var checkpoint = try PropertyListDecoder().decode(CloudCheckpoint.self, from: PropertyListEncoder().encode(baseline))
        XCTAssertEqual(checkpoint.board, "home")
        XCTAssertEqual(checkpoint.clock, 18)
        XCTAssertTrue(checkpoint.pending.isEmpty)
        XCTAssertEqual(checkpoint.cursor, "page1")
        XCTAssertTrue(try CloudArchive.delta(title: "练习", board: converted, checkpoint: &checkpoint).isEmpty)
        let edited = try board([["tool": "text", "id": "note", "text": "second"]])
        let packs = try CloudArchive.delta(title: "练习", board: edited, checkpoint: &checkpoint)
        XCTAssertEqual(packs.count, 1)
        XCTAssertEqual(checkpoint.clock, 19)
        XCTAssertEqual(checkpoint.pending, ["note", "web-a"])
        let pack = try XCTUnwrap(JSONSerialization.jsonObject(with: packs[0]) as? [String: Any])
        let edits = try XCTUnwrap(pack["changes"] as? [[String: Any]])
        XCTAssertEqual(edits.count, 2)
        XCTAssertEqual(edits.last?["key"] as? [String], ["home", "web-a"])
        XCTAssertTrue(edits.last?["value"] is NSNull)
        XCTAssertThrowsError(try baseline.checkChanges(packs[0]))
        XCTAssertNoThrow(try checkpoint.checkChanges(packs[0]))
    }

    func testLinkedDrawingStopsAtUnsafeMappingOrConcurrentEdit() throws {
        let wire = try board([["tool": "eraser", "id": "web-a"]])
        let remote = CloudCopy(id: "home", title: "练习", data: wire, revision: 10)
        XCTAssertThrowsError(try CloudCheckpoint.linked(remote, native: wire, cursor: "page1"))
        let valid = try board([["tool": "text", "id": "key"]])
        let source = CloudCopy(id: "home", title: "练习", data: valid, revision: 10)
        XCTAssertThrowsError(try CloudCheckpoint.linked(source, native: valid, cursor: ""))
        let checkpoint = try CloudCheckpoint.linked(source, native: valid, cursor: "start")
        var other = CloudCheckpoint()
        other.board = "home"
        let foreign = try CloudArchive.delta(title: "网页改动", board: valid, checkpoint: &other)
        XCTAssertThrowsError(try checkpoint.checkChanges(foreign[0]))
        other = CloudCheckpoint()
        let independent = try CloudArchive.delta(title: "无关画板", board: valid, checkpoint: &other)
        XCTAssertNoThrow(try checkpoint.checkChanges(independent[0]))
    }

    private func chunked(_ chunks: [Data]) throws -> Data {
        let header = try JSONSerialization.data(withJSONObject: ["sizes": chunks.map(\.count)])
        var data = Data(("MilesWrite/5\n" + String(format: "%08d", header.count)).utf8)
        data.append(header)
        for part in chunks { data.append(part) }
        return data
    }

    func testV5DriveExportLinkAndRejectedPartialBatch() throws {
        let first = Data(#"[{"id":"a","tool":"text"}]"#.utf8)
        let second = Data(#"[{"id":"b","tool":"text"}]"#.utf8)
        let input = try chunked([first, second])
        let packets = try CloudArchive.packs(title: "批注", board: input)
        var archive = CloudArchive()
        for packet in packets { try archive.apply(packet) }
        let copy = try XCTUnwrap(archive.copies().first)
        var checkpoint = try CloudCheckpoint.linked(copy, native: input, cursor: "before")
        XCTAssertTrue(try CloudArchive.delta(title: copy.title, board: input, checkpoint: &checkpoint).isEmpty)
        XCTAssertEqual(checkpoint.hashes.count, 3)
        let expected = checkpoint.hashes
        for bad in [try chunked([first, first]), Data(input.dropLast()), input + Data([0])] {
            XCTAssertThrowsError(try CloudArchive.delta(title: "new", board: bad, checkpoint: &checkpoint))
            XCTAssertEqual(checkpoint.hashes, expected)
            XCTAssertEqual(checkpoint.clock, copy.revision)
            XCTAssertTrue(checkpoint.pending.isEmpty)
        }
        let oneItem = try chunked([first])
        XCTAssertEqual(try CloudArchive.delta(title: copy.title, board: oneItem, checkpoint: &checkpoint).count, 1)
        XCTAssertEqual(checkpoint.pending, ["b"])
    }

    func testConfirmedAttachmentIsSkippedAfterInterruptedUpload() throws {
        var checkpoint = CloudCheckpoint()
        let doc = ["id": "file", "tool": "document", "original": "data:image/png;base64,AA=="]
        let first = try board([doc, ["tool": "text", "id": "caption", "text": "first"]])
        let packets = try CloudArchive.delta(title: "本机", board: first, checkpoint: &checkpoint)
        XCTAssertEqual(packets.count, 3)
        var archive = CloudArchive()
        for packet in packets.prefix(2) { try archive.apply(packet) }
        let pull = try archive.incoming(checkpoint, cursor: "resume")
        XCTAssertEqual(pull.acknowledged, ["", "file"])
        checkpoint.pending.subtract(pull.acknowledged)
        let retry = try CloudArchive.delta(title: "本机", board: first, checkpoint: &checkpoint)
        XCTAssertEqual(retry.count, 1)
        XCTAssertEqual(try CloudCheckpoint.keys(in: retry[0], board: checkpoint.board), ["caption"])
        checkpoint.pending = []
        let later = try board([doc, ["tool": "text", "id": "caption", "text": "second"]])
        let final = try CloudArchive.delta(title: "本机", board: later, checkpoint: &checkpoint)
        XCTAssertEqual(final.count, 1)
        XCTAssertEqual(try CloudCheckpoint.keys(in: final[0], board: checkpoint.board), ["caption"])
    }

    func testTenThousandInkIdentifiersSurviveNativeRelinkAndOneErasure() throws {
        let count = 10_017
        let erased = count / 2
        func inkFile(native: Bool, omit: Int? = nil) throws -> Data {
            var chunks = [Data]()
            var batch = [[String: Any]]()
            for index in 0..<count {
                let n = native ? index : count - 1 - index
                if n == omit { continue }
                let id = (native ? "hash-" : "pen-") + String(format: "%05d", n)
                let point: [String: Any] = ["x": n, "y": 25, "t": 0, "p": 0.6, "az": 0, "alt": 1.5, "roll": 0]
                batch.append(["tool": n % 8 == 0 ? "marker" : "pencil", "id": id,
                              "size": 2, "angle": 0, "points": [point], "color": "#151716"])
                if batch.count == 1024 {
                    chunks.append(try JSONSerialization.data(withJSONObject: batch))
                    batch.removeAll(keepingCapacity: true)
                }
            }
            if !batch.isEmpty { chunks.append(try JSONSerialization.data(withJSONObject: batch)) }
            return try chunked(chunks)
        }
        let remote = CloudCopy(id: "home", title: "大画板", data: try inkFile(native: false), revision: 830)
        let native = try inkFile(native: true)
        let baseline = try CloudCheckpoint.linked(remote, native: native, cursor: "size-test")
        let stored = try PropertyListEncoder().encode(baseline)
        var checkpoint = try PropertyListDecoder().decode(CloudCheckpoint.self, from: stored)
        XCTAssertEqual(checkpoint.hashes.count, count + 1)
        XCTAssertEqual(checkpoint.aliases?.count, count)
        XCTAssertTrue(try CloudArchive.delta(title: "大画板", board: native, checkpoint: &checkpoint).isEmpty)
        let edited = try inkFile(native: true, omit: erased)
        let packets = try CloudArchive.delta(title: "大画板", board: edited, checkpoint: &checkpoint)
        XCTAssertEqual(packets.count, 1)
        let keys = try CloudCheckpoint.keys(in: XCTUnwrap(packets.first), board: "home")
        XCTAssertEqual(keys, ["pen-" + String(format: "%05d", erased)])
    }

    func testRejectForeignTypesInDriveMetadata() throws {
        let board = UUID().uuidString.lowercased()
        let valid = UUID().uuidString.lowercased()
        func pack(_ field: String, _ value: Any) throws -> Data {
            var record: [String: Any] = ["title": "练习", "uuid": board, "manual": true]
            var stamp: [String: Any] = ["n": 1, "writer": valid]
            if field == "n" || field == "writer" { stamp[field] = value }
            else { record[field] = value }
            let edit: [String: Any] = ["value": record, "stamp": stamp, "key": [board, ""]]
            return try JSONSerialization.data(withJSONObject: ["format": "miles-write-drive",
                                                              "version": 1, "changes": [edit]] as [String: Any])
        }
        var archive = CloudArchive()
        try archive.apply(pack("n", 1))
        XCTAssertThrowsError(try archive.apply(pack("n", true)))
        XCTAssertThrowsError(try archive.apply(pack("manual", 1)))
        XCTAssertThrowsError(try archive.apply(pack("deleted", false)))
        XCTAssertThrowsError(try archive.apply(pack("title", String(repeating: "a", count: 101))))
        XCTAssertThrowsError(try archive.apply(pack("writer", "00000000-0000-1000-9000-000000000000")))
        XCTAssertEqual(try archive.copies().first?.title, "练习")
    }
}

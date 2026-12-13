import XCTest
@testable import MilesWrite

final class CloudTests: XCTestCase {
    func testCallbackIsBoundToLoginAndDoesNotExposeProof() throws {
        let login = try CloudLogin()
        XCTAssertFalse(login.start.absoluteString.contains(login.verifier))
        let code = String(repeating: "x", count: 43)
        let location = "mileswrite://oauth/complete?state=" + login.state + "&code=" + code
        let callback = try XCTUnwrap(URL(string: location))
        XCTAssertEqual(try login.exchange(callback)["verifier"], login.verifier)
        let unrelated = try CloudLogin()
        XCTAssertThrowsError(try unrelated.exchange(callback))
        for value in [location + "&code=" + code, location + "#bad",
                      location.replacingOccurrences(of: "oauth/", with: "other/"),
                      location.replacingOccurrences(of: "complete?", with: "other?")] {
            let url = try XCTUnwrap(URL(string: value))
            XCTAssertThrowsError(try login.exchange(url))
        }
    }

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
    }

    func testCloudCopiesRejectDuplicateKeysAndUnknownVersions() throws {
        let item = ["id": "same", "tool": "pencil"]
        let input: [String: Any] = ["format": "miles-write", "version": 4, "strokes": [item, item]]
        let board = try JSONSerialization.data(withJSONObject: input)
        XCTAssertThrowsError(try CloudArchive.packs(title: "重复标识", board: board))
        var archive = CloudArchive()
        XCTAssertThrowsError(try archive.apply(Data("{}".utf8)))
    }
}

extension CloudTests {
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
}

extension CloudTests {
    @MainActor
    func testAutomaticSyncConsentIsPerLoginAndNotebook() {
        let id = UUID()
        let approved = CloudAccount.consent(subject: "one", expires: 123, id: id)
        XCTAssertEqual(approved, CloudAccount.consent(subject: "one", expires: 123, id: id))
        XCTAssertNotEqual(approved, CloudAccount.consent(subject: "two", expires: 123, id: id))
        XCTAssertNotEqual(approved, CloudAccount.consent(subject: "one", expires: 124, id: id))
        XCTAssertNotEqual(approved, CloudAccount.consent(subject: "one", expires: 123, id: UUID()))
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
}

extension CloudTests {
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
}

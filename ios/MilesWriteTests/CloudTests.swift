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

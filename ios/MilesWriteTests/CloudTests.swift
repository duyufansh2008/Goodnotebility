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

extension CloudTests {
    private func textBoard(_ rows: [String: String]) throws -> Data {
        let strokes: [[String: Any]] = rows.map { key, value in
            ["id": key, "tool": "text", "text": value, "x": 40, "y": 60,
             "width": 230, "size": 20, "color": "#000000"]
        }
        let file: [String: Any] = ["format": "miles-write", "version": 4, "strokes": strokes]
        return try JSONSerialization.data(withJSONObject: file)
    }

    private func base(_ input: Data) throws -> CloudCheckpoint {
        var checkpoint = CloudCheckpoint()
        _ = try CloudArchive.delta(title: "本机", board: input, checkpoint: &checkpoint)
        checkpoint.pending = []
        checkpoint.cursor = "before"
        return checkpoint
    }

    private func incoming(_ input: Data, original: CloudCheckpoint) throws -> CloudPull {
        var second = original
        second.writer = UUID().uuidString.lowercased()
        let batches = try CloudArchive.delta(title: "本机", board: input, checkpoint: &second)
        var archive = CloudArchive()
        for pack in batches.reversed() { try archive.apply(pack) }
        return try archive.incoming(original, cursor: "after")
    }

    private func texts(_ copy: CloudCopy) throws -> [String: String] {
        var result: [String: String] = [:]
        try CloudArchive.enumerate(copy.data) { items in
            for item in items {
                let id = try XCTUnwrap(item["id"] as? String)
                result[id] = item["text"] as? String
            }
        }
        return result
    }

    func testDisjointSyncKeepsOfflineEditsAndAppliesRemoteDelete() throws {
        let original = try base(textBoard(["a": "old", "b": "old", "c": "remove"]))
        let pull = try incoming(textBoard(["a": "old", "b": "web", "d": "new"]), original: original)
        let local = try textBoard(["a": "offline", "b": "old", "c": "remove"])
        let merge = try CloudMerge(pull: pull, base: original, title: "本机", snapshot: local)
        XCTAssertTrue(merge.conflicts.isEmpty)
        let result = try merge.merged(nil)
        XCTAssertEqual(try texts(result.0), ["a": "offline", "b": "web", "d": "new"])
        XCTAssertEqual(result.1, ["a"])
        XCTAssertEqual(result.2, ["b", "c", "d"])
        XCTAssertEqual(result.0.revision, 2)
    }

    @MainActor
    func testNativeRemoteInstallPreservesCameraAndDoesNotEchoReceivedObjects() throws {
        var scene = Board()
        scene.blocks = [BoardBlock(id: "t", kind: .text, title: "本机", text: "old")]
        scene.center = CGPoint(x: 100, y: 420)
        scene.zoom = 2.5
        let snapshot = try WebBoard.export(scene, visible: .zero)
        let original = try base(snapshot)
        let pull = try incoming(textBoard(["t": "updated"]), original: original)
        let merge = try CloudMerge(pull: pull, base: original, title: "本机", snapshot: snapshot)
        let applied = try merge.apply(to: scene, choice: nil)
        XCTAssertEqual(applied.0.zoom, scene.zoom)
        XCTAssertEqual(applied.0.center, scene.center)
        XCTAssertEqual(applied.0.blocks.first?.text, "updated")
        var checkpoint = applied.2
        XCTAssertEqual(checkpoint.cursor, "after")
        XCTAssertEqual(checkpoint.writer, original.writer)
        let encoded = try WebBoard.export(applied.0, visible: .zero)
        XCTAssertTrue(try CloudArchive.delta(title: applied.1, board: encoded, checkpoint: &checkpoint).isEmpty)
    }

    func testSimultaneousEditRequiresBoundExplicitDecision() throws {
        let original = try base(textBoard(["a": "old"]))
        let pull = try incoming(textBoard(["a": "web"]), original: original)
        let local = try textBoard(["a": "local"])
        let merge = try CloudMerge(pull: pull, base: original, title: "本机", snapshot: local)
        XCTAssertEqual(merge.conflicts, ["a"])
        XCTAssertThrowsError(try merge.merged(nil))
        let keep = merge.decision(preferRemote: false)
        let kept = try merge.merged(keep)
        XCTAssertEqual(try texts(kept.0), ["a": "local"])
        XCTAssertEqual(kept.1, ["a"])
        let applied = try merge.merged(merge.decision(preferRemote: true))
        XCTAssertEqual(try texts(applied.0), ["a": "web"])
        XCTAssertTrue(applied.1.isEmpty)
        let different = try CloudMerge(pull: pull, base: original, title: "本机", snapshot: textBoard(["a": "newer"]))
        XCTAssertThrowsError(try different.merged(keep))
        let later = try incoming(textBoard(["a": "later"]), original: original)
        let stale = try CloudMerge(pull: later, base: original, title: "本机", snapshot: local)
        XCTAssertThrowsError(try stale.merged(keep))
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

    func testRemoteBoardDeletionStopsQueuedWrites() throws {
        var original = try base(textBoard(["a": "old"]))
        let tombstone = try original.tombstone()
        var archive = CloudArchive()
        try archive.apply(tombstone)
        let pull = try archive.incoming(original, cursor: "deleted")
        XCTAssertTrue(pull.deleted)
        XCTAssertThrowsError(try CloudMerge(pull: pull, base: original, title: "本机", snapshot: textBoard(["a": "offline"])))
        original.pending.insert("a")
        XCTAssertThrowsError(try original.tombstone())
        XCTAssertTrue(try archive.copies().isEmpty)
    }

    func testSettingsAllowlistExcludesConsentAndPrivateSwitches() throws {
        let id = "DrivePreferences.fixture." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        defer { defaults.removePersistentDomain(forName: id) }
        defaults.set("dark", forKey: "writeAppearance")
        defaults.set(true, forKey: "shapeAssist")
        for key in ["Drive.consent.fake", "localOCR", "autoName", "holdToSendScreenshot", "summonAssistant"] {
            defaults.set(true, forKey: key)
        }
        let snapshot = DrivePreferences(defaults: defaults)
        let bytes = try JSONEncoder().encode(snapshot)
        let doc = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        XCTAssertEqual(Set(doc.keys), ["appearance", "version", "hover", "shapes", "lowPower", "prediction", "fingerDrawing"])
        defaults.set(false, forKey: "localOCR")
        defaults.set("system", forKey: "writeAppearance")
        try snapshot.install(defaults: defaults)
        XCTAssertEqual(defaults.string(forKey: "writeAppearance"), "dark")
        XCTAssertFalse(defaults.bool(forKey: "localOCR"))
        var malformed = snapshot
        malformed.appearance = "unsupported"
        XCTAssertThrowsError(try malformed.install(defaults: defaults))
    }
}

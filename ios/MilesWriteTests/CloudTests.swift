import PencilKit
import CryptoKit
import XCTest
@testable import MilesWrite

final class CloudTests: XCTestCase {
    // Only a Bool crosses back to the main actor, not XCTestCase or XCTWaiter.Result.
    private static func didFulfill(_ signal: XCTestExpectation) async -> Bool {
        await XCTWaiter.fulfillment(of: [signal], timeout: 2) == .completed
    }

    @MainActor
    func testCancelledBrowserWaitClosesOnlyThatSessionAndIgnoresItsLateReply() async throws {
        let first = CloudBrowserAuthorization()
        let obsolete = URL(fileURLWithPath: "/obsolete")
        var stops = 0
        let waiting = XCTestExpectation(description: "browser started")
        let cancelled = XCTestExpectation(description: "caller resumed on cancellation")
        let worker = Task { @MainActor in
            defer { cancelled.fulfill() }
            do {
                _ = try await first.response { reply in
                    waiting.fulfill()
                    return { stops += 1; reply(obsolete) }
                }
                XCTFail("Cancelled authorization must not return a URL")
            } catch is CancellationError {} catch { XCTFail("Unexpected failure: \(error)") }
        }
        let waitingInTime = await Self.didFulfill(waiting)
        XCTAssertTrue(waitingInTime)
        worker.cancel()
        let cancelledInTime = await Self.didFulfill(cancelled)
        XCTAssertTrue(cancelledInTime)
        XCTAssertEqual(stops, 1)
        first.cancel()
        XCTAssertEqual(stops, 1)

        let next = CloudBrowserAuthorization()
        let current = URL(fileURLWithPath: "/current")
        let url = try await next.response { reply in
            reply(current)
            return { XCTFail("Completed sheet must not be cancelled") }
        }
        XCTAssertEqual(url, current)
        next.cancel()
    }

    @MainActor
    func testBrowserUnavailableAndRetiredAttemptNeverExchangeAURL() async {
        let failed = CloudBrowserAuthorization()
        do {
            _ = try await failed.response { reply in
                reply(URL(fileURLWithPath: "/late"))
                throw URLError(.cannotLoadFromNetwork)
            }
            XCTFail("Start failure must win over a late system callback")
        } catch { XCTAssertEqual((error as? URLError)?.code, .cannotLoadFromNetwork) }

        let retired = CloudBrowserAuthorization()
        retired.cancel()
        do {
            _ = try await retired.response { _ in XCTFail("Retired attempt presented a sheet"); return {} }
            XCTFail("Retired authorization returned a URL")
        } catch { XCTAssertTrue(error is CancellationError) }
    }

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

    @MainActor
    func testPageReorderAndConcurrentContentDoNotSilentlyMoveText() throws {
        let a = NotePages.Sheet()
        let b = NotePages.Sheet()
        let pages = NotePages(sheets: [a, b])
        let original = Board(pages: pages)
        let saved = try base(WebBoard.export(original, visible: .zero))
        var edited = original
        var text = BoardBlock(id: "answer", kind: .text, title: "solution", text: "New answer on B")
        text.frame.origin.y = NotePages.pitch + 20
        edited.blocks = [text]
        let edit = try WebBoard.export(edited, visible: .zero)
        for order in [[a, NotePages.Sheet(), b], [b, a], [a]] {
            let reorganized = pages.reordered(original, into: order)
            let layout = try WebBoard.export(reorganized, visible: .zero)
            for (local, remote) in [(layout, edit), (edit, layout)] {
                let peer = try incoming(remote, original: saved)
                XCTAssertThrowsError(try CloudMerge(pull: peer, base: saved, title: "本机", snapshot: local)) {
                    guard let failure = $0 as? CloudFailure, case .unmappable = failure else {
                        return XCTFail("Unexpected error: \($0)")
                    }
                }
            }
            XCTAssertNoThrow(try CloudMerge(pull: incoming(layout, original: saved),
                                            base: saved, title: "本机", snapshot: WebBoard.export(original, visible: .zero)).merged(nil))
        }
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
        for key in ["Drive.consent.fake", "localOCR", "autoName", "holdToSendScreenshot"] {
            defaults.set(true, forKey: key)
        }
        defaults.set(PencilPressure.soft.rawValue, forKey: "pencilPressure")
        let snapshot = DrivePreferences(defaults: defaults)
        let bytes = try JSONEncoder().encode(snapshot)
        let doc = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        XCTAssertEqual(Set(doc.keys), ["appearance", "version", "hover", "shapes", "lowPower", "prediction", "fingerDrawing", "writing"])
        defaults.set(false, forKey: "localOCR")
        defaults.set("system", forKey: "writeAppearance")
        defaults.set(PencilPressure.standard.rawValue, forKey: "pencilPressure")
        try snapshot.install(defaults: defaults)
        XCTAssertEqual(defaults.string(forKey: "pencilPressure"), PencilPressure.soft.rawValue)
        XCTAssertEqual(defaults.string(forKey: "writeAppearance"), "dark")
        XCTAssertFalse(defaults.bool(forKey: "localOCR"))
        var malformed = snapshot
        malformed.appearance = "unsupported"
        XCTAssertThrowsError(try malformed.install(defaults: defaults))
    }
}

// Both URLProtocol fixtures are driven synchronously by URL loading on arbitrary threads.
// The reference is shareable, but the value is only accessible inside this one lock.
// The type constraints keep each stored value, capture and returned snapshot Sendable.
final class LockedDriveFixtureState<State: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: State

    init(_ value: State) { self.value = value }

    func withLock<Result: Sendable>(_ operation: @Sendable (inout State) -> Result) -> Result {
        lock.withLock { operation(&value) }
    }
}

// No OAuth request or Google API call leaves this test's ephemeral session.
// Every URL, including unexpected ones, is intercepted and fails closed.
private final class DriveSessionStub: URLProtocol, @unchecked Sendable {
    private struct Configuration: Sendable {
        var payload: Data?
        var offline = false
        var hold: String?
        var tokenStatus = 200
        var partial = false
        var listedChecksum: String?
        var recoveryBatches: [String: Data] = [:]
    }

    private struct State: Sendable {
        var config = Configuration()
        var attempts = 0, stopped = 0, waiting = 0, mediaCount = 0
        var uploadMethods: [String] = []
    }

    private static let fixture = LockedDriveFixtureState(State())

    static func update(_ data: Data?, offline: Bool, hold: String? = nil, tokenStatus: Int = 200, partial: Bool = false, checksum: String? = nil) {
        let config = Configuration(payload: data, offline: offline, hold: hold, tokenStatus: tokenStatus,
                                   partial: partial, listedChecksum: checksum)
        fixture.withLock { $0 = State(config: config) }
    }

    static func configureRecovery(_ batches: [Data]) {
        fixture.withLock {
            $0.config.recoveryBatches = Dictionary(uniqueKeysWithValues: batches.enumerated().map { ("recovery-\($0.offset)", $0.element) })
        }
    }

    static var mediaReads: Int { fixture.withLock { $0.mediaCount } }
    static var reads: Int { fixture.withLock { $0.attempts } }
    static var transfers: (held: Int, cancelled: Int, methods: [String]) {
        fixture.withLock { ($0.waiting, $0.stopped, $0.uploadMethods) }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func stopLoading() {
        guard let path = request.url?.path else { return }
        Self.fixture.withLock { if path == $0.config.hold { $0.stopped += 1 } }
    }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let range = request.value(forHTTPHeaderField: "Content-Range")
        let config = Self.fixture.withLock { state in
            if url.path == "/drive/v3/files/mock" { state.mediaCount += 1 }
            if url.path == "/drive/v3/changes" { state.attempts += 1 }
            if url.path == "/upload/drive/v3/files" { state.uploadMethods.append(range ?? url.query ?? "") }
            if url.path == state.config.hold { state.waiting += 1 }
            return state.config
        }
        if url.path == config.hold { return } // A connection which never delivers its response.
        var responseCode = 200
        let fixture = "drive-unittest"
        var headers = ["Content-Type": "application/json"]
        let json: [String: Any]
        switch url.path {
        case "/write/api/admin-session":
            json = ["subject": fixture, "drive": true, "role": "user", "expires": 4_000_000_000_000]
        case "/write/api/session":
            json = [:]
        case "/write/api/drive-token":
            guard request.value(forHTTPHeaderField: "X-Write-Subject") == fixture else {
                client?.urlProtocol(self, didFailWithError: URLError(.userAuthenticationRequired))
                return
            }
            responseCode = config.tokenStatus
            json = ["subject": fixture, "token": "mock", "expires": 4_000_000_000_000]
        case "/drive/v3/changes/startPageToken":
            json = ["startPageToken": "initial"]
        case "/drive/v3/changes":
            if config.offline {
                client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
                return
            }
            var list: [[String: Any]] = []
            if let data = config.payload {
                var file = ["name": "miles-write-v1-mock.json", "id": "mock", "size": String(data.count)]
                file["sha256Checksum"] = config.listedChecksum
                list.append(["file": file])
            }
            json = ["newStartPageToken": "incremental", "changes": list]
        case "/drive/v3/files":
            json = ["files": config.recoveryBatches.map { id, bytes in
                ["id": id, "name": "miles-write-v1-\(id).json", "size": String(bytes.count)]
            }]
        case "/drive/v3/files/mock":
            json = [:]
        case _ where config.recoveryBatches[url.lastPathComponent] != nil:
            json = [:]
        case "/upload/drive/v3/files":
            if request.value(forHTTPHeaderField: "Content-Range")?.hasPrefix("bytes */") == true {
                responseCode = 308
                headers["Range"] = "bytes=0-1048575"
            } else if let range = request.value(forHTTPHeaderField: "Content-Range") {
                let parts = range.split(whereSeparator: { " -/".contains($0) })
                guard parts.count == 4, let end = Int(parts[2]), let size = Int(parts[3]) else {
                    client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                    return
                }
                if end + 1 < size {
                    responseCode = 308
                    headers["Range"] = "bytes=0-\(config.partial ? end - 1 : end)"
                }
            } else if url.query?.contains("uploadType=multipart") == true {
                let type = request.value(forHTTPHeaderField: "Content-Type") ?? ""
                guard type.hasPrefix("multipart/related; boundary=") else {
                    client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                    return
                }
            } else { headers["Location"] = "https://www.googleapis.com/upload/drive/v3/files?upload_id=fixture" }
            json = ["id": "test-id"]
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        guard let response = HTTPURLResponse(url: url, statusCode: responseCode, httpVersion: "HTTP/1.1", headerFields: headers) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let body = config.recoveryBatches[url.lastPathComponent] ??
            (url.path == "/drive/v3/files/mock" ? config.payload : (try? JSONSerialization.data(withJSONObject: json)))
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }
}

extension CloudTests {
    @MainActor
    private func eventually(_ check: () -> Bool) async throws {
        let stop = ContinuousClock.now + .seconds(8)
        while !check() {
            if ContinuousClock.now > stop { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @MainActor
    func testOfflineRetryDetectsUnsavedSnapshotAndDefersMergeUntilEditorCloses() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let library = Library(root: root)
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.protocolClasses = [DriveSessionStub.self]
        let account = CloudAccount(configuration: config, stateDirectory: root, retryInterval: .milliseconds(30))
        defer {
            account.enableBackup(false)
            account.session.invalidateAndCancel()
            DriveSessionStub.update(nil, offline: false)
            try? FileManager.default.removeItem(at: root)
        }
        DriveSessionStub.update(nil, offline: false)
        account.configureSync(id: library.current.id, title: "guest", library: library, save: { true }) { Data() }
        try await account.admin("fixture", "mock")
        XCTAssertTrue(account.inAccountWorkspace)
        var scene = Board()
        scene.blocks = [BoardBlock(id: "a", kind: .text, title: "test", text: "old")]
        let original = library.current
        defer { UserDefaults.standard.removeObject(forKey: "Drive.bidirectional." + original.id.uuidString) }
        try original.store.save(scene)
        var canvasAllowsReload = true
        var reloadChecks = 0
        account.configureSync(id: original.id, title: original.name, library: library, save: { true }, mayReload: {
            reloadChecks += 1
            return canvasAllowsReload
        }) {
            try WebBoard.export(scene, visible: .zero)
        }

        let checkpointURL = root.appending(path: "Drive-" + library.workspace + "-" + original.id.uuidString + ".plist")
        func stored() throws -> CloudCheckpoint {
            try PropertyListDecoder().decode(CloudCheckpoint.self, from: Data(contentsOf: checkpointURL))
        }
        account.enableBackup(true)
        try await eventually {
            guard let checkpoint = try? stored() else { return false }
            return checkpoint.cursor != nil && checkpoint.pending.isEmpty && !account.syncing
        }
        var second = try stored()
        second.writer = UUID().uuidString.lowercased()
        let remote = try CloudArchive.delta(title: original.name, board: textBoard(["a": "web"]), checkpoint: &second)
        let incoming = try XCTUnwrap(remote.first)
        DriveSessionStub.update(incoming, offline: true)
        account.didSave()
        try await eventually { DriveSessionStub.reads > 0 && !account.syncing }
        // An unsaved edit was made while the request was offline.
        scene.blocks[0].text = "offline"
        account.editingSuspended = true
        account.accountPanelVisible = true
        DriveSessionStub.update(incoming, offline: false)
        try await eventually { account.backupMessage == String(localized: "有远端更改，结束编辑后合并") }
        let readsWhileBlocked = DriveSessionStub.reads
        let checksWhileBlocked = reloadChecks
        XCTAssertEqual(try stored().cursor, "initial")
        XCTAssertEqual(try original.store.load().blocks.first?.text, "old")
        canvasAllowsReload = false
        account.accountPanelVisible = false
        account.editingSuspended = false
        // Closing the last known blocker must re-check the native canvas. It
        // can later become ready without any CloudAccount property changing.
        try await eventually { reloadChecks > checksWhileBlocked }
        XCTAssertEqual(DriveSessionStub.reads, readsWhileBlocked)
        canvasAllowsReload = true
        try await eventually { DriveSessionStub.reads > readsWhileBlocked && !account.syncing }
        XCTAssertEqual(try stored().cursor, "initial")
        XCTAssertEqual(try original.store.load().blocks.first?.text, "old")
        XCTAssertTrue(try library.revisions().isEmpty)
        try original.store.save(scene)
        account.didSave()
        try await eventually { account.conflictingItems == 1 }
        XCTAssertEqual(try original.store.load().blocks.first?.text, "offline")
        account.resolve(preferRemote: true)
        try await eventually { (try? stored().cursor) == "incremental" }
        XCTAssertEqual(try original.store.load().blocks.first?.text, "web")
        XCTAssertEqual(Set(try library.revisions().map(\.reason)), ["cloud", "conflict"])
        let old = try XCTUnwrap(library.revisions().first { $0.reason == "conflict" })
        let restored = try library.restore(old)
        XCTAssertEqual(try restored.store.load().blocks.first?.text, "offline")
        XCTAssertEqual(library.current.id, original.id)
        let client = try await account.driveClient()
        account.configureSync(id: original.id, title: original.name, library: library, save: { true }) { Data() }
        try await account.logout()
        XCTAssertEqual(library.workspace, "")
        XCTAssertFalse(account.backupEnabled)
        do {
            _ = try await client.changesSince(try stored())
            XCTFail("A Drive grant cannot outlive a workspace switch")
        } catch CloudFailure.identity {}
    }
}

extension CloudTests {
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

extension CloudTests {
    @MainActor
    private func withDriveFixture(timeout: Duration = .seconds(10),
                                  test: @MainActor (CloudAccount, Library, URL) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let library = Library(root: root)
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.protocolClasses = [DriveSessionStub.self]
        let account = CloudAccount(configuration: config, stateDirectory: root, retryInterval: .milliseconds(20),
                                   controlTimeout: timeout)
        DriveSessionStub.update(nil, offline: false)
        defer {
            account.enableBackup(false)
            account.session.invalidateAndCancel()
            DriveSessionStub.update(nil, offline: false)
            try? FileManager.default.removeItem(at: root)
        }
        account.configureSync(id: library.current.id, title: "guest", library: library, save: { true }) { Data() }
        try await account.admin("fixture", "mock")
        let local = library.current
        defer { UserDefaults.standard.removeObject(forKey: "Drive.bidirectional." + local.id.uuidString) }
        let board = try textBoard(["example": "pending ink"])
        account.configureSync(id: local.id, title: local.name, library: library, save: { true }) { board }
        let file = root.appending(path: "Drive-" + library.workspace + "-" + local.id.uuidString + ".plist")
        try await test(account, library, file)
    }

    @MainActor
    func testUnsupportedSavedRecordingCannotBecomeDriveSyncedOnEmptyPoll() async throws {
        try await withDriveFixture { account, library, file in
            let local = library.current
            var scene = Board(blocks: [.init(id: "example", kind: .text, text: "baseline")])
            try local.store.save(scene)
            account.configureSync(id: local.id, title: local.name, library: library, save: { true },
                                  savedView: { CGRect.zero }) {
                try WebBoard.export(local.store.load(), visible: .zero)
            }
            account.enableBackup(true)
            let synced = String(localized: "已同步到 Drive")
            try await eventually { account.backupMessage == synced && !account.syncing }

            func checkpoint() throws -> CloudCheckpoint {
                try PropertyListDecoder().decode(CloudCheckpoint.self, from: Data(contentsOf: file))
            }
            let confirmed = try XCTUnwrap(checkpoint().exportedVersion)
            DriveSessionStub.update(nil, offline: false)
            let validAudio = Data([0, 0, 0, 24]) + Data("ftypM4A ".utf8) + Data(repeating: 5, count: 32)
            let clip = Recording.Clip(duration: 1, audio: validAudio)
            scene.blocks.append(.init(kind: .recording, recording: Recording(clips: [clip])))
            try local.store.save(scene)
            account.didSave()
            for reads in 1...3 {
                if reads > 1 { account.pollActiveBackup() }
                try await eventually {
                    DriveSessionStub.reads >= reads && !account.syncing &&
                        account.backupMessage.contains(WebBoardError.recording.localizedDescription)
                }
                XCTAssertNotEqual(account.backupMessage, synced)
                XCTAssertEqual(try checkpoint().exportedVersion, confirmed)
            }
            XCTAssertTrue(DriveSessionStub.transfers.methods.isEmpty)

            scene.blocks.removeLast()
            try local.store.save(scene)
            account.pollActiveBackup()
            try await eventually { account.backupMessage == synced }
            XCTAssertEqual(try checkpoint().exportedVersion, try BoardFileVersion(local))
        }
    }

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
    func testSilentDriveTokenAndUploadReleaseSettingsAndPermitRetry() async throws {
        try await withDriveFixture(timeout: .milliseconds(500)) { account, _, _ in
            for path in ["/write/api/drive-token", "/upload/drive/v3/files"] {
                DriveSessionStub.update(nil, offline: false, hold: path)
                let attempt = Task {
                    await account.perform {
                        let client = try await account.driveClient()
                        try await client.upload([Data("{}".utf8)])
                    }
                }
                try await eventually { DriveSessionStub.transfers.held == 1 && account.canCancel }
                XCTAssertTrue(account.working)
                XCTAssertFalse(account.progress.isEmpty)
                try await eventually { !account.working && DriveSessionStub.transfers.cancelled > 0 }
                await attempt.value
                XCTAssertFalse(account.canCancel)
                XCTAssertFalse(account.message.isEmpty)
                XCTAssertTrue(account.inAccountWorkspace)
            }
            DriveSessionStub.update(nil, offline: false)
            await account.perform {
                let client = try await account.driveClient()
                try await client.upload([Data("{}".utf8)])
            }
            XCTAssertFalse(account.working)
            XCTAssertTrue(account.message.isEmpty)
            XCTAssertEqual(DriveSessionStub.transfers.methods, ["uploadType=multipart&fields=id"])
        }
    }

    @MainActor
    func testCancelManualAndAutomaticTransfersPreservesDriveCheckpoint() async throws {
        try await withDriveFixture { account, _, file in
            DriveSessionStub.update(nil, offline: false, hold: "/upload/drive/v3/files")
            let attempt = Task {
                await account.perform {
                    let client = try await account.driveClient()
                    try await client.upload([Data("{}".utf8)])
                }
            }
            try await eventually { DriveSessionStub.transfers.held == 1 && account.canCancel }
            account.cancelOperation()
            try await eventually { !account.working && DriveSessionStub.transfers.cancelled > 0 }
            await attempt.value
            XCTAssertFalse(account.canCancel)
            XCTAssertFalse(account.message.isEmpty)

            func checkpoint() throws -> CloudCheckpoint {
                try PropertyListDecoder().decode(CloudCheckpoint.self, from: Data(contentsOf: file))
            }
            account.enableBackup(true)
            try await eventually { account.syncing && DriveSessionStub.transfers.held == 2 }
            let pending = try checkpoint()
            XCTAssertFalse(pending.pending.isEmpty)
            account.cancelSync()
            try await eventually { DriveSessionStub.transfers.cancelled >= 2 }
            XCTAssertTrue(account.backupEnabled && account.syncPaused)
            XCTAssertFalse(account.syncing)
            XCTAssertEqual(try checkpoint().pending, pending.pending)
            DriveSessionStub.update(nil, offline: false)
            account.retrySync()
            try await eventually { !account.syncing && (try? checkpoint().pending.isEmpty) == true }
            XCTAssertFalse(account.syncPaused)
            XCTAssertEqual(try checkpoint().board, pending.board)
            XCTAssertEqual(DriveSessionStub.transfers.methods, ["uploadType=multipart&fields=id"])
        }
    }

    @MainActor
    func testStaleDriveGrantDoesNotLeaveUserWaitingOrSendPayload() async throws {
        for status in [403, 401] {
            try await withDriveFixture { account, library, _ in
                DriveSessionStub.update(nil, offline: false, tokenStatus: status)
                await account.perform { _ = try await account.driveClient() }
                XCTAssertFalse(account.working || account.drive)
                XCTAssertFalse(account.message.isEmpty)
                XCTAssertEqual(library.workspace.isEmpty, status == 401)
                XCTAssertTrue(DriveSessionStub.transfers.methods.isEmpty)
            }
        }
    }

    @MainActor
    func testLargeUploadHonorsChunkAcknowledgements() async throws {
        try await withDriveFixture { account, _, _ in
            let client = try await account.driveClient()
            var pack = Data(repeating: 32, count: 4 * 1024 * 1024)
            pack.replaceSubrange(0..<36, with: UUID().uuidString.utf8)
            pack.append(Data("{}".utf8))
            var percentages = [Int]()
            try await client.upload([pack]) { percentages.append($0) }
            XCTAssertEqual(percentages, [24, 49, 74, 99])
            let requests = DriveSessionStub.transfers.methods
            XCTAssertEqual(requests.count, 6)
            XCTAssertEqual(requests.first, "uploadType=resumable&fields=id")
            XCTAssertEqual(requests.last, "bytes 4194304-4194305/4194306")

            DriveSessionStub.update(nil, offline: false, partial: true)
            do {
                try await client.upload([pack])
                XCTFail("A partial acknowledgement must never advance to another chunk.")
            } catch CloudFailure.transient {}
            XCTAssertEqual(DriveSessionStub.transfers.methods.count, 2)
            DriveSessionStub.update(nil, offline: false)
            try await client.upload([pack])
            let resumed = DriveSessionStub.transfers.methods
            XCTAssertEqual(resumed.first, "bytes */4194306")
            XCTAssertEqual(resumed.dropFirst().first, "bytes 1048576-2097151/4194306")
        }
    }
}

extension CloudTests {
    func testGoogleCallbackRegisteredBesideNativeScheme() throws {
        let client = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "GIDClientID") as? String)
        let callbacks = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]])
        let schemes = callbacks.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        XCTAssertTrue(schemes.contains(client.components(separatedBy: ".").reversed().joined(separator: ".")))
        XCTAssertTrue(schemes.contains("mileswrite"))
        XCTAssertNotEqual(NativeGoogle.appData, NativeGoogle.readOnly)
        let login = NativeGoogle(workspace: "local", session: 42)
        XCTAssertFalse(login.drive)
        XCTAssertFalse(login.notes)
    }
}

extension CloudTests {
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
}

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
}

extension CloudTests {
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

extension CloudTests {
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

    @MainActor
    func testTutorPermissionUsesWorkspaceReceiverAndActualScope() async throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let permissions = TutorPermissions(defaults: defaults)
        var prompts: [TutorDisclosure] = []
        var transmissions = 0
        func send(_ scope: String, _ receiver: String, _ categories: TutorDisclosure, allow: Bool = true) async throws {
            try await permissions.authorize(categories, scope: scope, receiver: receiver, label: receiver,
                                             validate: {}, prompt: { _, delta in prompts.append(delta); return allow })
            transmissions += 1
        }
        let endpoint = "https://fixture.example/v1"
        do { try await send("guest", endpoint, .question, allow: false); XCTFail("Denied payload was sent") }
        catch { XCTAssertEqual(transmissions, 0) }
        try await send("guest", endpoint, .question)
        try await send("guest", endpoint, .question)
        XCTAssertEqual(prompts, [.question, .question])
        try await send("guest", endpoint, [.question, .materials])
        XCTAssertEqual(prompts.last, .materials)
        XCTAssertFalse(permissions.permits(.question, scope: "other", receiver: endpoint))
        XCTAssertFalse(permissions.permits(.question, scope: "guest", receiver: "https://another.example"))
        permissions.revoke("guest")
        XCTAssertFalse(permissions.permits(.question, scope: "guest", receiver: endpoint))
        try await send("guest", endpoint, .question)
        XCTAssertEqual(prompts.count, 4)
        XCTAssertEqual(transmissions, 4)
    }

    @MainActor
    func testTutorDisclosureSeparatesNamingMaterialsAndRecording() {
        XCTAssertEqual(TutorDisclosure.content(["question":"abc"], naming: false), .question)
        XCTAssertEqual(TutorDisclosure.content(["context":"abc","pages":["sample"]], naming: true), [.naming, .materials])
        XCTAssertEqual(TutorDisclosure.content(["recordingSummary":true,"study":"fixture"], naming: false), .transcript)
        XCTAssertEqual(TutorDisclosure.content(["board":["items":[["kind":"pdf"]]]], naming: false), [.question, .materials])
        XCTAssertEqual(TutorDisclosure.content(["board":["items":[["kind":"recording"]]]], naming: false),
                       [.question, .materials, .transcript])
    }
}

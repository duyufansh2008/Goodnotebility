import XCTest
@testable import MilesWrite

@MainActor
final class JournalTests: XCTestCase {
    private func publicSnapshot(_ stamp: Int) throws -> [String: Any] {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "JournalReleases", withExtension: "json"))
        var root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        root["format"] = "miles-write-journal"
        root["version"] = 1
        root["publishedAt"] = stamp
        return root
    }

    func testVerifiedOfflineSnapshotAndDowngradeProtection() throws {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        var root = try publicSnapshot(1000)
        var rows = try XCTUnwrap(root["items"] as? [[String: Any]])
        rows[2]["english"] = "Verified offline title"
        root["items"] = rows
        let bytes = try JSONSerialization.data(withJSONObject: root)
        try bytes.write(to: file, options: .atomic)
        let cached = try JournalReleases.best(at: file)
        XCTAssertEqual(cached.items[2].english, "Verified offline title")
        let previous = try JournalReleases.validated(JSONSerialization.data(withJSONObject: publicSnapshot(900)))
        XCTAssertFalse(previous.succeeds(cached))
        XCTAssertFalse(cached.succeeds(cached))
        XCTAssertTrue(cached.succeeds(previous))
        try Data("bad".utf8).write(to: file)
        XCTAssertEqual(try JournalReleases.best(at: file).items, try JournalReleases.read().items)
    }

    func testPublicSnapshotRejectsUnexpectedRowsAndCoordinates() throws {
        let root = try publicSnapshot(1000)
        let rows = try XCTUnwrap(root["items"] as? [[String: Any]])
        let attacks: [[String: Any]] = [
            ["id": rows[0]["id"]!], ["tool": "document"], ["data": "https://example.com"],
            ["y": 56], ["x": -400], ["size": 96], ["color": "invalid"], ["english": " "],
            ["traditional": String(repeating: "a", count: 4097)]
        ]
        for change in attacks {
            var edited = rows
            edited[3].merge(change) { _, replacement in replacement }
            var payload = root
            payload["items"] = edited
            let bytes = try JSONSerialization.data(withJSONObject: payload)
            XCTAssertThrowsError(try JournalReleases.validated(bytes))
        }
        XCTAssertThrowsError(try JournalReleases.validated(Data(count: JournalReleases.byteLimit + 1)))
    }

    func testAutomaticCatalogDoesNotReseedSharedOrDeletedRows() throws {
        let source = try JournalReleases.read()
        var item = try XCTUnwrap(source.local.rows[source.newestRelease])
        item["text"] = "保留本机编辑"
        var draft = JournalContent()
        draft.rows[source.newestRelease] = item
        let preserved = source.replacingLocal(draft, shared: true)
        XCTAssertEqual(preserved.rows[source.newestRelease]?["text"] as? String, "保留本机编辑")
        let deletion: [[Any]] = [[source.newestRelease, NSNull(), 3]]
        let payload = try JSONSerialization.data(withJSONObject: ["rev": 3, "changes": deletion])
        let shared = try draft.applying(payload)
        let refreshed = source.replacingLocal(shared, shared: false)
        XCTAssertEqual(refreshed.revision, 3)
        XCTAssertEqual(refreshed.versions[source.newestRelease], 3)
        XCTAssertTrue(refreshed.rows.isEmpty)
        XCTAssertEqual(source.replacingLocal(JournalContent(), shared: false).rows.count, source.items.count)
    }

    func testReleaseSourceAndLanguageSelection() throws {
        let source = try JournalReleases.read()
        let entries = source.items
        XCTAssertGreaterThanOrEqual(entries.count, 164)
        XCTAssertEqual(Set(entries.map(\.id)).count, entries.count)
        XCTAssertEqual(entries.first?.text, "画布更新记录")
        XCTAssertEqual(entries[2].id, source.newestRelease)
        XCTAssertTrue(zip(entries, entries.dropFirst()).allSatisfy { $0.y < $1.y })
        let simplified = try source.local.board(translations: source.translations, language: .simplified)
        let english = try source.local.board(translations: source.translations, language: .english)
        let traditional = try source.local.board(translations: source.translations, language: .traditional)
        XCTAssertEqual(simplified.blocks.map(\.text), entries.map(\.text))
        XCTAssertEqual(english.blocks.map(\.text), entries.map(\.english))
        XCTAssertEqual(traditional.blocks.map(\.text), entries.map(\.traditional))
        XCTAssertEqual(simplified.blocks.map(\.frame.minY), entries.map(\.y))
        XCTAssertEqual(english.blocks.map(\.frame.width), entries.map(\.width))
    }

    func testSharedEditsStayLiteralAndRespectTombstones() throws {
        let source = try JournalReleases.read()
        let id = source.newestRelease
        var item = try XCTUnwrap(source.local.rows[id])
        item["text"] = "管理员修改后的原文"
        item["x"] = 99.5
        let patch: [[Any]] = [[id, item, 3]]
        let snapshot: [String: Any] = ["rev": 3, "changes": patch]
        let content = try JournalContent().applying(JSONSerialization.data(withJSONObject: snapshot))
        let scene = try content.board(translations: source.translations, language: .english)
        XCTAssertEqual(scene.blocks.first?.text, "管理员修改后的原文")
        XCTAssertEqual(scene.blocks.first?.frame.minX, 99.5)
        let deleted: [[Any]] = [[id, NSNull(), 4]]
        let delta: [String: Any] = ["rev": 4, "changes": deleted]
        let removed = try content.applying(JSONSerialization.data(withJSONObject: delta))
        XCTAssertTrue(removed.rows.isEmpty)
        let body = try JSONSerialization.jsonObject(with: removed.patch([id])) as? [String: Any]
        let first = try XCTUnwrap((body?["changes"] as? [[Any]])?.first)
        XCTAssertTrue(first[1] is NSNull)
        XCTAssertEqual(first[2] as? Int, 4)
        XCTAssertThrowsError(try removed.applying(JSONSerialization.data(withJSONObject: snapshot)))
    }

    func testSharedResponseRejectsDuplicateAndInvalidIDs() throws {
        let duplicate: [[Any]] = [["abc", NSNull(), 2], ["abc", NSNull(), 2]]
        let mismatched: [[Any]] = [["abc", ["tool": "text", "id": "different"], 1]]
        for batch in [duplicate, mismatched] {
            let payload: [String: Any] = ["rev": 2, "changes": batch]
            XCTAssertThrowsError(try JournalContent().applying(JSONSerialization.data(withJSONObject: payload)))
        }
    }

    func testOfflineJournalHasNoWriteOrUndoPermissions() throws {
        let journal = JournalModel()
        XCTAssertFalse(journal.writable)
        let first = try XCTUnwrap(journal.board.blocks.first)
        journal.editText(at: first.frame.origin)
        XCTAssertNil(journal.editing)
        var modified = first
        modified.text = "不应生效"
        journal.put(modified)
        journal.undo()
        journal.redo()
        XCTAssertFalse(journal.canUndo)
        XCTAssertFalse(journal.canRedo)
        XCTAssertEqual(first.text, journal.board.blocks.first?.text)
    }
}

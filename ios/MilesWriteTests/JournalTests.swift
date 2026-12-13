import XCTest
@testable import MilesWrite

@MainActor
final class JournalTests: XCTestCase {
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

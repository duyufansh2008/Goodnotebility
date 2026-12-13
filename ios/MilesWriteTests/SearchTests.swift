import PencilKit
import XCTest
@testable import MilesWrite

final class SearchTests: XCTestCase {
    func testFoldAndLongMixedText() {
        let query = BoardSearchIndex.fold("ABC测试")
        let body = String(repeating: "x", count: 1021) + "Ａｂｃ 測\n試"
        XCTAssertEqual(query, BoardSearchIndex.fold("ＡＢＣ測 試"))
        let snippet = BoardSearchIndex.excerpt(body, matching: query)
        XCTAssertTrue(snippet?.contains("Ａｂｃ") == true)
        XCTAssertNil(BoardSearchIndex.excerpt(body, matching: "none"))
    }

    func testBlockAndBookLocations() throws {
        let book = BoardBlock(kind: .epub, frame: CGRect(x: 100, y: 120, width: 300, height: 200),
                              text: "one\u{c}two", notes: [1: "memo"])
        let sheet = BoardBlock(kind: .sheet, rows: [["item", "price"], ["rice", "12"]])
        let entries = try BoardSearchIndex.entries(Board(blocks: [book, sheet]))
        let chapter = try XCTUnwrap(entries.first { $0.text == "two" })
        XCTAssertEqual(chapter.point, CGPoint(x: 250, y: 220))
        XCTAssertEqual(chapter.block, book.id)
        XCTAssertEqual(chapter.page, 1)
        XCTAssertEqual(entries.first { $0.text == "memo" }?.page, 1)
        XCTAssertEqual(entries.first { $0.text.contains("rice") }?.block, sheet.id)
    }

    func testNoVisionForBlankBoardAndNoArchivedResults() async throws {
        let archived = Notebook(id: UUID(), name: "hidden", filename: UUID().uuidString, archived: true)
        let matches = try await BoardSearchIndex.shared.search(archived, query: "hidden", recognize: false, limit: 5)
        XCTAssertTrue(matches.isEmpty)
        XCTAssertTrue(BoardSearchIndex.inkTiles(PKDrawing()).isEmpty)
    }

    func testCacheReplacedOnAtomicSave() async throws {
        let id = UUID()
        let book = Notebook(id: id, name: "board", filename: id.uuidString + ".mwpk")
        defer { try? FileManager.default.removeItem(at: book.store.url) }
        try book.store.save(Board(blocks: [BoardBlock(kind: .text, text: "before")]))
        let worker = BoardSearchIndex()
        let before = try await worker.search(book, query: "before", recognize: false, limit: 5)
        XCTAssertEqual(before.count, 1)
        try book.store.save(Board(blocks: [BoardBlock(kind: .text, text: "after")]))
        let after = try await worker.search(book, query: "after", recognize: false, limit: 5)
        XCTAssertEqual(after.count, 1)
        let removed = try await worker.search(book, query: "before", recognize: false, limit: 5)
        XCTAssertTrue(removed.isEmpty)
    }
}

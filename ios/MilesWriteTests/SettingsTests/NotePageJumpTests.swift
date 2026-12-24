import XCTest
@testable import MilesWrite

extension SettingsTests {
    func testPageNumberJumpUsesOneBasedDecimalDigitsWithoutClampingOrStrippingCharacters() {
        let store = BoardStore(url: FileManager.default.temporaryDirectory.appending(path: "notes.mwpk"), bookID: UUID())
        let pages = NotePages(sheets: (0..<132).map { _ in .init() })
        let jump = NotePageJump(store: store, pages: pages)
        XCTAssertEqual(jump.resolve("1", store: store, pages: pages), .page(0))
        XCTAssertEqual(jump.resolve(" ００１２ ", store: store, pages: pages), .page(11))
        XCTAssertEqual(jump.resolve("١٣٢", store: store, pages: pages), .page(131))
        XCTAssertEqual(jump.resolve("133", store: store, pages: pages), .page(132)) // reserve
        for raw in ["", " ", "0", "-1", "+1", "134", "1 2", "1\n2", "1.2", "1e2", "3/4", "2页", "⑦",
                    "1️⃣", String(repeating: "9", count: 1_000)] {
            XCTAssertEqual(jump.resolve(raw, store: store, pages: pages), .invalidNumber, raw)
        }
        XCTAssertEqual(pages.sheets.count, 132)
    }

    func testPageNumberJumpRejectsReplacedNotebooksAndReorderedOrDeletedSheets() {
        let root = FileManager.default.temporaryDirectory
        let store = BoardStore(url: root.appending(path: "notes.mwpk"), bookID: UUID())
        let pages = NotePages(sheets: [.init(), .init(), .init()])
        let jump = NotePageJump(store: store, pages: pages)
        let otherID = BoardStore(url: store.url, bookID: UUID())
        let otherSpace = BoardStore(url: root.appending(path: "other/notes.mwpk"), bookID: store.bookID)
        XCTAssertEqual(jump.resolve("2", store: otherID, pages: pages), .stale)
        XCTAssertEqual(jump.resolve("2", store: otherSpace, pages: pages), .stale)
        XCTAssertEqual(jump.resolve("2", store: store, pages: nil), .stale)
        var changed = pages
        changed.sheets[1].pattern = .grid
        XCTAssertEqual(jump.resolve("2", store: store, pages: changed), .page(1))
        changed.sheets.swapAt(0, 1)
        XCTAssertEqual(jump.resolve("2", store: store, pages: changed), .stale)
        XCTAssertEqual(jump.resolve("4", store: store, pages: changed), .stale)
        changed.sheets.removeFirst()
        XCTAssertEqual(jump.resolve("2", store: store, pages: changed), .stale)
        changed.sheets.insert(.init(), at: 0)
        XCTAssertEqual(jump.resolve("2", store: store, pages: changed), .stale)
    }

    func testJumpToReserveBecomingRealAtLimitRequiresFreshPageNumber() {
        let store = BoardStore(url: FileManager.default.temporaryDirectory.appending(path: "notes.mwpk"))
        var pages = NotePages(sheets: (1..<NotePages.limit).map { _ in .init() })
        let reserve = NotePageJump(store: store, pages: pages)
        XCTAssertEqual(pages.count, 10_000)
        XCTAssertEqual(reserve.resolve("10000", store: store, pages: pages), .page(9_999))
        pages.sheets.append(.init())
        XCTAssertEqual(pages.count, 10_000)
        XCTAssertEqual(reserve.resolve("10000", store: store, pages: pages), .stale)
        let updated = NotePageJump(store: store, pages: pages)
        XCTAssertEqual(updated.resolve("10000", store: store, pages: pages), .page(9_999))
        XCTAssertEqual(updated.resolve("10001", store: store, pages: pages), .invalidNumber)
    }
}

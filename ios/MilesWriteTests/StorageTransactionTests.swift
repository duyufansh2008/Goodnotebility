import XCTest
@testable import MilesWrite

final class StorageTransactionTests: XCTestCase {
    @MainActor
    func testInvalidRemoteCheckpointDoesNotCreateHistoryOrRenameTheNotebook() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(root: root)
        try library.activate(subject: "sync-validation")
        let book = library.current
        let before = try book.store.saveRevision(Board(zoom: 2)).files
        let original = try Data(contentsOf: book.store.url)
        let canvas = library.canvasID

        // This is encodable as a plist but cannot pass the portable decoder.
        XCTAssertThrowsError(try library.installSync(Board(zoom: 0), title: "Invalid",
                                                     expected: book, reason: "merge", replacing: before))
        XCTAssertEqual(library.canvasID, canvas)
        XCTAssertEqual(library.current, book)
        XCTAssertEqual(try Library.index(at: book.directory), [book])
        XCTAssertTrue(try library.revisions().isEmpty)
        XCTAssertEqual(try book.store.journalFiles(), before)
        XCTAssertEqual(try Data(contentsOf: book.store.url), original)
    }

    #if DEBUG
    @MainActor
    func testConcurrentCheckpointDuringSyncIndexCommitRestoresNameAndPreservesNewerBytes() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(root: root)
        try library.activate(subject: "sync-index-race")
        let book = library.current
        let before = try book.store.saveRevision(Board(zoom: 2)).files
        let canvas = library.canvasID
        var winner: BoardStore.JournalFiles?
        var proposals: [String] = []
        library.beforeIndexWrite = { books in
            let name = try XCTUnwrap(books.first).name
            proposals.append(name)
            if name == "Remote" {
                winner = try book.store.saveRevision(Board(zoom: 3), expected: before).files
            }
        }
        defer { library.beforeIndexWrite = nil }

        XCTAssertThrowsError(try library.installSync(Board(zoom: 4), title: "Remote",
                                                     expected: book, reason: "merge", replacing: before)) {
            XCTAssertTrue($0 is BoardStore.SaveConflict)
        }
        XCTAssertEqual(proposals, ["Remote", book.name])
        XCTAssertEqual(library.canvasID, canvas)
        XCTAssertEqual(library.current, book)
        XCTAssertEqual(try Library.index(at: book.directory), [book])
        XCTAssertEqual(try book.store.journalFiles(), try XCTUnwrap(winner))
        XCTAssertEqual(try book.store.load().zoom, 3)
        let previous = try XCTUnwrap(library.revisions().first)
        XCTAssertEqual(previous.reason, "merge")
        let restored = try library.restore(previous)
        XCTAssertNotEqual(restored.id, book.id)
        XCTAssertEqual(try restored.store.load().zoom, 2)
        XCTAssertEqual(try book.store.load().zoom, 3)
    }
    #endif
}

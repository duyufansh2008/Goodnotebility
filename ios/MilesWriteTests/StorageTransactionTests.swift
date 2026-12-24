import Combine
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

    @MainActor
    func testSyncConflictAndFullDiskDuringRollbackRestoreExactShelfWithoutPublishingRemoteTitle() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(root: root)
        try library.activate(subject: "sync-no-space")
        let book = library.current
        let canvas = library.canvasID
        let before = try book.store.saveRevision(Board(zoom: 2)).files
        let index = book.directory.appending(path: "Library.json")
        // Preserve unknown metadata byte-for-byte during a failed install.
        var rows = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: index)) as? [[String: Any]])
        rows[0]["futureMetadata"] = "keep this"
        let original = try JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted])
        try original.write(to: index, options: .atomic)
        let version = try BoardFileVersion.File(index)
        var observations = [String]()
        let shelf = library.$books.dropFirst().sink { observations.append($0[0].name) }
        let current = library.$current.dropFirst().sink { observations.append($0.name) }
        defer { shelf.cancel(); current.cancel(); library.beforeIndexWrite = nil }

        var winner: BoardStore.JournalFiles?
        var attemptedRollback = false
        library.beforeIndexWrite = { next in
            if next.first?.name == "Proposed" {
                winner = try book.store.saveRevision(Board(zoom: 3), expected: before).files
            } else {
                attemptedRollback = true
                throw CocoaError(.fileWriteOutOfSpace)
            }
        }
        XCTAssertThrowsError(try library.installSync(Board(zoom: 4), title: "Proposed",
                                                     expected: book, reason: "merge", replacing: before)) {
            XCTAssertTrue($0 is BoardStore.SaveConflict)
        }
        XCTAssertTrue(attemptedRollback)
        XCTAssertTrue(observations.isEmpty)
        XCTAssertEqual(library.canvasID, canvas)
        XCTAssertEqual(library.current, book)
        XCTAssertEqual(try Data(contentsOf: index), original)
        XCTAssertEqual(try BoardFileVersion.File(index), version)
        let reopened = Library(root: root)
        try reopened.activate(subject: "sync-no-space")
        XCTAssertEqual(reopened.current, book)
        XCTAssertEqual(try reopened.current.store.journalFiles(), try XCTUnwrap(winner))
        XCTAssertEqual(try reopened.current.store.load().zoom, 3)
        try reopened.installSync(Board(zoom: 4), title: "Retried", expected: book,
                                 reason: "merge", replacing: try XCTUnwrap(winner))
        XCTAssertEqual(reopened.current.name, "Retried")
        XCTAssertEqual(try Library.index(at: book.directory).first, reopened.current)
        XCTAssertEqual(try reopened.current.store.load().zoom, 4)
        XCTAssertEqual(try reopened.current.store.loadPrevious().zoom, 3)
    }

    @MainActor
    func testFailedBackgroundSyncDoesNotRestoreOverAnotherShelfWriter() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(root: root)
        try library.activate(subject: "sync-index-replaced")
        let current = library.current
        let canvas = library.canvasID
        let other = try library.appendRemote(Board(zoom: 2), title: "Other")
        let before = try other.store.journalFiles()
        let index = other.directory.appending(path: "Library.json")
        var external = library.books
        external[1].name = "Independent title"
        let bytes = try JSONEncoder().encode(external)
        library.beforeIndexWrite = { next in
            if next.last?.name == "Proposed" {
                _ = try other.store.saveRevision(Board(zoom: 3), expected: before)
            } else {
                try bytes.write(to: index, options: .atomic)
            }
        }
        defer { library.beforeIndexWrite = nil }
        XCTAssertThrowsError(try library.installSync(Board(zoom: 4), title: "Proposed", expected: other,
                                                     reason: "merge", active: false, replacing: before)) {
            XCTAssertTrue($0 is BoardStore.SaveConflict)
        }
        XCTAssertEqual(library.canvasID, canvas)
        XCTAssertEqual(library.current, current)
        XCTAssertEqual(try Data(contentsOf: index), bytes)
        let reopened = Library(root: root)
        try reopened.activate(subject: "sync-index-replaced")
        XCTAssertEqual(reopened.books, external)
        XCTAssertEqual(reopened.current, current)
        XCTAssertEqual(try other.store.load().zoom, 3)
    }
    #endif
}

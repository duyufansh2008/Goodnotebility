import Combine
import Darwin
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
    @MainActor
    private func checkSyncStaging(large: Bool, failAfterExchange: Bool) throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? fm.removeItem(at: root) }
        let library = Library(root: root)
        try library.activate(subject: "sync-title-staging")
        let book = library.current
        let original = try book.store.saveRevision(Board(zoom: 2)).files
        let index = book.directory.appending(path: "Library.json")
        let version = try BoardFileVersion.File(index)
        let bytes = try Data(contentsOf: index)
        let canvas = library.canvasID
        let text = String(repeating: "x", count: large ? 6400 : 12)
        let blocks = (0..<(large ? 192 : 1)).map { BoardBlock(kind: .text, text: String($0) + text) }
        let scene = Board(zoom: 3, blocks: blocks)
        var staged: URL?
        var proposals: [String] = []
        library.beforeIndexWrite = { rows in proposals.append(try XCTUnwrap(rows.first).name) }
        library.beforeSyncTitleSwap = { file in
            staged = file
            let payload = try Data(contentsOf: file)
            XCTAssertEqual(payload.count >= 1_048_576, large)
            XCTAssertEqual(try BoardStore.readBackup(payload).blocks, blocks)
            XCTAssertEqual(try BoardFileVersion.File(index), version)
            XCTAssertEqual(try Library.index(at: book.directory), [book])
            if failAfterExchange {
                // The final same-volume rename will fail after the shelf swap.
                try fm.removeItem(at: file)
            } else {
                throw CocoaError(.fileWriteOutOfSpace)
            }
        }
        defer { library.beforeIndexWrite = nil; library.beforeSyncTitleSwap = nil }
        XCTAssertThrowsError(try library.installSync(scene, title: "Remote", expected: book,
                                                     reason: "merge", replacing: original)) { error in
            if failAfterExchange {
                XCTAssertEqual((error as NSError).domain, NSPOSIXErrorDomain)
                XCTAssertEqual((error as NSError).code, Int(ENOENT))
            } else {
                XCTAssertEqual((error as? CocoaError)?.code, .fileWriteOutOfSpace)
            }
        }
        let temporary = try XCTUnwrap(staged)
        XCTAssertFalse(fm.fileExists(atPath: temporary.deletingLastPathComponent().path))
        XCTAssertEqual(proposals, failAfterExchange ? ["Remote", book.name] : ["Remote"])
        XCTAssertEqual(try BoardFileVersion.File(index), version)
        XCTAssertEqual(try Data(contentsOf: index), bytes)
        XCTAssertEqual(try book.store.journalFiles(), original)
        XCTAssertEqual(library.current, book)
        XCTAssertEqual(library.canvasID, canvas)
        let reopened = Library(root: root)
        try reopened.activate(subject: "sync-title-staging")
        XCTAssertEqual(reopened.current, book)
        XCTAssertEqual(try reopened.current.store.load().zoom, 2)

        try reopened.installSync(scene, title: "Retried", expected: book, reason: "merge", replacing: original)
        XCTAssertEqual(try Library.index(at: book.directory).first?.name, "Retried")
        XCTAssertEqual(try reopened.current.store.load().blocks, blocks)
        XCTAssertEqual(try reopened.current.store.loadPrevious().zoom, 2)
    }

    @MainActor
    func testSyncStagesBothSmallAndLargeBodiesBeforeExchangingTheIndex() throws {
        try checkSyncStaging(large: false, failAfterExchange: false)
        try checkSyncStaging(large: true, failAfterExchange: false)
    }

    @MainActor
    func testSyncRestoresTheIndexIfTheStagedBodyCannotBePublished() throws {
        try checkSyncStaging(large: false, failAfterExchange: true)
        try checkSyncStaging(large: true, failAfterExchange: true)
    }

    #endif
}

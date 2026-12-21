import XCTest
import PencilKit
import UIKit
import SQLite3
@testable import MilesWrite

// Experimental NotebookChunkLab, independent of production history recovery.
extension BoardTests {
    func testChunkLabRetainsUnchangedInkAndLeavesBaseAndJournalUntouched() async throws {
        let root = store.url.deletingLastPathComponent()
        let id = UUID()
        let book = Notebook(id: id, name: "Trial", filename: id.uuidString + ".mwpk", directory: root)
        let cache = root.appending(path: "isolated-cache")
        let mark = try XCTUnwrap(sample().strokes.first)
        let base = try book.store.save(Board(drawing: PKDrawing(strokes: Array(repeating: mark, count: 128))),
                                       sharePDF: false)
        try book.store.saveSuffix([mark], zoom: 2, center: .zero, base: base)
        let checkpoint = try Data(contentsOf: book.store.url)
        let journalURL = book.store.url.appendingPathExtension("ink")
        let journal = try Data(contentsOf: journalURL)
        let first = try await NotebookChunkLab().capture(book: book, scope: "", root: cache)
        XCTAssertEqual(first.inkChunks, 3)
        let again = try await NotebookChunkLab().capture(book: book, scope: "", root: cache)
        XCTAssertGreaterThanOrEqual(again.reused, 3)
        XCTAssertEqual(try Data(contentsOf: book.store.url), checkpoint)
        XCTAssertEqual(try Data(contentsOf: journalURL), journal)
        XCTAssertEqual(try book.store.load().drawing.strokes.count, 129)
    }

    func testRevisionHistoryReopensSharesInkPrunesAndReturnsTheRequestedVersion() async throws {
        let root = store.url.deletingLastPathComponent()
        let id = UUID()
        let book = Notebook(id: id, name: "Synthetic", filename: id.uuidString + ".mwpk", directory: root)
        let cache = root.appending(path: "synthetic-history")
        let ink = try XCTUnwrap(sample().strokes.first)
        var captures: [NotebookChunkLab.Summary] = []
        for index in 1...4 {
            let board = Board(drawing: PKDrawing(strokes: Array(repeating: ink, count: 64 + index)), zoom: CGFloat(index))
            try book.store.save(board, sharePDF: false)
            let item = try await NotebookChunkLab().capture(book: book, scope: "", root: cache)
            captures.append(item)
            XCTAssertEqual(item.retained, min(index, 3))
            if index > 1 { XCTAssertGreaterThanOrEqual(item.reused, 1) }
        }
        let unchanged = try await NotebookChunkLab().capture(book: book, scope: "", root: cache)
        XCTAssertEqual(unchanged.written, 0)
        XCTAssertEqual(unchanged.revision, captures[3].revision)
        let versions = try await NotebookChunkLab().revisions(book: book, scope: "", root: cache)
        XCTAssertEqual(versions, captures.suffix(3).reversed().map(\.revision))
        for index in 1...3 {
            let data = try await NotebookChunkLab().portableRevision(captures[index].revision, book: book, scope: "", root: cache)
            let result = try BoardStore.readBackup(data)
            XCTAssertEqual(result.drawing.strokes.count, 65 + index)
            XCTAssertEqual(result.zoom, CGFloat(index + 1))
        }
        do {
            _ = try await NotebookChunkLab().portableRevision(captures[0].revision, book: book, scope: "", root: cache)
            XCTFail("A pruned revision must not return the newest notebook")
        } catch NotebookChunkLab.Failure.invalid {}
        XCTAssertEqual(try book.store.load().drawing.strokes.count, 68)
    }

    func testAttachmentLivesUntilLastRetainedManifestDropsIt() async throws {
        let root = store.url.deletingLastPathComponent()
        let id = UUID()
        let book = Notebook(id: id, name: "Resource GC", filename: id.uuidString + ".mwpk", directory: root)
        let cache = root.appending(path: "synthetic-resources")
        let bytes = Data([0x6d, 0x77, 0x70, 0x6b, 0xa2])
        let image = BoardBlock(kind: .image, data: bytes, thumbnail: bytes)
        var first: NotebookChunkLab.Revision?
        for index in 1...4 {
            let blocks = index == 1 ? [image] : []
            try book.store.save(Board(zoom: CGFloat(index), blocks: blocks), sharePDF: false)
            let item = try await NotebookChunkLab().capture(book: book, scope: "", root: cache)
            if index == 1 { first = item.revision }
            let parent = cache.appending(path: "MWRevisionShadow-v2")
            let dir = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil).first)
            // Exact payload, counted in the immutable store (not occurrence count in a manifest).
            func copies() throws -> Int {
                var db: OpaquePointer?
                var query: OpaquePointer?
                defer { if let query { sqlite3_finalize(query) }; if let db { sqlite3_close(db) } }
                guard sqlite3_open_v2(dir.appending(path: "chunks.sqlite").path, &db,
                                      SQLITE_OPEN_READONLY | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK,
                      sqlite3_prepare_v2(db, "SELECT count(*) FROM chunk WHERE payload=X'6d77706ba2'", -1, &query, nil) == SQLITE_OK,
                      sqlite3_step(query) == SQLITE_ROW else { throw CocoaError(.fileReadCorruptFile) }
                return Int(sqlite3_column_int(query, 0))
            }
            XCTAssertEqual(try copies(), index < 4 ? 1 : 0)
            if index == 3 {
                let receipt = try XCTUnwrap(first)
                let data = try await NotebookChunkLab().portableRevision(receipt, book: book, scope: "", root: cache)
                XCTAssertEqual(try BoardStore.readBackup(data).blocks, [image])
            }
        }
    }

    func testFailedRevisionCollectionRollsBackPruneAndNeverTouchesSource() async throws {
        let root = store.url.deletingLastPathComponent()
        let id = UUID()
        let book = Notebook(id: id, name: "Fault injection", filename: id.uuidString + ".mwpk", directory: root)
        let cache = root.appending(path: "synthetic-failure")
        var saved: [NotebookChunkLab.Revision] = []
        for zoom in 1...3 {
            try book.store.save(Board(zoom: CGFloat(zoom)), sharePDF: false)
            let sample = try await NotebookChunkLab().capture(book: book, scope: "", root: cache)
            saved.append(sample.revision)
        }
        // Inject a synthetic failure *after* pruning the oldest revision, not
        // at admission. The candidate, its blobs and the prune must roll back.
        let parent = cache.appending(path: "MWRevisionShadow-v2")
        let dir = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil).first)
        let url = dir.appending(path: "chunks.sqlite")
        func interruptGC() throws {
            var db: OpaquePointer?
            defer { if let db { sqlite3_close(db) } }
            guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK,
                  sqlite3_exec(db, "CREATE TRIGGER synthetic BEFORE DELETE ON chunk BEGIN SELECT RAISE(ABORT,'synthetic'); END",
                               nil, nil, nil) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
        }
        try interruptGC()
        try book.store.save(Board(zoom: 4), sharePDF: false)
        let canonical = try Data(contentsOf: book.store.url)
        do {
            _ = try await NotebookChunkLab().capture(book: book, scope: "", root: cache)
            XCTFail("Expected staged GC to fail")
        } catch NotebookChunkLab.Failure.database {}
        let retained = try await NotebookChunkLab().revisions(book: book, scope: "", root: cache)
        XCTAssertEqual(retained, Array(saved.reversed()))
        let oldest = try await NotebookChunkLab().portableRevision(saved[0], book: book, scope: "", root: cache)
        XCTAssertEqual(try BoardStore.readBackup(oldest).zoom, 1)
        XCTAssertEqual(try Data(contentsOf: book.store.url), canonical)
    }

    func testChunkLabRejectsWrongWorkspaceAndPrivateExternalAudio() async throws {
        let root = store.url.deletingLastPathComponent()
        let id = UUID()
        let book = Notebook(id: id, name: "Trial", filename: id.uuidString + ".mwpk", directory: root)
        let cache = root.appending(path: "isolated-cache")
        let bytes = Data([0, 0, 0, 24]) + Data("ftypM4A ".utf8) + Data(repeating: 77, count: 4096)
        let clip = Recording.Clip(duration: 1, audio: bytes)
        try book.store.save(Board(blocks: [.init(kind: .recording, recording: Recording(clips: [clip]))]), sharePDF: false)
        let original = try Data(contentsOf: book.store.url)
        for key in ["", String(repeating: "a", count: 64)] {
            do {
                _ = try await NotebookChunkLab().capture(book: book, scope: key, root: cache)
                XCTFail("External clips and mismatched workspace IDs must not be mirrored")
            } catch { /* expected: fail before opening the database */ }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.path))
        XCTAssertEqual(try Data(contentsOf: book.store.url), original)
        XCTAssertEqual(try book.store.load().blocks.first?.recording?.clips.first?.audio, bytes)
    }
}

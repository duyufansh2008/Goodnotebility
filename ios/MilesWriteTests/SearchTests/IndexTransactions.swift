import PencilKit
import XCTest
@testable import MilesWrite

extension SearchTests {
    func testNotebookDirtyRegionsUseSheetIdentityAndRefuseMixedEdits() throws {
        var pages = NotePages()
        pages.sheets.append(.init())
        let old = pages.frame(0).insetBy(dx: 10, dy: 10)
        let new = pages.frame(1).insetBy(dx: 10, dy: 10)
        let r = try XCTUnwrap(NotebookChangeSet.Region.make([old, new], pages: pages, objects: ["moved"]))
        XCTAssertEqual(r.sheetIDs, Set(pages.sheets.map(\.id)))
        XCTAssertEqual(r.objectIDs, ["moved"])
        XCTAssertEqual(r.bounds, old.union(new))
        XCTAssertNil(NotebookChangeSet.Region.make([pages.frame(2)], pages: pages))
        XCTAssertNil(NotebookChangeSet.Region.make([.infinite], pages: pages))
        XCTAssertEqual(NotebookChangeSet.Scope.textObjects(r).adding(.appendedInk(r)), .all)
    }

    func testDurableTextChangesPreserveSiblingsAndReconcileWhenAFileIsReplaced() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let book = Notebook(id: UUID(), name: "Board", filename: "test.mwpk", directory: folder)
        let worker = BoardSearchIndex(), session = UUID()
        var first = BoardBlock(kind: .text, text: "oldfirst")
        let kept = BoardBlock(kind: .text, text: "persistentsibling")
        let removed = BoardBlock(kind: .text, text: "removedsibling")
        var checkpoint = try book.store.save(Board(blocks: [first, kept, removed]))
        var files = try book.store.journalFiles()
        _ = try await worker.update(book, ink: false)
        func write(_ blocks: [BoardBlock], dirty: [BoardBlock], seq: Int) throws -> NotebookChangeSet {
            let old = files, prior = checkpoint
            checkpoint = try book.store.save(Board(blocks: blocks), expected: files)
            files = try book.store.journalFiles()
            let region = try XCTUnwrap(NotebookChangeSet.Region.make(dirty.map(\.frame), pages: nil,
                                                                     objects: Set(dirty.map(\.id))))
            return NotebookChangeSet(notebookID: book.id, url: book.store.url, session: session, sequence: seq,
                previousCheckpoint: prior, contentRevision: seq,
                commit: .init(before: old, after: files, checkpoint: checkpoint, scope: .textObjects(region), center: .zero))
        }
        first.text = "newfirst"
        let a = try write([first, kept, removed], dirty: [first], seq: 1)
        let b = try write([first, kept], dirty: [removed], seq: 2)
        XCTAssertNotNil(NotebookChangeSet.coverage([a, b], book: book, from: a.commit.before, through: files))
        XCTAssertNil(NotebookChangeSet.coverage([b], book: book, from: a.commit.before, through: files))
        let other = Notebook(id: book.id, name: book.name, filename: book.filename, directory: folder.appending(path: "other"))
        XCTAssertNil(NotebookChangeSet.coverage([a, b], book: other, from: a.commit.before, through: files))
        _ = try await worker.update(book, ink: false, changes: [a, b])
        func cachedIDs(_ word: String) async throws -> [String] {
            try await worker.search(book, query: word, recognize: false, limit: 5, cachedOnly: true).compactMap(\.block)
        }
        let edited = try await cachedIDs("newfirst"), sibling = try await cachedIDs("persistentsibling")
        let gone = try await cachedIDs("removedsibling"), old = try await cachedIDs("oldfirst")
        XCTAssertEqual(edited, [first.id]); XCTAssertEqual(sibling, [kept.id])
        XCTAssertTrue(gone.isEmpty); XCTAssertTrue(old.isEmpty)
        let replacement = BoardBlock(kind: .text, text: "externalreplacement")
        _ = try book.store.save(Board(blocks: [replacement]))
        _ = try await worker.update(book, ink: false, changes: [a, b])
        let external = try await cachedIDs("externalreplacement"), stale = try await cachedIDs("persistentsibling")
        XCTAssertEqual(external, [replacement.id]); XCTAssertTrue(stale.isEmpty)
    }

    func testConsumersProveTheirOwnProjectionAgainstTheActualFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let book = Notebook(id: UUID(), name: "A", filename: "A.mwpk", directory: folder)
        let store = book.store, session = UUID(), ledger = NotebookChangeSet.Ledger()
        let checkpoint = try store.save(Board())
        let first = try store.journalFiles()
        try store.saveSuffix([], zoom: 1, center: .zero, base: checkpoint, expected: first)
        let second = try store.journalFiles()
        let region = try XCTUnwrap(NotebookChangeSet.Region.make(
            [CGRect(x: 300, y: 300, width: 12, height: 14)], pages: nil))
        let cover = CGRect(x: 0, y: 0, width: 100, height: 80)
        let event = NotebookChangeSet(notebookID: book.id, url: store.url, session: session, sequence: 1,
            previousCheckpoint: checkpoint, contentRevision: 1,
            commit: .init(before: first, after: second, checkpoint: checkpoint, scope: .viewport, center: .zero))
        ledger.publish([event], at: store.url)
        XCTAssertTrue(ledger.unchanged(.pagedCover(cover), book: book, from: first, through: second))
        XCTAssertTrue(ledger.unchanged(.strokeAndObjectCounts, book: book, from: first, through: second))
        XCTAssertEqual(NotebookChangeSet.coverage([event], book: book, from: first, through: second)?.center, .zero)
        XCTAssertTrue(ledger.unchanged(.driveRecords, book: book, from: first, through: second))
        XCTAssertFalse(NotebookChangeSet.preserves(.driveRecords, across: .appendedInk(region)))
        XCTAssertTrue(NotebookChangeSet.preserves(.pagedCover(cover), across: .appendedInk(region)))
        XCTAssertFalse(NotebookChangeSet.preserves(.pagedCover(region.bounds), across: .appendedInk(region)))
        XCTAssertFalse(NotebookChangeSet.preserves(.strokeAndObjectCounts, across: .appendedInk(region)))
        XCTAssertFalse(NotebookChangeSet.preserves(.recordingPresence, across: .all))
        XCTAssertTrue(ledger.unchanged(.recordingPresence, book: book, from: first, through: second))
        _ = try store.save(Board(), expected: second)
        let replacement = try store.journalFiles()
        XCTAssertFalse(ledger.unchanged(.pagedCover(cover), book: book, from: first, through: replacement))
        ledger.reset()
        XCTAssertFalse(ledger.unchanged(.recordingPresence, book: book, from: first, through: second))
    }

    func testUnchangedBodyCanAdvanceOnlyTheIndexedVersion() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try SearchStore(folder: folder)
        let row = BoardSearchIndex.Entry(text: "unchanged", label: "text", point: .zero)
        try store.commit("local", revision: "one", center: .zero, keep: [], changes: ["part": [row]])
        let moved = CGPoint(x: 12, y: 78)
        XCTAssertFalse(try store.advanceProjection("local", from: "wrong", to: "two", center: moved))
        XCTAssertTrue(try store.advanceProjection("local", from: "one", to: "two", center: moved))
        XCTAssertEqual(try store.center("local", revision: "two"), moved)
        XCTAssertEqual(try store.payload("local", fingerprint: "part"), [row])
        XCTAssertThrowsError(try store.commit("local", revision: "stale", center: .zero, keep: [],
                                              changes: [:], expectedRevision: "one"))
        XCTAssertEqual(try store.center("local", revision: "two"), moved)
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

    func testDurableChineseIndexAndRevisionChanges() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let row = BoardSearchIndex.Entry(text: "今天复习牛顿第二定律和力学", label: "手写", point: .zero,
                                         alternatives: ["牛頓运动"])
        do {
            let initial = try SearchStore(folder: folder)
            for book in ["a:1", "b:1"] {
                try initial.commit(book, revision: "1", center: .zero, keep: [], changes: ["one": [row]])
            }
        }
        let index = try SearchStore(folder: folder)
        XCTAssertTrue(try index.spotlightText("a:1").contains("第二定律"))
        XCTAssertFalse(try index.spotlightText("a:1").contains("牛頓运动"))
        func count(_ book: String, _ word: String) throws -> Int {
            var total = 0
            try index.candidates(book, query: BoardSearchIndex.fold(word), fuzzy: false) { rows in
                total += rows.count
                return true
            }
            return total
        }
        for q in ["力", "牛顿", "第二定律", "运动"] { XCTAssertEqual(try count("a:1", q), 1) }
        XCTAssertNil(try index.center("a:1", revision: "2"))
        try index.commit("a:1", revision: "2", center: .zero, keep: ["one"], changes: ["two": []])
        XCTAssertEqual(try count("a:1", "牛顿"), 1)
        try index.commit("a:1", revision: "3", center: .zero, keep: ["two"], changes: [:])
        XCTAssertEqual(try count("a:1", "力"), 0)
        try index.prune(scope: "a", keeping: [])
        XCTAssertEqual(try count("b:1", "牛顿"), 1)
        XCTAssertThrowsError(try index.commit("a:1", revision: "4", center: .zero, keep: ["one"], changes: [:]))
    }

    func testMultiPartCommitKeepsPayloadsSeparateAndRollsBackOnConflict() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let row = BoardSearchIndex.Entry(text: "alpha", label: "sample", point: .zero)
        let other = BoardSearchIndex.Entry(text: "beta", label: "sample", point: .zero)
        let store = try SearchStore(folder: folder)
        try store.commit("a", revision: "1", center: .zero, keep: [],
                         changes: ["first": [row], "second": [other], "blank": []])
        try store.commit("b", revision: "1", center: .zero, keep: [], changes: ["first": [other]])
        XCTAssertThrowsError(try store.commit("a", revision: "2", center: .zero, keep: ["first"],
                                              changes: ["first": [other], "extra": [row]]))
        XCTAssertNotNil(try store.center("a", revision: "1"))
        XCTAssertEqual(try store.fingerprints("a"), Set(["first", "second", "blank"]))
        XCTAssertEqual(try store.payload("a", fingerprint: "first"), [row])
        XCTAssertEqual(try store.payload("a", fingerprint: "second"), [other])
        XCTAssertEqual(try store.payload("a", fingerprint: "blank"), [])
        XCTAssertEqual(try store.payload("b", fingerprint: "first"), [other])
        try store.commit("a", revision: "3", center: .zero, keep: ["second"], changes: ["first": [other]])
        XCTAssertEqual(try store.payload("a", fingerprint: "first"), [other])
        XCTAssertEqual(try store.fingerprints("a"), Set(["first", "second"]))
    }

    func testPruneBatchesOnlyStaleIndexKeysAndReopensIntact() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let all = (0..<19).map { "one:\($0):ink" } + ["one:kept:text", "two:0:ink"]
        let keeping: Set<String> = ["one:kept:text", "one:3:ink"]
        let row = BoardSearchIndex.Entry(text: "atom", label: "fixture", point: .zero)
        do {
            let index = try SearchStore(folder: folder)
            for key in all { try index.commit(key, revision: "r", center: .zero, keep: [], changes: ["f": [row]]) }
            try index.prune(scope: "one", keeping: keeping)
            try index.prune(scope: "one", keeping: keeping)
        }
        let opened = try SearchStore(folder: folder)
        for key in all {
            let expected = keeping.contains(key) || key == "two:0:ink"
            XCTAssertEqual(try opened.center(key, revision: "r") != nil, expected)
            XCTAssertEqual(try opened.fingerprints(key).contains("f"), expected)
            var hits = 0
            try opened.candidates(key, query: "atom", fuzzy: false) { hits += $0.count; return true }
            XCTAssertEqual(hits, expected ? 1 : 0)
        }
    }
}

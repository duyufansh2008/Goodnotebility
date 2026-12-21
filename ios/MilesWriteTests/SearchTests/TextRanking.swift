import PencilKit
import XCTest
@testable import MilesWrite

extension SearchTests {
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

    func testExactHitsDisplaceEarlierApproximateHitsAtLimit() {
        let book = Notebook(id: UUID(), name: "Book", filename: "Notebook.mwpk")
        func hit(_ text: String, _ approximate: Bool) -> SearchHit {
            SearchHit(book: book, snippet: text, label: "Ink", point: .zero, block: nil, page: nil, approximate: approximate)
        }
        let early = [hit("first", false), hit("similar", true), hit("also similar", true)]
        let late = [hit("exact", false), hit("other", true)]
        let ranked = SearchHit.ranked(early, adding: late, limit: 3)
        XCTAssertEqual(ranked.map(\.id), [early[0].id, late[0].id, early[1].id])
        XCTAssertTrue(SearchHit.ranked(early, adding: late, limit: 0).isEmpty)
    }

    func testRankedPassagesPreserveConcatenatedRowIDsAndLocations() {
        typealias Row = BoardSearchIndex.Entry
        let sampled = (0..<1_024).map { i in
            Row(text: "shared", label: "page", point: .zero, page: i)
        }
        let other = Row(text: "shared", label: "page", point: .zero, page: 1_024)
        let extra = [sampled[0], other, sampled[1_023], other]
        let cases: [([Row], [Row])] = [
            ([], []), ([], extra), (sampled, []), (sampled, extra),
            (Array(sampled.prefix(7)), [other, other]),
            (Array(sampled.prefix(8)), [other, other])
        ]
        for (sample, extras) in cases {
            let previous = sample + extras.filter { !sample.contains($0) }
            let rows = SemanticSearch.RankedPassages(sampled: sample, extra: extras)
            XCTAssertEqual(rows.count, previous.count)
            for id in previous.indices { XCTAssertEqual(rows[id], previous[id]) }
        }
    }

    func testSemanticLeadersMatchFullStableRankingAcrossBatches() {
        func check(_ scores: [Double], file: StaticString = #filePath, line: UInt = #line) {
            var leaders = SemanticSearch.SemanticLeaders()
            let rows = scores.enumerated().map { (id: scores.count - $0.offset, score: $0.element) }
            for row in rows { leaders.consider(id: row.id, score: row.score) }
            let expected = rows.filter { $0.score >= 0.52 }
                .sorted { $0.score > $1.score }.prefix(24).map(\.id)
            XCTAssertEqual(leaders.ids, expected, file: file, line: line)
        }
        for n in [0, 1, 23, 24, 25, 47, 48, 49, 72, 96, 1_120] {
            check(Array(repeating: 0.52, count: n))
            let increasing = (0..<n).map { 0.52 + Double($0) / 10_000 }
            check(increasing)
            check(Array(increasing.reversed()))
        }
        let bands: [Double] = [.nan, -.infinity, 0.52.nextDown, 0.52, 0.8, .infinity, 0.52, 0.8]
        check((0..<1_120).map { bands[$0 % bands.count] })
    }

    func testRelatedFusionRewardsAgreementAndKeepsExactFirst() {
        let merged = SemanticSearch.fusion(lexical: [1, 2], semantic: [3, 2])
        XCTAssertEqual(merged.first?.0, 2)
        let book = Notebook(id: UUID(), name: "课堂", filename: "Notebook.mwpk")
        let related = SearchHit(book: book, snippet: "利率", label: "", point: .zero,
                                block: nil, page: nil, approximate: true, relevance: 1)
        let direct = SearchHit(book: book, snippet: "物价", label: "", point: .zero, block: nil, page: nil)
        XCTAssertEqual(SearchHit.ranked([related], adding: [direct], limit: 1).first?.id, direct.id)
    }

    func testHanPairKeywordsKeepPDFLocationAndFoldScripts() async throws {
        let engine = SemanticSearch()
        let pdf = BoardSearchIndex.Entry(text: "PDF:電磁感應的量測，café", label: "PDF", point: .zero,
                                         block: "fixture", page: 4)
        let other = BoardSearchIndex.Entry(text: "RNA helicase", label: "PDF", point: .zero, page: 9)
        let rows = [other, pdf]
        for text in ["磁感应", "cafe", "磁感應 ω=2πf"] {
            let ids = try await engine.keywordOrder(.init(text), passages: rows, scope: "fixture")
            XCTAssertTrue(ids.contains(1))
            XCTAssertEqual(ids.compactMap { rows[$0].block }, ["fixture"])
            XCTAssertEqual(ids.map { rows[$0].page }, [4])
        }
        XCTAssertEqual(SemanticSearch.hanPairColumn("甲乙、乙丙"), "甲乙 0 乙丙")
        XCTAssertEqual(SemanticSearch.hanPairColumn("甲乙PDF乙丙"), "甲乙 0 乙丙")
        XCTAssertTrue(SemanticSearch.LexicalQuery("磁感應").match.contains("hanPairs : \"磁感 感应\""))
        let literal = try await engine.keywordOrder(.init("café \" NOT :( *"), passages: rows, scope: "fixture")
        XCTAssertEqual(literal, [1], "Punctuation and FTS operators must not turn text into an expression.")
    }

    func testSearchCategoryIsExplicitAndNeverIncludesArchivedBooks() {
        let econ = Notebook(id: UUID(), name: "Notes", filename: "a.mwpk", category: "ECON")
        let other = Notebook(id: UUID(), name: "ECON", filename: "b.mwpk", category: "ICT")
        var hidden = econ
        hidden.archived = true
        let scope = BoardSearchScope.category("ECON")
        XCTAssertTrue(scope.includes(econ, currentID: other.id))
        XCTAssertFalse(scope.includes(other, currentID: other.id))
        XCTAssertFalse(scope.includes(hidden, currentID: nil))
        XCTAssertFalse(BoardSearchScope.all.includes(hidden, currentID: nil))
        XCTAssertFalse(BoardSearchScope.page.includes(econ, currentID: other.id))
    }

    func testRelatedVectorsCanSurviveEditsButNotInputOrPermissionChanges() {
        typealias Scope = SemanticSearch.NotebookScope
        func scope(_ rows: String, _ book: String = "space:A:text", _ config: String = "en",
                   audio: Bool = false, formulas: Bool = false) -> Scope {
            Scope(indexKey: book, rowID: rows, configuration: config, recordings: audio, formulas: formulas)
        }
        func key(_ s: Scope, _ text: String, language: String = "en", revision: Int = 1, dimension: Int = 8) -> Data {
            SemanticSearch.vectorKey(scope: s.vectors, language: language, revision: revision, dimension: dimension, text: text)
        }
        let old = scope("r1"), fresh = scope("r2")
        XCTAssertNotEqual(old.corpus, fresh.corpus)
        XCTAssertEqual(key(old, "unchanged"), key(fresh, "unchanged"))
        XCTAssertNotEqual(key(old, "é"), key(fresh, "e\u{301}"))
        XCTAssertNotEqual(key(old, "unchanged"), key(fresh, "changed"))
        for other in [scope("r2", "space:B:text"), scope("r2", "other:A:text"), scope("r2", "space:A:ink"),
                      scope("r2", "space:A:text", "zh"), scope("r2", audio: true), scope("r2", formulas: true)] {
            XCTAssertNotEqual(key(old, "same"), key(other, "same"))
        }
        XCTAssertNotEqual(key(old, "same"), key(old, "same", language: "zh"))
        XCTAssertNotEqual(key(old, "same"), key(old, "same", revision: 2))
        XCTAssertNotEqual(key(old, "same"), key(old, "same", dimension: 16))
        XCTAssertNotEqual(scope("r", "a:b", "c").vectors, scope("r", "a", "b:c").vectors)
    }

    func testRelatedIndexIsPartitionedAndReusable() async throws {
        let engine = SemanticSearch()
        let a = BoardSearchIndex.Entry(text: "energy potential", label: "A", point: .zero)
        let b = BoardSearchIndex.Entry(text: "triangle theorem", label: "B", point: .zero)
        _ = try await engine.ranked([a,b], query: "energy", scope: "board")
        let fresh = try await engine.ranked([b], query: "triangle", scope: "board")
        XCTAssertEqual(fresh.first?.0.label, "B")
        let count = await engine.tablesBuilt
        XCTAssertEqual(count, 1)
        _ = try await engine.ranked([b], query: "triangle", scope: "tutor")
        let after = await engine.tablesBuilt
        XCTAssertEqual(after, 2)
    }

    func testRelatedCandidateOutsideRecentLimitAndRecordingIsolation() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try SearchStore(folder: folder)
        var rows: [String: [BoardSearchIndex.Entry]] = [:]
        for n in 0..<1_100 {
            rows["part-\(n)"] = [.init(text: "unrelated paragraph \(n)", label: "later", point: .zero)]
        }
        rows["old-handout"] = [.init(text: "Photosynthesis stores light energy in sugars",
                                     label: "handout", point: .zero, block: "old", page: 5)]
        rows["recorded-handout"] = [.init(text: "Photosynthesis in private lecture",
                                          label: "recording", point: .zero, localRecording: true)]
        try store.commit("book", revision: "a", center: .zero, keep: [], changes: rows)
        let first = try store.passages("book", recordings: false)
        XCTAssertEqual(first.count, 1024)
        XCTAssertEqual(first, try store.passages("book", recordings: false))
        XCTAssertFalse(first.contains { $0.localRecording == true })
        let hints = try store.relatedCandidates("book", query: "explain photosynthesis", recordings: false)
        XCTAssertEqual(hints.compactMap(\.page), [5])
        XCTAssertFalse(hints.contains { $0.localRecording == true })
        XCTAssertTrue(try store.relatedCandidates("book", query: "explain photosynthesis", recordings: true)
            .contains { $0.localRecording == true })
    }
}

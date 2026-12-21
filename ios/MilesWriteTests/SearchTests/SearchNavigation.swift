import PencilKit
import XCTest
@testable import MilesWrite

extension SearchTests {
    func testGraphFormulaEvidenceIsLocalAndResolvesOnlyOriginalLayer() throws {
        let source = GraphLayer(kind: .formula, text: "y=x^2", label: "Kinetic energy")
        let hidden = GraphLayer(kind: .formula, text: "y=x+1", label: "Secret", hidden: true)
        var graph = MathGraph()
        graph.layers = [source, hidden]
        var item = BoardBlock(kind: .image, data: Data([1]), mathArchive: try GraphArchive(graph))
        let board = Board(blocks: [item])
        XCTAssertTrue(try BoardSearchIndex.entries(board).allSatisfy { $0.graphFormula == nil })
        let rows = try BoardSearchIndex.entries(board, includeGraphFormulas: true)
        let row = try XCTUnwrap(rows.first)
        let anchor = try XCTUnwrap(row.graphFormula)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(row.text, "Kinetic energy · y=x^2")
        XCTAssertEqual(row.block, item.id)
        XCTAssertEqual(anchor.layerID, source.id)
        XCTAssertTrue(anchor.resolves(in: item))

        // A move or reorder is fine; reopening a different equation or a hidden
        // layer with the same ID is not, even if another layer shares its label.
        graph.layers.reverse()
        item.frame.origin = CGPoint(x: 60, y: 90)
        item.mathArchive = try GraphArchive(graph)
        XCTAssertTrue(anchor.resolves(in: item))
        graph.layers[1].text = "y=x^3"
        item.mathArchive = try GraphArchive(graph)
        XCTAssertFalse(anchor.resolves(in: item))
        graph.layers[1] = source
        graph.layers[1].hidden = true
        item.mathArchive = try GraphArchive(graph)
        XCTAssertFalse(anchor.resolves(in: item))
        graph.layers = [GraphLayer(kind: .formula, text: source.text, label: source.label)]
        item.mathArchive = try GraphArchive(graph)
        XCTAssertFalse(anchor.resolves(in: item))

        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try SearchStore(folder: folder)
        try store.commit("book", revision: "1", center: .zero, keep: [], changes: ["graph": rows])
        XCTAssertEqual(try store.payload("book", fingerprint: "graph").first?.graphFormula, anchor)
        XCTAssertTrue(try store.spotlightText("book").isEmpty)
        XCTAssertTrue(try store.passages("book", recordings: true).isEmpty)
        XCTAssertEqual(try store.passages("book", recordings: false, graphFormulas: true).first?.graphFormula, anchor)
        XCTAssertTrue(try store.relatedCandidates("book", query: "explain kinetic", recordings: false).isEmpty)
        XCTAssertEqual(try store.relatedCandidates("book", query: "explain kinetic", recordings: false,
                                                  graphFormulas: true).first?.graphFormula, anchor)
    }

    func testSearchRoutesPreservePageCueAndReturnPositionAndRejectStaleBooks() throws {
        let id = UUID()
        let book = Notebook(id: id, name: "note", filename: "fixture.mwpk", directory: .temporaryDirectory)
        let other = Notebook(id: id, name: "note", filename: "fixture.mwpk",
                             directory: URL.temporaryDirectory.appending(path: "other"))
        var archived = book
        archived.archived = true
        let page = SearchHit(book: book, snippet: "mass", label: "PDF", point: .zero, block: "pdf", page: 4,
                             bounds: CGRect(x: 12, y: 16, width: 86, height: 20))
        let voice = SearchHit(book: book, snippet: "mass", label: "voice", point: .zero, block: "audio",
                              page: nil, recording: .init(time: 7.75, summary: false))
        func route(_ row: SearchHit, _ books: [Notebook]) -> (Destination, SearchResume)? {
            SearchResume.route(row, bounds: row.bounds, query: "mass", area: .current, source: .all,
                               current: id, document: nil, page: nil, books: books)
        }
        func request(_ query: String, _ note: Notebook) -> BoardSearch.Request {
            BoardSearch.Request(directory: note.directory, text: query, semantic: false, recognize: true,
                active: true, paused: false, revision: 1, ready: true, area: .current, source: .all, images: false)
        }
        let pending = request("mass", book)
        XCTAssertNotEqual(pending, request("mass2", book))
        XCTAssertNotEqual(pending, request("mass", other))
        let (target, back) = try XCTUnwrap(route(page, [book]))
        XCTAssertTrue(target.pageCoordinates)
        XCTAssertEqual(target.page, 4)
        XCTAssertEqual(target.block, "pdf")
        XCTAssertEqual(back.query, "mass")
        XCTAssertEqual(back.area, .current)
        XCTAssertTrue(back.matches(page))
        XCTAssertFalse(back.matches(voice))
        let (seek, returned) = try XCTUnwrap(route(voice, [book]))
        XCTAssertEqual(seek.recording?.time, 7.75)
        XCTAssertNil(seek.page)
        XCTAssertTrue(returned.matches(voice))
        var later = voice
        later.recording = .init(time: 8.25, summary: true)
        XCTAssertFalse(returned.matches(later))
        for hit in [page, voice] {
            XCTAssertNil(route(hit, [archived]))
            XCTAssertNil(route(hit, [other]))
            XCTAssertNil(route(hit, []))
        }
    }

    func testScanSearchRestoresTheExactFullFragmentAfterIDsAndOrderChange() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try SearchStore(folder: folder)
        let book = Notebook(id: UUID(), name: "Fixture", filename: "fixture.mwpk", directory: folder)
        let prefix = "cash " + String(repeating: "common ", count: 24)
        let first = BoardSearchIndex.Entry(text: prefix + "balance", label: "scan", point: .zero, block: "lecture", page: 2)
        let second = BoardSearchIndex.Entry(text: prefix + "investment", label: "scan", point: .zero, block: "lecture", page: 2)
        func indexed(_ entries: [BoardSearchIndex.Entry], revision: String) throws -> [SearchHit] {
            try store.commit("fixture:ink", revision: revision, center: .zero, keep: [], changes: ["scan": entries])
            return try store.payload("fixture:ink", fingerprint: "scan").map {
                let snippet = try XCTUnwrap(BoardSearchIndex.excerpt($0.text, matching: "cash"))
                return SearchHit.indexed($0, book: book, snippet: snippet, recognize: true)
            }
        }

        let original = try indexed([first, second], revision: "original")
        XCTAssertEqual(original.count, 2)
        XCTAssertEqual(original[0].snippet, original[1].snippet, "Do not identify a result by only its displayed excerpt.")
        XCTAssertNotEqual(original[0].scanFragment, original[1].scanFragment)
        let (destination, resume) = try XCTUnwrap(SearchResume.route(original[1], bounds: nil, query: "cash",
            area: .page, source: .image, current: book.id, document: "lecture", page: 2,
            books: [book], openingResults: original, finishedOpeningSearch: true))
        XCTAssertEqual(destination.block, "lecture")
        XCTAssertEqual(destination.page, 2)
        XCTAssertEqual(resume.documentID, "lecture")
        XCTAssertEqual(resume.documentPage, 2)
        XCTAssertTrue(resume.matchesRequest(query: "cash", area: .page, source: .image, directory: folder))
        XCTAssertFalse(resume.matchesRequest(query: "cash", area: .current, source: .image, directory: folder))
        XCTAssertFalse(resume.matchesRequest(query: "cash", area: .page, source: .body, directory: folder))
        XCTAssertFalse(resume.matchesRequest(query: "cash", area: .page, source: .image, directory: folder.appending(path: "other")))

        let refreshed = try indexed([second, first], revision: "refreshed")
        XCTAssertNotEqual(refreshed[0].id, original[1].id)
        XCTAssertEqual(resume.restorationRow(in: refreshed, finished: true, complete: true)?.id, refreshed[0].id)
        XCTAssertNil(resume.restorationRow(in: [refreshed[1]], finished: true, complete: true))
        XCTAssertNil(resume.restorationRow(in: [refreshed[0]], finished: false, complete: true))
        XCTAssertNil(resume.restorationRow(in: [refreshed[0]], finished: true, complete: false))
        let duplicate = try indexed([second, first, second], revision: "duplicate")
        XCTAssertNil(resume.restorationRow(in: duplicate, finished: true, complete: true))
        XCTAssertNil(resume.restorationRow(in: [refreshed[0]] + Array(repeating: refreshed[1],
            count: BoardSearchIndex.resultLimit - 1), finished: true, complete: true))
    }

    func testScanSearchDoesNotReturnAcrossAnAmbiguousSelectionOrDifferentAttachmentOrWorkspace() throws {
        let base = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let book = Notebook(id: UUID(), name: "Fixture", filename: "fixture.mwpk", directory: base)
        var other = book
        other.directory = base.appending(path: "other")
        let row = BoardSearchIndex.Entry(text: "cash exercise", label: "scan", point: .zero, block: "lecture", page: 2)
        func hit(_ row: BoardSearchIndex.Entry, book: Notebook, recognize: Bool = true) -> SearchHit {
            SearchHit.indexed(row, book: book, snippet: row.text, recognize: recognize)
        }
        let selected = hit(row, book: book), duplicate = hit(row, book: book)
        func resume(_ inventory: [SearchHit], finished: Bool = true) throws -> SearchResume {
            try XCTUnwrap(SearchResume.route(selected, bounds: nil, query: "cash", area: .all, source: .all,
                current: book.id, document: nil, page: nil, books: [book], openingResults: inventory,
                finishedOpeningSearch: finished)).1
        }
        XCTAssertNil(try resume([selected, duplicate]).restorationRow(in: [duplicate], finished: true, complete: true))
        XCTAssertNil(try resume([selected], finished: false).restorationRow(in: [duplicate], finished: true, complete: true))

        let active = try resume([selected])
        var moved = row
        moved.block = "other lecture"
        var otherPage = row
        otherPage.page = 3
        for foreign in [hit(row, book: other), hit(moved, book: book), hit(otherPage, book: book),
                        hit(row, book: book, recognize: false)] {
            XCTAssertNil(active.restorationRow(in: [foreign], finished: true, complete: true))
        }
        XCTAssertEqual(active.restorationRow(in: [duplicate], finished: true, complete: true)?.id, duplicate.id)
    }

    func testScanSearchDoesNotTreatApproximateOrRelatedExcerptsAsFullMatches() throws {
        let book = Notebook(id: UUID(), name: "Fixture", filename: "fixture.mwpk", directory: .temporaryDirectory)
        let shared = "cash " + String(repeating: "example ", count: 25)
        let first = BoardSearchIndex.Entry(text: shared + "balance", label: "scan", point: .zero, block: "lecture", page: 2)
        let second = BoardSearchIndex.Entry(text: shared + "retained earnings", label: "scan", point: .zero, block: "lecture", page: 2)
        // Semantic candidates can share an identical first slice after one
        // of the original full OCR rows has disappeared from the shortlist.
        let slice = BoardSearchIndex.Entry(text: String(shared.prefix(180)), label: "scan",
                                           point: .zero, block: "lecture", page: 2)
        let overlap = String(shared.prefix(128))
        let exact = SearchHit.indexed(first, book: book, snippet: overlap, recognize: true)
        let replacement = SearchHit.indexed(second, book: book, snippet: overlap, recognize: true)
        let approximate = SearchHit.indexed(first, book: book, snippet: overlap, recognize: true, approximate: true)
        let related = SearchHit.indexed(slice, book: book, snippet: overlap, recognize: true, approximate: true, relevance: 0.8)
        let laterRelated = SearchHit.indexed(slice, book: book, snippet: overlap, recognize: true, approximate: true, relevance: 0.7)
        func route(_ row: SearchHit) throws -> (Destination, SearchResume) {
            try XCTUnwrap(SearchResume.route(row, bounds: nil, query: "cash", area: .all, source: .all,
                current: book.id, document: nil, page: nil, books: [book], openingResults: [row], finishedOpeningSearch: true))
        }

        // Page opening remains available; ambiguous evidence does not become a return anchor.
        for row in [approximate, related] {
            let (destination, resume) = try route(row)
            XCTAssertEqual(destination.page, 2)
            XCTAssertEqual(destination.block, "lecture")
            XCTAssertNil(resume.restorationRow(in: [laterRelated], finished: true, complete: true))
            XCTAssertNil(resume.restorationRow(in: [replacement], finished: true, complete: true))
        }
        let (_, stable) = try route(exact)
        XCTAssertNil(stable.restorationRow(in: [approximate], finished: true, complete: true))
        XCTAssertNil(stable.restorationRow(in: [laterRelated], finished: true, complete: true))
        XCTAssertEqual(stable.restorationRow(in: [exact], finished: true, complete: true)?.id, exact.id)
    }
}

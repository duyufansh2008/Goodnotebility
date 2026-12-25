import PencilKit
import XCTest
@testable import MilesWrite

final class SearchTests: XCTestCase {
    func testSearchCoverageIsSpecificToTheChosenSource() {
        typealias Coverage = SearchRecognitionCoverage
        func notice(_ source: BoardSearchIndex.Source, ink: Bool = true, images: Bool = true,
                    ready: Bool = true, failed: Bool = false, partial: Bool = false, missing: Bool = false, paused: Bool = false) -> Coverage? {
            Coverage.notice(source: source, handwriting: ink, images: images, imageModelReady: ready,
                            imageModelFailed: failed, partialImageCache: partial, missingIndex: missing, paused: paused)
        }
        for source in BoardSearchIndex.Source.allCases {
            XCTAssertEqual(Coverage.excludesHandwriting(source, handwriting: false), source == .all || source == .annotation)
            XCTAssertFalse(Coverage.excludesHandwriting(source, handwriting: true))
        }
        XCTAssertEqual(notice(.image, images: false, ready: false, missing: true), .imagesOff)
        XCTAssertEqual(notice(.ink, ink: false, missing: true), .handwritingOff)
        XCTAssertNil(notice(.body, images: false, ready: false))
        // Text annotations are searchable without any recognition, and image OCR cannot
        // generate the anchored handwriting rows an annotation search accepts.
        XCTAssertFalse(Coverage.includesRecognition(.annotation, handwriting: false, images: true))
        XCTAssertTrue(Coverage.includesRecognition(.annotation, handwriting: true, images: false))
        XCTAssertNil(notice(.annotation, ink: false, images: true, missing: true))
        XCTAssertEqual(notice(.annotation, ink: true, images: false, missing: true), .pending)
        for source in [BoardSearchIndex.Source.body, .formula, .voice] {
            XCTAssertFalse(Coverage.includesRecognition(source, handwriting: true, images: true))
            XCTAssertNil(notice(source, missing: true))
        }
        XCTAssertNil(notice(.image, ink: false))
        XCTAssertEqual(notice(.image, ready: false, partial: true), .imageModelUnavailable)
        XCTAssertEqual(notice(.image, ready: false, failed: true, missing: true), .imageModelFailed)
        XCTAssertEqual(notice(.image, ready: false, partial: true, paused: true), .imageModelPaused)
        XCTAssertEqual(notice(.all, missing: true), .pending)
        XCTAssertEqual(notice(.image, missing: true, paused: true), .paused)
        XCTAssertEqual(notice(.all, ready: false, partial: true), .imageModelUnavailable)
        XCTAssertEqual(notice(.all, partial: true), .pending)
        XCTAssertNil(notice(.ink, partial: true))
        XCTAssertNil(notice(.body, partial: true))
        XCTAssertNil(notice(.image, ready: false)) // A complete cache remains searchable offline.
        XCTAssertNil(notice(.all))
    }

    @MainActor
    func testSearchPresentationDoesNotReportNoMatchesForAnUnfinishedOrPreviousRequest() {
        func request(_ query: String = "F20-B", _ source: BoardSearchIndex.Source = .body, active: Bool = true,
                     revision: Int = 0) -> BoardSearch.Request {
            BoardSearch.Request(directory: nil, text: query, semantic: false, recognize: false,
                                active: active, paused: false, revision: revision, ready: false,
                                area: .all, source: source, images: source == .image)
        }
        let typed = request()
        let scan = request("F20-B", .image)
        let retry = request("F20-B", .image, revision: 1)
        typealias State = SearchRequestPresentation<BoardSearch.Request>
        XCTAssertFalse(State.none.didFinish(typed))
        XCTAssertTrue(State.searching(typed).owns(typed))
        XCTAssertFalse(State.searching(typed).didFinish(typed))
        XCTAssertTrue(State.settled(typed).didFinish(typed))
        for different in [scan, retry, request("F20-A"), request(active: false)] {
            XCTAssertFalse(State.settled(typed).owns(different))
            XCTAssertFalse(State.settled(typed).didFinish(different))
        }
        XCTAssertTrue(State.settled(scan).didFinish(scan))
        XCTAssertFalse(State.settled(scan).didFinish(retry))

        // The same synthetic lecture query is limited until the scanned page
        // has completed OCR. A finished lookup against an incomplete index
        // is not a completed search of that page.
        func coverage(partial: Bool) -> SearchRecognitionCoverage? {
            SearchRecognitionCoverage.notice(source: .image, handwriting: false, images: true,
                imageModelReady: false, imageModelFailed: false, partialImageCache: partial, missingIndex: false, paused: false)
        }
        XCTAssertEqual(coverage(partial: true), .imageModelUnavailable)
        XCTAssertNil(coverage(partial: false))
        XCTAssertFalse(State.settled(scan).canReportNoMatches(for: scan, limitedCoverage: coverage(partial: true) != nil))
        XCTAssertTrue(State.settled(scan).canReportNoMatches(for: scan, limitedCoverage: coverage(partial: false) != nil))
        XCTAssertFalse(State.settled(scan).canReportNoMatches(for: retry, limitedCoverage: false))
    }

    @MainActor
    func testOCRCompletionOnlyReplacesRequestsThatIncludeTheNotebook() throws {
        let directory = URL.temporaryDirectory.appending(path: "search-scope")
        var original = Notebook(id: UUID(), name: "Lecture A", filename: "a.mwpk", category: "Physics")
        original.directory = directory
        var editor = Notebook(id: UUID(), name: "Lecture B", filename: "b.mwpk", category: "Economics")
        editor.directory = directory
        let books = [original, editor]

        func request(_ area: BoardSearchScope, revision: Int = 7) -> BoardSearch.Request {
            BoardSearch.Request(directory: editor.directory, text: "potential energy", semantic: false, recognize: true,
                                active: true, paused: false, revision: revision, ready: true,
                                area: area, source: .all, images: true)
        }

        // Returning to search can keep A as the scope while the current editor is B.
        for area in [BoardSearchScope.current, .page, .category("Physics")] {
            let shown = request(area)
            let presentation = SearchRequestPresentation<BoardSearch.Request>.settled(shown)
            let noticeForB = shown.indexRevision(after: editor.id, books: books, scopeBook: original.id)
            XCTAssertNil(noticeForB, "\(area) does not search B.")
            let afterB = request(area, revision: noticeForB ?? shown.revision)
            XCTAssertEqual(afterB, shown)
            XCTAssertTrue(presentation.owns(afterB))
            XCTAssertTrue(presentation.didFinish(afterB))

            // A completion includes the selected page scope for A. The notice carries no page number.
            let next = try XCTUnwrap(shown.indexRevision(after: original.id, books: books, scopeBook: original.id))
            XCTAssertEqual(next, shown.revision + 1)
            let afterA = request(area, revision: next)
            XCTAssertFalse(presentation.owns(afterA))
            XCTAssertFalse(presentation.didFinish(afterA))
        }

        let all = request(.all)
        XCTAssertEqual(all.indexRevision(after: original.id, books: books, scopeBook: nil), 8)
        XCTAssertEqual(all.indexRevision(after: editor.id, books: books, scopeBook: original.id), 8)
        XCTAssertEqual(request(.category("Economics")).indexRevision(after: editor.id, books: books,
                                                                     scopeBook: original.id), 8)
        XCTAssertEqual(request(.current).indexRevision(after: editor.id, books: books, scopeBook: editor.id), 8)
    }

    @MainActor
    func testOCRCompletionDoesNotRefreshForUnknownArchivedOrWrongDirectoryBooks() {
        let directory = URL.temporaryDirectory.appending(path: "search-directory")
        var book = Notebook(id: UUID(), name: "Lecture", filename: "a.mwpk", category: "Physics")
        book.directory = directory
        var archived = book
        archived.archived = true
        var foreign = book
        foreign.directory = directory.appending(path: "other")

        func request(_ selectedDirectory: URL?, text: String = "potential energy") -> BoardSearch.Request {
            BoardSearch.Request(directory: selectedDirectory, text: text, semantic: false, recognize: true,
                                active: true, paused: false, revision: 2, ready: true,
                                area: .all, source: .all, images: true)
        }

        let active = request(directory)
        XCTAssertEqual(active.indexRevision(after: book.id, books: [book], scopeBook: nil), 3)
        XCTAssertNil(active.indexRevision(after: UUID(), books: [book], scopeBook: nil))
        XCTAssertNil(active.indexRevision(after: book.id, books: [archived], scopeBook: nil))
        XCTAssertNil(active.indexRevision(after: book.id, books: [foreign], scopeBook: nil))
        XCTAssertNil(request(nil).indexRevision(after: book.id, books: [book], scopeBook: nil))
        XCTAssertNil(request(directory, text: "").indexRevision(after: book.id, books: [book], scopeBook: nil))
    }

    func testCurrentSearchCacheDistinguishesPartialImagesFromCompleteAndStale() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try SearchStore(folder: folder)
        let key = "synthetic:course:ink", other = "synthetic:other:ink", stamp = "current"
        func lookup(_ key: String, _ stamp: String, allowFallback: Bool = true) throws -> BoardSearchIndex.CacheCoverage? {
            try BoardSearchIndex.CacheCoverage.location(revision: stamp, allowHandwritingOnly: allowFallback) {
                try store.center(key, revision: $0)
            }?.coverage
        }
        XCTAssertNil(try lookup(key, stamp))
        try store.commit(key, revision: stamp + "-handwriting-only", center: .zero, keep: [], changes: [:])
        XCTAssertEqual(try lookup(key, stamp), .handwritingOnly)
        XCTAssertNil(try lookup(key, stamp, allowFallback: false))
        XCTAssertNil(try lookup(key, "changed"))
        XCTAssertNil(try lookup(other, stamp))
        try store.commit(key, revision: stamp, center: CGPoint(x: 5, y: 7), keep: [], changes: [:])
        XCTAssertEqual(try lookup(key, stamp, allowFallback: false), .complete)
    }

    func testBackgroundInkWaitsForLastManualRequestAndRechecksNewRequests() async throws {
        // Fail rather than hanging the suite if a release stops delivering events.
        func didFinish(_ signal: AsyncStream<Void>) async -> Bool {
            await withTaskGroup(of: Bool.self) { group in
                group.addTask { for await _ in signal {}; return true }
                group.addTask { try? await Task.sleep(for: .seconds(2)); return false }
                let finished = await group.next() ?? false
                group.cancelAll()
                return finished
            }
        }

        var gate = SearchManualInkActivity()
        XCTAssertNil(gate.registerIfBusy())
        gate.begin()
        gate.begin()
        let first = try XCTUnwrap(gate.registerIfBusy())
        gate.end()
        let second = try XCTUnwrap(gate.registerIfBusy())
        // The task's own stream terminates on cancellation without a foreground release.
        let cancelled = Task {
            for await _ in first.signal {}
            return Task.isCancelled
        }
        cancelled.cancel()
        let stopped = await cancelled.value
        XCTAssertTrue(stopped)
        gate.remove(first.id)
        gate.end()
        gate.begin() // Re-enter before the previously signalled task gets a turn.
        let secondEnded = await didFinish(second.signal)
        XCTAssertTrue(secondEnded)
        let renewed = try XCTUnwrap(gate.registerIfBusy())
        gate.remove(second.id) // Stale cleanup must not remove the renewed registration.
        gate.end()
        let renewedEnded = await didFinish(renewed.signal)
        XCTAssertTrue(renewedEnded)
        XCTAssertNil(gate.registerIfBusy())
    }

    func testPressureReleasesOnlyDisposableAttachmentBytesAndPreservesHash() {
        let now = ContinuousClock.now
        let warningEnd = now + .seconds(20)
        let small = Data([1, 2, 3]), changed = Data([1, 2, 4])
        let large = Data(repeating: 9, count: 1024 * 1024 + 1)
        var memo = SearchAttachmentDigests()
        let expectedLarge = SearchStore.hash(large), expectedSmall = SearchStore.hash(small)
        XCTAssertEqual(memo.digest(small, now: now), expectedSmall)
        XCTAssertEqual(memo.digest(large, now: now), expectedLarge)
        memo.memoryWarning(until: warningEnd, now: now)
        XCTAssertEqual(memo.retainedBytes, small.count)
        XCTAssertEqual(memo.cached(small), expectedSmall)
        XCTAssertNil(memo.cached(changed)) // Same length is not an identity.
        XCTAssertEqual(memo.digest(large, now: now), expectedLarge)
        XCTAssertNil(memo.cached(large))
        memo.memoryWarning(until: warningEnd + .seconds(5), now: now)
        memo.memoryWarning(until: warningEnd, now: now)
        XCTAssertEqual(memo.cached(small), expectedSmall)
        memo.removeAll() // Account cleanup cannot end the device's pressure period.
        XCTAssertEqual(memo.digest(large, now: warningEnd), expectedLarge)
        XCTAssertNil(memo.cached(large))
        XCTAssertEqual(memo.digest(large, now: warningEnd + .seconds(5)), expectedLarge)
        XCTAssertEqual(memo.cached(large), expectedLarge)
    }

    func testAttachmentPressureKeepsRecentSmallEntriesWithinTheByteBudget() {
        let now = ContinuousClock.now
        var memo = SearchAttachmentDigests()
        let a = Data(repeating: 0xA1, count: 512 * 1024)
        let b = Data(repeating: 0xB1, count: 512 * 1024)
        let c = Data(repeating: 0xC1, count: 512 * 1024)
        for data in [a, b, c] { _ = memo.digest(data, now: now) }
        _ = memo.cached(b)
        memo.memoryWarning(until: now + .seconds(20), now: now)
        XCTAssertNil(memo.cached(a))
        XCTAssertNotNil(memo.cached(c))
        XCTAssertNotNil(memo.cached(b))
        XCTAssertEqual(memo.retainedBytes, 1024 * 1024)
        _ = memo.digest(a, now: now)
        XCTAssertNil(memo.cached(c))
        XCTAssertNotNil(memo.cached(b))
        XCTAssertNotNil(memo.cached(a))
    }

    func testLassoKeepsOnlySelectedInkAndPreservesSource() async throws {
        func stroke(_ x: Int) -> PKStroke {
            let points = (0...4).map { n -> PKStrokePoint in
                let p = CGPoint(x: x + n, y: n + 4)
                return PKStrokePoint(location: p, timeOffset: Double(n) / 120,
                    size: CGSize(width: 2, height: 2), opacity: 1, force: 0.5, azimuth: 0, altitude: 1.2)
            }
            let path = PKStrokePath(controlPoints: points, creationDate: Date())
            return PKStroke(ink: PKInk(.pen, color: .black), path: path)
        }
        let drawing = PKDrawing(strokes: [stroke(10), stroke(300)])
        let box = CGRect(x: 0, y: 0, width: 80, height: 50)
        let selected = BoardSearchIndex.selection(drawing, rect: box)
        XCTAssertEqual(selected.strokes.count, 1)
        XCTAssertTrue(selected.bounds.midX < 20)
        XCTAssertEqual(drawing.strokes.count, 2)
        let empty = try await BoardSearchIndex.shared.transcribe(drawing, rect: box.offsetBy(dx: 90, dy: 0))
        XCTAssertEqual(empty, "")
    }

    func testFirstSearchUsesSmallAndInactiveSearchIsTextOnly() {
        XCTAssertEqual(SearchModel.initial, .small)
        XCTAssertEqual(SearchModel.passes(enabled: false, paused: false), [false])
        XCTAssertEqual(SearchModel.passes(enabled: false, paused: true), [false])
        XCTAssertEqual(SearchModel.passes(enabled: true, paused: true), [false])
        XCTAssertEqual(SearchModel.passes(enabled: true, paused: false), [false, true])
    }

    func testEnhancedFilesAndWholeLineReview() {
        let suite = SearchAsset.suite(.quality)
        XCTAssertEqual(suite.map(\.name), ["medium.json", "medium-det.onnx", "medium.onnx", "small.onnx"])
        XCTAssertEqual(suite.reduce(0) { $0 + $1.bytes }, 159_859_567)
        XCTAssertEqual(suite[2].digest, SearchAsset.suite(.medium)[2].digest)
        XCTAssertEqual(suite[3].digest, SearchAsset.suite(.small)[2].digest)
        XCTAssertTrue(SearchAsset.suite(.vision).isEmpty)

        let primary = PaddleSearch.Reading("中因文字", alternatives: [], confidence: 0.68)
        let reviewer = PaddleSearch.Reading("中国文字", alternatives: ["中国交字"], confidence: 0.95)
        XCTAssertEqual(primary.reviewed(by: reviewer).text, "中国文字")
        XCTAssertTrue(primary.reviewed(by: reviewer).alternatives.contains("中因文字"))
        XCTAssertEqual(reviewer.reviewed(by: primary).text, "中国文字")
        let truncated = PaddleSearch.Reading("中", alternatives: [], confidence: 0.99)
        XCTAssertEqual(primary.reviewed(by: truncated).text, "中因文字")
    }

    func testLivePaddleModelsAndVerifiedCacheReuse() async throws {
        let cases: [(SearchModel, String)] = [(.small, "12345678"), (.medium, "中国文字"), (.quality, "中国文字")]
        for (model, text) in cases {
            do {
                let result = try await readSample(text, using: model)
                let compact = model == .small ? result.filter(\.isNumber) : result.filter { !$0.isWhitespace }
                XCTAssertTrue(compact.contains(text), "PP-OCRv6 \(model) returned \(result)")
            } catch {
                XCTFail("PP-OCRv6 \(model) could not recognize the fixture: \(error)")
            }
        }
        try await SearchAsset.download(.quality) { transfer in
            XCTAssertEqual(transfer.phase, .checking, "A verified cache must not trigger a new transfer")
        }
    }

    private func readSample(_ text: String, using model: SearchModel) async throws -> String {
        try await SearchAsset.download(model) { _ in }
        let engine = try PaddleSearch(model)
        let size = CGSize(width: 520, height: 140)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            let bounds = CGRect(origin: .zero, size: size)
            context.cgContext.setFillColor(UIColor.white.cgColor)
            context.cgContext.fill(bounds)
            (text as NSString).draw(at: CGPoint(x: 40, y: 20), withAttributes: [
                .font: UIFont.systemFont(ofSize: 78, weight: .medium), .foregroundColor: UIColor.black
            ])
        }
        let output = try await engine.scan(XCTUnwrap(image.cgImage), frame: CGRect(origin: .zero, size: size))
        return output.map(\.text).joined()
    }
}

extension SearchTests {
    func stroke(_ x: CGFloat, _ y: CGFloat) -> PKStroke {
        let points = [0, 1, 2].map { i in
            PKStrokePoint(location: CGPoint(x: x + CGFloat(i) * 3, y: y + CGFloat(i) * 4),
                          timeOffset: Double(i) * 0.01, size: CGSize(width: 4, height: 4),
                          opacity: 1, force: 0.6, azimuth: 0, altitude: 1)
        }
        return PKStroke(ink: PKInk(.pen, color: .black),
                        path: PKStrokePath(controlPoints: points, creationDate: Date()))
    }

    func testGroupingMatchesFreshAfterAppendMoveAndErase() async throws {
        let worker = BoardSearchIndex()
        var drawing = PKDrawing(strokes: [stroke(100, 100), stroke(100, 260)])
        let initial = try await worker.lines(drawing, key: "notebook")
        XCTAssertEqual(initial.count, 2)
        drawing.strokes.append(stroke(110, 100))
        let extended = try await worker.lines(drawing, key: "notebook")
        XCTAssertEqual(initial.last?.digest, extended.last?.digest)
        XCTAssertNotEqual(initial.first?.digest, extended.first?.digest)
        for edit in 0..<3 {
            if edit == 1 { drawing.strokes[0].transform = CGAffineTransform(translationX: 0, y: 80) }
            if edit == 2 { drawing.strokes.removeFirst() }
            let cached = try await worker.lines(drawing, key: "notebook")
            let fresh = try await worker.lines(drawing, key: nil)
            XCTAssertEqual(cached.map(\.bounds), fresh.map(\.bounds))
            XCTAssertEqual(cached.map { $0.strokes.count }, fresh.map { $0.strokes.count })
        }
    }
}

extension SearchTests {
    func testIndexOnlyPencilReadingKeepsSearchableAlternatives() throws {
        let reading = BoardSearchIndex.Reading(choices: [], variants: [" ", "測試 test"])
        XCTAssertTrue(reading.choices.isEmpty)
        XCTAssertEqual(reading.searchVariants, ["測試 test"])
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try SearchStore(folder: folder)
        let row = BoardSearchIndex.Entry(text: "", label: "ink", point: .zero, alternatives: reading.searchVariants)
        try store.commit("book", revision: "a", center: .zero, keep: [], changes: ["line": [row]])
        var matched = [BoardSearchIndex.Entry]()
        try store.candidates("book", query: BoardSearchIndex.fold("测试"), fuzzy: true) {
            matched += $0
            return true
        }
        XCTAssertEqual(matched, [row])
        XCTAssertTrue(try store.spotlightText("book").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
}

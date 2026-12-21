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

    func testRuntimeDeadlineCannotEvictReenteredOrOverlappingUsers() {
        var state = SearchRuntimeUse()
        let firstIdle = state.generation
        state.enter()
        state.enter()
        let busyTicket = state.generation
        state.leave()
        XCTAssertFalse(state.canRetire(busyTicket))
        state.leave()
        XCTAssertFalse(state.canRetire(firstIdle))
        state.invalidate() // rescheduling the deadline supersedes any queued callback
        let latest = state.generation
        XCTAssertFalse(state.canRetire(busyTicket))
        XCTAssertTrue(state.canRetire(latest))
        state.enter()
        state.leave()
        XCTAssertFalse(state.canRetire(latest))
    }

    func testOCRDownloadSessionsAreAnonymousAndBoundToOneInstallAndOrigin() {
        var first = SearchAsset.DownloadSessions()
        var next = SearchAsset.DownloadSessions()
        defer { first.invalidate(); next.invalidate() }
        let upstream = first.session(upstream: true)
        let mirror = first.session(upstream: false)
        XCTAssertTrue(upstream === first.session(upstream: true))
        XCTAssertTrue(mirror === first.session(upstream: false))
        XCTAssertFalse(upstream === mirror)
        XCTAssertFalse(upstream === next.session(upstream: true))
        XCTAssertFalse(mirror === next.session(upstream: false))
        for (session, timeout) in [(upstream, 15.0), (mirror, 45.0)] {
            let config = session.configuration
            XCTAssertNil(config.httpCookieStorage)
            XCTAssertFalse(config.httpShouldSetCookies)
            XCTAssertNil(config.urlCredentialStorage)
            XCTAssertNil(config.urlCache)
            XCTAssertEqual(config.timeoutIntervalForRequest, timeout)
            XCTAssertEqual(config.timeoutIntervalForResource, 300)
        }
    }

    func testPinnedPaddleOriginsAndRedirectBoundaries() throws {
        for model in [SearchModel.small, .medium, .quality] {
            for file in SearchAsset.suite(model) {
                let origin = try XCTUnwrap(file.upstream)
                XCTAssertEqual(origin.url.host, "huggingface.co")
                XCTAssertTrue(origin.url.path.hasPrefix("/PaddlePaddle/"))
                XCTAssertFalse(origin.url.path.contains("/main/"))
                if file.name.hasSuffix(".onnx") {
                    XCTAssertEqual(origin.bytes, file.bytes)
                    XCTAssertNil(origin.yamlHash)
                } else {
                    XCTAssertNotNil(origin.yamlHash)
                    XCTAssertThrowsError(try SearchAsset.canonicalDictionary(Data("corrupt".utf8), hash: origin.yamlHash!))
                }
            }
        }
        XCTAssertTrue(SearchAsset.permitsRedirect(URL(string: "https://us.aws.cdn.hf.co/file")!))
        for url in ["https://cdn.hf.co.example.invalid/file", "https://huggingface.co:88/file",
                    "http://huggingface.co/file", "https://example.invalid"] {
            XCTAssertFalse(SearchAsset.permitsRedirect(URL(string: url)!))
        }
    }

    func testWarmPDFTextIsBoundedExactAndLocalToOneSnapshot() {
        let first = BoardSearchIndex.IndexSnapshot(bookKey: "a", revision: "1", files: nil)
        let next = BoardSearchIndex.IndexSnapshot(bookKey: "a", revision: "2", files: nil)
        let maximum = String(repeating: "頁", count: 170) + "ab"
        first.rememberPDFText(maximum, block: 0, page: 3)
        first.rememberPDFText(maximum + "c", block: 1, page: 3)
        first.rememberPDFText("", block: 1, page: 4)
        XCTAssertEqual(first.pdfText(block: 0, page: 3), maximum)
        XCTAssertNil(first.pdfText(block: 1, page: 3))
        XCTAssertNil(first.pdfText(block: 1, page: 4))
        XCTAssertNil(next.pdfText(block: 0, page: 3))
        for page in 0..<128 { first.rememberPDFText("page", block: 2, page: page) }
        XCTAssertEqual(first.pdfText(block: 2, page: 126), "page")
        XCTAssertNil(first.pdfText(block: 2, page: 127))
    }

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

    @MainActor
    func testBackgroundPDFIndexYieldsWithoutChangingPageLocations() async throws {
        let rect = CGRect(x: 0, y: 0, width: 160, height: 200)
        let data = UIGraphicsPDFRenderer(bounds: rect).pdfData { pdf in
            for page in 0..<19 {
                pdf.beginPage()
                ("text \(page)" as NSString).draw(at: CGPoint(x: 10, y: 10),
                                                 withAttributes: [.font: UIFont.systemFont(ofSize: 16)])
            }
        }
        let block = BoardBlock(kind: .pdf, title: "Fixture", frame: rect.offsetBy(dx: 40, dy: 60),
                               data: data, notes: [4: "page note"])
        let worker = BoardSearchIndex()
        let foreground = try BoardSearchIndex.entries(Board(blocks: [block]))
        let recorder = PDFCheckpointRecorder()
        let background = try await worker.backgroundPDFEntries(block, checkpoint: { @Sendable in await recorder.record() })
        XCTAssertEqual(background, foreground)
        XCTAssertEqual(background.last?.page, 18)
        let checks = await recorder.count
        XCTAssertGreaterThanOrEqual(checks, 2)
        do {
            _ = try await worker.backgroundPDFEntries(block, checkpoint: { @Sendable in throw CancellationError() })
            XCTFail("An interrupted slice must not return a partial index")
        } catch is CancellationError {}
    }

    func testPaddleCTCAndDetectorEdges() throws {
        let scores: [Float] = [0.01,0.8,0.19, 0.01,0.85,0.14, 1,0,0, 0.1,0.9,0]
        let dictionary = ["","甲","乙"]
        let (word, alternatives) = try PaddleSearch.decode(scores, dictionary: dictionary)
        XCTAssertEqual(word, "甲甲")
        XCTAssertEqual(alternatives, ["乙甲"])
        try scores.withUnsafeBufferPointer {
            let native = UnsafeRawBufferPointer($0)
            let storage = UnsafeMutableRawPointer.allocate(byteCount: native.count + 1,
                                                          alignment: MemoryLayout<Float>.alignment)
            defer { storage.deallocate() }
            let shifted = storage.advanced(by: 1)
            shifted.copyMemory(from: try XCTUnwrap(native.baseAddress), byteCount: native.count)
            let decoded = try PaddleSearch.decodeScores(.init(start: shifted, count: native.count), dictionary: dictionary)
            XCTAssertEqual(decoded.text, word)
            XCTAssertEqual(decoded.alternatives, alternatives)
            XCTAssertEqual(decoded.confidence.bitPattern, ((Float(0.8) + Float(0.9)) / 2).bitPattern)
            XCTAssertThrowsError(try PaddleSearch.decodeScores(.init(start: shifted, count: native.count - 1),
                                                               dictionary: dictionary))
            XCTAssertThrowsError(try PaddleSearch.decodeScores(
                .init(start: shifted, count: native.count - MemoryLayout<Float>.stride), dictionary: dictionary))
        }
        XCTAssertTrue(BoardSearchIndex.near("计算方法", "记算方"))
        XCTAssertFalse(BoardSearchIndex.near("计算方法", "记算"))
        var map = [Float](repeating: 0, count: 32 * 16)
        for row in 0..<8 {
            for x in 0..<3 { map[row * 32 + x] = 0.9 }
            for x in 29..<32 { map[row * 32 + x] = 0.95 }
        }
        XCTAssertEqual(PaddleSearch.regions(map, width: 32, height: 16).count, 2)
    }

    func testManagedPacksRequireMatchingTeamVersionAndCompiledDigest() throws {
        let asset = try XCTUnwrap(SearchAsset.suite(.small).last)
        let id = OCRPackCatalog.packID(asset), team = "A1B2C3D4E5"
        let catalog = OCRPackCatalog(teamID: team, versions: [id: 1])
        XCTAssertTrue(catalog.valid(for: team))
        XCTAssertFalse(catalog.valid(for: "Z1B2C3D4E5"))
        XCTAssertFalse(OCRPackCatalog(teamID: team, versions: ["../file": 1]).valid(for: team))
        XCTAssertFalse(OCRPackCatalog(teamID: team, versions: [id: 0]).valid(for: team))
        XCTAssertEqual(catalog.version(for: asset), 1)
        XCTAssertNil(catalog.version(for: SearchAsset(name: asset.name, bytes: asset.bytes, digest: "other")))
    }

    func testManagedPackStagingNeverReplacesCacheWithUnverifiedOrTrailingBytes() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let file = folder.appending(path: "input")
        let dest = folder.appending(path: "model")
        let asset = SearchAsset(name: "model", bytes: 3, digest: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        func install(_ value: String) throws {
            try Data(value.utf8).write(to: file)
            let input = try FileHandle(forReadingFrom: file)
            defer { try? input.close() }
            try OCRPackStaging.install(input, asset: asset, in: folder)
        }
        try Data("old".utf8).write(to: dest)
        for bad in ["ab", "xyz", "abcd"] {
            XCTAssertThrowsError(try install(bad))
            XCTAssertEqual(try Data(contentsOf: dest), Data("old".utf8))
            XCTAssertFalse(fm.fileExists(atPath: folder.appending(path: ".ocr-managed.part").path))
        }
        try install("abc")
        XCTAssertEqual(try Data(contentsOf: dest), Data("abc".utf8))
    }

    func testSearchAssetRejectsCorruption() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let ref = SearchAsset(name: "test.json", bytes: 3,
                              digest: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        try Data("abc".utf8).write(to: file)
        XCTAssertTrue(try ref.verified(file))
        try Data("abd".utf8).write(to: file)
        XCTAssertFalse(try ref.verified(file))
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

    func testFinishedDownloadHandsOffOnlyToItsLiveConsumer() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let input = folder.appending(path: "download"), target = folder.appending(path: "staging")
        let bytes = Data([1, 2, 3])
        let (stream, continuation) = AsyncThrowingStream<Void, Error>.makeStream()
        try bytes.write(to: input)
        try SearchAsset.stageDownload(input, at: target, continuation: continuation)
        continuation.finish()
        var signals = 0
        for try await _ in stream { signals += 1 }
        XCTAssertEqual(signals, 1)
        XCTAssertEqual(try Data(contentsOf: target), bytes)
        try FileManager.default.removeItem(at: target)

        // Cancel the consumer before a system delegate returns its temp file.
        let (retiring, late) = AsyncThrowingStream<Void, Error>.makeStream()
        let consumer = Task { for try await _ in retiring {} }
        consumer.cancel()
        _ = await consumer.result
        try bytes.write(to: input)
        try SearchAsset.stageDownload(input, at: target, continuation: late)
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: input.path))
    }

    func testTransferRateFollowsReceivedBytesAndStopsWhenStalled() throws {
        var meter = SearchTransferMeter()
        meter.time = 100
        XCTAssertNil(meter.sample(100, at: 100.1))
        XCTAssertEqual(try XCTUnwrap(meter.sample(125, at: 100.5)), 250)
        XCTAssertEqual(try XCTUnwrap(meter.sample(625, at: 100.75)), 2_000)
        XCTAssertNil(meter.sample(625, at: 101))
        let transfer = SearchTransfer(phase: .downloading, received: 625, total: 2500,
                                      bytesPerSecond: 2000, sampledAt: 100.75)
        XCTAssertEqual(transfer.fraction, 0.25)
        XCTAssertEqual(transfer.speed(at: 101), 2_000)
        XCTAssertEqual(transfer.speed(at: 103), 0)
        XCTAssertEqual(SearchTransfer.size(2_000), "2.0 KB")
        XCTAssertEqual(SearchTransfer.size(159_859_567), "159.86 MB")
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
    func testRecordingIndexRetainsFractionalTimeAndTabWithoutPageNumbers() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        var recording = Recording()
        recording.transcript = [.init(time: 7.75, text: "original", edited: "sample line")]
        recording.summary = [.init(time: 8.25, text: "sample point")]
        let card = BoardBlock(kind: .recording, title: "Lesson", recording: recording)
        let entries = try BoardSearchIndex.entries(Board(blocks: [card]))
        XCTAssertTrue(entries.allSatisfy { $0.localRecording == true && $0.page == nil })
        XCTAssertNil(entries.first?.recording)
        do {
            let cache = try SearchStore(folder: folder)
            try cache.commit("scope:book", revision: "1", center: .zero, keep: [], changes: ["card": entries])
        }
        let cache = try SearchStore(folder: folder)
        XCTAssertEqual(try cache.spotlightText("scope:book"), "")
        var cues: [BoardSearchIndex.Entry] = []
        try cache.candidates("scope:book", query: "sample", fuzzy: false) { rows in
            cues += rows.filter { $0.recording != nil }
            return true
        }
        XCTAssertEqual(cues.map(\.text), ["sample line", "sample point"])
        XCTAssertEqual(cues.compactMap(\.recording), [
            RecordingLocation(time: 7.75, summary: false), RecordingLocation(time: 8.25, summary: true)
        ])
        XCTAssertTrue(cues.allSatisfy { $0.page == nil && $0.block == card.id && $0.localRecording == true })
    }

    func testWarmIndexRespectsRecordingAndArchivePrivacy() async throws {
        XCTAssertTrue(BoardSearchIndex.inkTiles(PKDrawing()).isEmpty)
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var book = Notebook(id: UUID(), name: "Board", filename: "Notebook.mwpk", directory: folder)
        var audio = Recording()
        let data = Data([0, 0, 0, 24]) + Data("ftypM4A ".utf8) + Data(repeating: 0, count: 32)
        audio.clips = [.init(duration: 10, audio: data)]
        audio.transcript = [.init(time: 2.75, text: "private line")]
        audio.summary = [.init(time: 3.5, text: "private point")]
        let card = BoardBlock(kind: .recording, title: "private audio", recording: audio)
        try book.store.save(Board(blocks: [card]))
        let worker = BoardSearchIndex()
        let local = try await worker.search(book, query: "private", recognize: false, limit: 5)
        XCTAssertEqual(local.count, 3)
        XCTAssertEqual(local.compactMap { $0.recording?.time }, [2.75, 3.5])
        let filtered = try await worker.search(book, query: "private", recognize: false, limit: 5,
                                               includeRecordings: false)
        XCTAssertTrue(filtered.isEmpty)
        let cached = try await worker.search(book, query: "private", recognize: false, limit: 5, cachedOnly: true)
        XCTAssertEqual(cached.count, local.count, "The privacy assertion below must exercise a populated cache")
        book.archived = true
        // Check before prune: a cache populated while the book was visible is
        // precisely where a missing archive guard would expose private text.
        let archived = try await worker.search(book, query: "private", recognize: false, limit: 5, cachedOnly: true)
        XCTAssertTrue(archived.isEmpty)
        try await worker.prune([book], includeInk: false)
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
}

extension SearchTests {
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
}

extension SearchTests {
    func testGroupingMatchesFreshAfterAppendMoveAndErase() async throws {
        let worker = BoardSearchIndex()
        func stroke(_ x: CGFloat, _ y: CGFloat) -> PKStroke {
            let points = [0, 1, 2].map { i in
                PKStrokePoint(location: CGPoint(x: x + CGFloat(i) * 3, y: y + CGFloat(i) * 4),
                              timeOffset: Double(i) * 0.01, size: CGSize(width: 4, height: 4),
                              opacity: 1, force: 0.6, azimuth: 0, altitude: 1)
            }
            return PKStroke(ink: PKInk(.pen, color: .black),
                            path: PKStrokePath(controlPoints: points, creationDate: Date()))
        }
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
}

extension SearchTests {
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

private actor PDFCheckpointRecorder {
    private(set) var count = 0
    func record() { count += 1 }
}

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
}

extension SearchTests {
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
}

extension SearchTests {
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
}

extension SearchTests {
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

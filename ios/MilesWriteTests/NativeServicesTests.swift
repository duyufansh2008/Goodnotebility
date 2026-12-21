import XCTest
import Foundation
import PencilKit
@testable import MilesWrite

private actor RelayRequestLedger {
    private(set) var requests = [URLRequest]()

    func record(_ request: URLRequest) { requests.append(request) }
}

final class NativeServicesTests: XCTestCase {

    @MainActor
    func testNotebookWindowSharingRequiresSameRouteAndExactSavedPair() throws {
        let id = UUID()
        func route(_ scope: String) throws -> NotebookReferenceRoute {
            let data = try JSONEncoder().encode(["notebook": id.uuidString, "scope": scope])
            return try JSONDecoder().decode(NotebookReferenceRoute.self, from: data)
        }
        let location = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: location) }
        try FileManager.default.createDirectory(at: location, withIntermediateDirectories: true)
        let store = BoardStore(url: location.appendingPathComponent("a.mwpk"), bookID: id)
        let saved = Board(blocks: [BoardBlock(kind: .text, text: "first")])
        _ = try store.save(saved)
        let files = try store.journalFiles()
        let key = try NotebookWindowWorkset.Key(route: route("session-a"), url: store.url, files: files)
        let cache = NotebookWindowWorkset()
        cache.offer(saved, key: key)
        XCTAssertEqual(cache.saved(key)?.blocks.first?.text, "first")
        XCTAssertNil(cache.saved(.init(route: try route("session-b"), url: store.url, files: files)))
        try Data("different suffix".utf8).write(to: store.url.appendingPathExtension("ink"), options: .atomic)
        XCTAssertNil(cache.saved(.init(route: key.route, url: store.url, files: try store.journalFiles())))
        var edited = saved
        edited.blocks[0].text = "not committed"
        XCTAssertEqual(cache.saved(key)?.blocks.first?.text, "first")
        cache.dropSeed(at: store.url)
        XCTAssertNil(cache.saved(key))
        cache.offer(edited, key: key)
        let epoch = cache.epoch
        cache.reset()
        XCTAssertNotEqual(epoch, cache.epoch)
        XCTAssertNil(cache.saved(key))
        XCTAssertFalse(NotebookWindowWorkset.eligible(Board(blocks: [BoardBlock(kind: .recording)]), files: files))
    }

    @MainActor
    func testNotebookWindowConcurrentReadersShareOneCancelableLease() async throws {
        let id = UUID()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = Library(root: directory)
        let account = CloudAccount()
        let route = NotebookReferenceRoute(id, library: library, account: account)
        let key = NotebookWindowWorkset.Key(route: route, url: URL(fileURLWithPath: "/fixture/win.mwpk"),
                                            files: .init(base: nil, suffix: nil))
        let cache = NotebookWindowWorkset()
        let original = cache.acquire(key) { (Board(), nil) }
        let sibling = cache.acquire(key) { throw CocoaError(.fileReadCorruptFile) }
        XCTAssertTrue(original.read === sibling.read)
        cache.release(original)
        XCTAssertFalse(sibling.read.task.isCancelled)
        let result = try await sibling.read.task.value
        XCTAssertNotNil(result.board)
        cache.release(original) // Cancellation and deferred cleanup can both run.
        XCTAssertFalse(sibling.read.task.isCancelled)
        cache.release(sibling)
        XCTAssertTrue(sibling.read.task.isCancelled)
        let next = cache.acquire(key) { (Board(), nil) }
        XCTAssertFalse(next.read === sibling.read)
        cache.reset()
        XCTAssertTrue(next.read.task.isCancelled)
        cache.release(next)
    }

    @MainActor
    func testNotebookWindowOverlappingReadsRevokeOnlyTheirOwnLeases() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let library = Library(root: root), account = CloudAccount()
        let a = Notebook(id: UUID(), name: "A", filename: "a.mwpk", directory: root)
        let b = Notebook(id: UUID(), name: "B", filename: "b.mwpk", directory: root)
        let routeA = NotebookReferenceRoute(a.id, library: library, account: account)
        let routeB = NotebookReferenceRoute(b.id, library: library, account: account)
        try Data([1]).write(to: a.store.url)
        try Data([2]).write(to: b.store.url)
        let keyA = try NotebookWindowWorkset.Key(route: routeA, url: a.store.url, files: a.store.journalFiles())
        let keyB = try NotebookWindowWorkset.Key(route: routeB, url: b.store.url, files: b.store.journalFiles())
        try Data([3]).write(to: b.store.url.appendingPathExtension("ink"))
        let changedB = try NotebookWindowWorkset.Key(route: routeB, url: b.store.url, files: b.store.journalFiles())
        let cache = NotebookWindowWorkset()
        let other = cache.acquire(keyA) { (nil, nil) }
        let old = cache.acquire(keyB) { (nil, nil) }
        let first = cache.acquire(changedB) { (nil, nil) }
        let peer = cache.acquire(changedB) { (nil, nil) }
        XCTAssertFalse(other.read === old.read)
        XCTAssertFalse(old.read === first.read)
        XCTAssertTrue(first.read === peer.read)

        cache.release(first)
        XCTAssertFalse(cache.isCurrent(first))
        XCTAssertTrue(cache.isCurrent(peer))
        cache.prune([a])
        XCTAssertTrue(cache.isCurrent(other))
        XCTAssertFalse(cache.isCurrent(old))
        XCTAssertFalse(cache.isCurrent(peer))

        let reopened = cache.acquire(changedB) { (nil, nil) }
        cache.release(peer) // A late callback from before archive cannot evict the replacement.
        XCTAssertFalse(peer.read === reopened.read)
        XCTAssertTrue(cache.isCurrent(reopened))
        cache.reset()
        XCTAssertFalse(cache.isCurrent(other))
        XCTAssertFalse(cache.isCurrent(reopened))
    }

    @MainActor
    func testWebRevocationIsDurableScopedAndCannotBeOverriddenByOldIntent() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let p = TutorPermissions(defaults: defaults)
        let apple = TutorPermissions.appleWebReceiver
        let managed = TutorPermissions.managedWebReceiver
        let relay = TutorPermissions.relayWebReceiver(try XCTUnwrap(URL(string: "https://model.example.com/v1")))
        let old = try XCTUnwrap(p.webPermit(scope: "one", receiver: apple, existingConsent: true))
        let other = try XCTUnwrap(p.webPermit(scope: "two", receiver: relay, existingConsent: true))
        let intent = TutorLookupIntent(query: "Public fixture", forced: true, destination: .apple(consent: nil),
                                       scope: "one", generation: 1, providerRevision: nil, permit: old)
        let queued = TutorInput(text: "Public fixture").forPublicLookup(intent)
        p.revoke("one")
        let relaunched = TutorPermissions(defaults: defaults)
        for target in [apple, relay, managed] {
            XCTAssertNil(relaunched.webPermit(scope: "one", receiver: target, existingConsent: true))
        }
        XCTAssertThrowsError(try relaunched.checkWeb(old))
        XCTAssertNoThrow(try relaunched.checkWeb(other))
        XCTAssertThrowsError(try queued.checkedLookup { _, _ in nil })
        relaunched.setWeb(true, scope: "one", receiver: apple)
        let new = try XCTUnwrap(relaunched.webPermit(scope: "one", receiver: apple, existingConsent: false))
        XCTAssertNotEqual(old, new)
        XCTAssertThrowsError(try relaunched.checkWeb(old))
        XCTAssertNoThrow(try relaunched.checkWeb(new))
        XCTAssertNil(relaunched.webPermit(scope: "one", receiver: managed, existingConsent: true))
        XCTAssertNil(relaunched.webPermit(scope: "one", receiver: relay, existingConsent: true))
        relaunched.setWeb(false, scope: "one", receiver: apple)
        XCTAssertNil(relaunched.webPermit(scope: "one", receiver: apple, existingConsent: true))
    }

    @MainActor
    func testWebRevocationBeforeDispatchAndBetweenProbeProtocolsDoesNotSendAgain() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let p = TutorPermissions(defaults: defaults)
        var profile = try TutorProfile(endpoint: "https://model.example.com/v1", key: "test-secret",
                                       assistant: "fixture", naming: "fixture")
        profile.searchAccess = .init(enabled: true, verification: .responses)
        let receiver = TutorPermissions.relayWebReceiver(profile.base)
        let permit = try XCTUnwrap(p.webPermit(scope: "guest", receiver: receiver, existingConsent: true))
        let rejected = Data(#"{"error":{"code":"unsupported_value","param":"tools[0].type","message":"web_search not supported"}}"#.utf8)
        let ledger = RelayRequestLedger()
        do {
            _ = try await TutorRelayWeb.verify(profile, validate: { try p.checkWeb(permit) }, exchange: { @Sendable request in
                await ledger.record(request)
                await MainActor.run { p.revoke("guest") }
                return .init(status: 400, content: rejected)
            })
            XCTFail("Revocation must halt the compatibility probe")
        } catch {
            let requests = await ledger.requests
            XCTAssertEqual(requests.count, 1)
        }

        do {
            _ = try await TutorRelayWeb.answer(profile, question: "Public fixture", forced: true,
                                               validate: { try p.checkWeb(permit) }, exchange: { @Sendable request in
                await ledger.record(request)
                return .init(status: 200, content: Data())
            })
            XCTFail("An explicit retry with revoked authorization must fail")
        } catch {
            let requests = await ledger.requests
            XCTAssertEqual(requests.count, 1)
        }
    }


    @MainActor
    func testExplicitPublicLookupStaysQueryOnlyThroughFailureAndReopen() throws {
        let board = "public-retry:" + UUID().uuidString
        let routes: [TutorLookupIntent.Destination] = [.managed, .apple(consent: "approved")]
        for destination in routes {
            let selected = TutorLookupIntent(query: "今天的最新公告", forced: true, destination: destination,
                                             scope: "workspace", generation: 4, providerRevision: "p1")
            let sent = TutorInput(text: "今天的最新公告").forPublicLookup(selected) // Menu, with no slash command.
            var delivery = TutorDelivery()
            XCTAssertTrue(delivery.begin(sent))
            XCTAssertEqual(delivery.pending?.publicLookup, selected)
            delivery.fail()
            let otherDraft = TutorInput(text: "Separate private draft", pages: ["private image"])
            TutorDraftCache.put(otherDraft, boardID: board, routedRetry: delivery.retry)
            let cached = try XCTUnwrap(TutorDraftCache.takeState(board))
            XCTAssertEqual(cached.draft, otherDraft)
            let restored = try XCTUnwrap(cached.routedRetry)
            XCTAssertEqual(restored.id, sent.id)
            XCTAssertTrue(restored.pages.isEmpty)
            let authorized = try restored.checkedLookup { query, forced in
                XCTAssertEqual(query, "今天的最新公告")
                XCTAssertTrue(forced)
                return selected
            }
            XCTAssertEqual(authorized?.destination, destination)
            XCTAssertTrue(delivery.begin(restored))
            XCTAssertNil(delivery.cancel(hasDraft: false), "A canceled public query must not become ordinary composer text.")
            XCTAssertEqual(delivery.retry?.publicLookup, selected)
        }
    }

    @MainActor
    func testPrivateContextOptOutSurvivesEmptyFailureCancelAndReopen() throws {
        let board = "private-retry:" + UUID().uuidString
        let cleanQuestion = TutorInput(text: "What is the latest status?")
        XCTAssertTrue(cleanQuestion.canStartWebLookup(privateContextRequested: false))
        XCTAssertFalse(cleanQuestion.canStartWebLookup(privateContextRequested: true))
        XCTAssertTrue(TutorRelayWeb.acceptsPlainTurn(cleanQuestion, canvas: false, selection: false, attached: false))

        // With no attachments or other context gates, a lost flag would let this become a public search.
        let requestedPrivate = cleanQuestion.withoutWebSearch()
        var delivery = TutorDelivery()
        XCTAssertTrue(delivery.begin(requestedPrivate))
        delivery.fail() // Failed before a partial answer, so the ordinary Retry path is used.
        let retry = try XCTUnwrap(delivery.retry)
        XCTAssertEqual(retry.id, cleanQuestion.id)
        XCTAssertFalse(retry.canStartWebLookup(privateContextRequested: false))
        XCTAssertFalse(TutorRelayWeb.acceptsPlainTurn(retry, canvas: false, selection: false, attached: false))
        XCTAssertFalse(retry.continuing("Partial reply").canStartWebLookup(privateContextRequested: false))

        XCTAssertTrue(delivery.begin(retry))
        XCTAssertNil(delivery.cancel(hasDraft: false), "Do not recover private text as a fresh composer question.")
        let untouchedDraft = TutorInput(text: "A separate new question")
        TutorDraftCache.put(untouchedDraft, boardID: board, routedRetry: delivery.retry)
        let reopened = try XCTUnwrap(TutorDraftCache.takeState(board))
        XCTAssertEqual(reopened.draft, untouchedDraft)
        let restored = try XCTUnwrap(reopened.routedRetry)
        XCTAssertEqual(restored, requestedPrivate)
        XCTAssertFalse(restored.canStartWebLookup(privateContextRequested: false))
        XCTAssertNil(try restored.checkedLookup { _, _ in XCTFail("Not a public lookup"); return nil })

        TutorDraftCache.put(requestedPrivate, boardID: board)
        let stagedDraft = try XCTUnwrap(TutorDraftCache.takeState(board)?.draft)
        XCTAssertFalse(stagedDraft.canStartWebLookup(privateContextRequested: false))
    }

    func testPublicLookupRetryRejectsUnavailableOrChangedAuthorizationAndProvider() throws {
        let profile = UUID(), consent = UUID()
        let destination = TutorLookupIntent.Destination.relay(profile: profile, protocolVersion: .responses, consent: consent)
        let expected = TutorLookupIntent(query: "latest news", forced: true, destination: destination,
                                         scope: "workspace", generation: 8, providerRevision: "p2")
        let retry = TutorInput(text: "latest news").forPublicLookup(expected)
        XCTAssertThrowsError(try retry.checkedLookup { _, _ in nil })
        for next in [
            TutorLookupIntent(query: "latest news", forced: true, destination: .managed, scope: "workspace", generation: 8, providerRevision: "p2"),
            .init(query: "latest news", forced: true, destination: destination, scope: "another", generation: 8, providerRevision: "p2"),
            .init(query: "latest news", forced: true, destination: destination, scope: "workspace", generation: 9, providerRevision: "p2"),
            .init(query: "latest news", forced: true, destination: destination, scope: "workspace", generation: 8, providerRevision: "p3"),
            .init(query: "latest news", forced: true,
                  destination: .relay(profile: profile, protocolVersion: .responses, consent: UUID()),
                  scope: "workspace", generation: 8, providerRevision: "p2")
        ] {
            XCTAssertThrowsError(try retry.checkedLookup { _, _ in next })
        }
        let apple = TutorLookupIntent(query: "latest news", forced: true, destination: .apple(consent: "opted-in"),
                                      scope: "workspace", generation: 8, providerRevision: "p2")
        let revoked = TutorLookupIntent(query: "latest news", forced: true, destination: .apple(consent: "revoked"),
                                        scope: "workspace", generation: 8, providerRevision: "p2")
        XCTAssertThrowsError(try retry.forPublicLookup(apple).checkedLookup { _, _ in revoked })
        XCTAssertNil(try TutorInput(text: "ordinary text").checkedLookup { _, _ in XCTFail("No lookup intent"); return nil })
    }

    func testTranscriptIncludesVerifiedLinkOnlySourcesAndNonemptyExcerpts() throws {
        let link = try XCTUnwrap(URL(string: "https://www.hko.gov.hk/link"))
        let excerptLink = try XCTUnwrap(URL(string: "https://www.hko.gov.hk/source"))
        let invalidLink = try XCTUnwrap(URL(string: "https://127.0.0.1/never-export"))
        let evidence = TutorWeb.Result(scope: .web, sources: [
            .init(title: "Link-only relay citation", url: link, excerpt: ""),
            .init(title: "Invalid source", url: invalidLink, excerpt: "secret excerpt"),
            .init(title: "Public extract", url: excerptLink, excerpt: "Reference paragraph")
        ])
        let turn = TutorTurn(question: "What's new?", answer: "One answer", sources: [], output: nil, publicEvidence: evidence)
        let transcript = TutorThread(turns: [turn]).transcript()
        XCTAssertTrue(transcript.contains("[1] Link-only relay citation https://www.hko.gov.hk/link\n\n[3]"))
        XCTAssertTrue(transcript.contains("[3] Public extract https://www.hko.gov.hk/source\nReference paragraph"))
        XCTAssertFalse(transcript.contains("never-export"))
        XCTAssertFalse(transcript.contains("secret excerpt"))
    }


    func testRelayRequiresActualHostedSearchAndVerifiedCitations() throws {
        let citedOnly = relayFixture(search: false, annotations: true)
        let searchOnly = relayFixture(search: true, annotations: false)
        XCTAssertThrowsError(try TutorRelayWeb.parse(citedOnly, forced: true))
        XCTAssertThrowsError(try TutorRelayWeb.parse(searchOnly, forced: false))
        let arithmetic = try TutorRelayWeb.parse(citedOnly, forced: false)
        XCTAssertNil(arithmetic.evidence)
        XCTAssertFalse(arithmetic.answer.isEmpty)
        let sourced = try TutorRelayWeb.parse(relayFixture(search: true, annotations: true), forced: true)
        XCTAssertEqual(sourced.evidence?.sources.compactMap { $0.url.host }, ["www.hko.gov.hk"])
        XCTAssertEqual(sourced.evidence?.sources.first?.excerpt, "")
    }

    func testRelayVerificationOnlyFallsBackOnExplicitToolRejection() async throws {
        let profile = try TutorProfile(endpoint: "https://api.example.com:8443/custom/v1/chat/completions",
                                       key: "test-secret", assistant: "tutor-test", naming: "names-test")
        let reject = Data(#"{"error":{"code":"unsupported_value","param":"tools[0].type","message":"web_search not supported"}}"#.utf8)
        var sent: [URLRequest] = []
        let verification = try await TutorRelayWeb.verify(profile, exchange: { request in
            sent.append(request)
            return .init(status: sent.count == 1 ? 400 : 200,
                         content: sent.count == 1 ? reject : self.relayFixture(search: true, annotations: true))
        })
        XCTAssertEqual(verification, .preview)
        XCTAssertEqual(sent.map { $0.url?.absoluteString ?? "" }, Array(repeating: "https://api.example.com:8443/custom/v1/responses", count: 2))
        let first = try relayRequestBody(sent[0]), second = try relayRequestBody(sent[1])
        XCTAssertEqual((first["tools"] as? [TutorJSON])?.first?["type"] as? String, "web_search")
        XCTAssertEqual((second["tools"] as? [TutorJSON])?.first?["type"] as? String, "web_search_preview")
        XCTAssertEqual(first["input"] as? String, TutorRelayWeb.sample)
        XCTAssertEqual(first["tool_choice"] as? String, "required")
        XCTAssertEqual(sent[0].value(forHTTPHeaderField: "Authorization"), "Bearer test-secret")
        XCTAssertFalse(sent[0].httpShouldHandleCookies)
        assertRelayOmitsPrivateFields(first)
    }

    func testRelayAuthQuotaErrorsAndFakeSuccessNeverRetry() async throws {
        let profile = try TutorProfile(endpoint: "https://api.example.com", key: "test-secret", assistant: "test", naming: "test")
        for status in [200, 302, 401, 403, 429, 503] {
            var count = 0
            do {
                _ = try await TutorRelayWeb.verify(profile, exchange: { _ in
                    count += 1
                    return .init(status: status, content: self.relayFixture(search: false, annotations: true))
                })
                XCTFail("Expected a failed verification for \(status)")
            } catch { XCTAssertEqual(count, 1) }
        }
        var count = 0
        do {
            _ = try await TutorRelayWeb.verify(profile, exchange: { _ in
                count += 1
                throw URLError(.timedOut)
            })
            XCTFail("Expected timeout")
        } catch { XCTAssertEqual(count, 1) }
    }

    func testRelayNormalQuestionsAreAutomaticAndDisabledProfilesStayDark() async throws {
        var profile = try TutorProfile(endpoint: "https://api.example.com", key: "test-secret", assistant: "test", naming: "test")
        for access in [TutorRelayWeb.Access(enabled: false, verification: .responses), .init(enabled: true, verification: .unverified)] {
            profile.searchAccess = access
            do {
                _ = try await TutorRelayWeb.answer(profile, question: "Test", forced: false, exchange: { _ in
                    XCTFail("Unverified or disabled preference sent a request")
                    return .init(status: 200, content: Data())
                })
                XCTFail("Expected route refusal")
            } catch {}
        }
        profile.searchAccess = .init(enabled: true, verification: .responses)
        for (question, searched) in [("今天香港天文台有哪些公告？", true), ("2 + 2 = ?", false)] {
            let reply = try await TutorRelayWeb.answer(profile, question: question, forced: false, exchange: { request in
                let body = try self.relayRequestBody(request)
                XCTAssertEqual(body["tool_choice"] as? String, "auto")
                XCTAssertEqual(body["input"] as? String, question)
                self.assertRelayOmitsPrivateFields(body)
                return .init(status: 200, content: self.relayFixture(search: searched, annotations: searched))
            })
            XCTAssertEqual(reply.evidence != nil, searched)
        }
    }

    func testRelayURLAndContextStayBoundToTheSavedProvider() throws {
        for root in ["https://localhost/v1", "https://127.0.0.1/v1", "https://[::1]/v1", "https://api.local/v1",
                     "https://api.intranet/v1", "https://api.example.com./v1"] {
            guard let url = URL(string: root) else { return XCTFail("Bad fixture") }
            XCTAssertThrowsError(try TutorRelayWeb.endpoint(url))
        }
        XCTAssertFalse(TutorRelayWeb.publicIPv4([127, 0, 0, 1]))
        XCTAssertFalse(TutorRelayWeb.publicIPv4([100, 64, 18, 1]))
        XCTAssertFalse(TutorRelayWeb.publicIPv4([169, 254, 169, 254]))
        XCTAssertFalse(TutorRelayWeb.publicIPv4([203, 0, 113, 1]))
        XCTAssertTrue(TutorRelayWeb.publicIPv4([192, 5, 6, 30]))
        XCTAssertFalse(TutorRelayWeb.publicIPv6([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 255, 255, 127, 0, 0, 1]))
        let draft = TutorInput(text: "Use https://wrong.example.com/v7")
        XCTAssertTrue(TutorRelayWeb.acceptsPlainTurn(draft, canvas: false, selection: false, attached: false))
        XCTAssertFalse(TutorRelayWeb.acceptsPlainTurn(draft, canvas: true, selection: false, attached: false))
        XCTAssertFalse(TutorRelayWeb.acceptsPlainTurn(draft, canvas: false, selection: true, attached: false))
        XCTAssertFalse(TutorRelayWeb.acceptsPlainTurn(draft, canvas: false, selection: false, attached: true))
        XCTAssertFalse(TutorRelayWeb.acceptsPlainTurn(draft.continuing("Private previous turn"), canvas: false, selection: false, attached: false))
        let profile = try TutorProfile(endpoint: "https://verified.example.com/v4", key: "test-key", assistant: "test", naming: "test")
        XCTAssertEqual(try TutorRelayWeb.makeRequest(profile, question: draft.text, method: .responses, forced: false).url?.host,
                       "verified.example.com")
    }

    func testRelayCancellationDoesNotPublishSuccessOrTryAnotherProtocol() async throws {
        let profile = try TutorProfile(endpoint: "https://api.example.com", key: "test-secret", assistant: "test", naming: "test")
        let response = relayFixture(search: true, annotations: true)
        let ledger = RelayRequestLedger()
        // Non-throwing stream intentionally lets a late successful reply through after cancellation.
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (replies, release) = AsyncStream<Void>.makeStream()
        defer { signal.finish(); release.finish() }
        let task = Task {
            defer { signal.finish() }
            return try await TutorRelayWeb.verify(profile, exchange: { request in
                await ledger.record(request)
                signal.yield(())
                for await _ in replies { break }
                return .init(status: 200, content: response)
            })
        }
        var first = started.makeAsyncIterator()
        let received: Void? = await first.next()
        XCTAssertNotNil(received)
        task.cancel()
        release.finish()
        do {
            _ = try await task.value
            XCTFail("Canceled configuration should not verify")
        } catch is CancellationError {}
        let requests = await ledger.requests
        XCTAssertEqual(requests.count, 1)

        do {
            _ = try await TutorRelayWeb.verify(profile, validate: { throw CancellationError() }, exchange: { request in
                await ledger.record(request)
                return .init(status: 200, content: response)
            })
            XCTFail("Validation canceled before dispatch")
        } catch is CancellationError {}
        let final = await ledger.requests
        XCTAssertEqual(final.count, 1)
    }

    func testApplePublicLookupAllowsOnlyOneAttempt() async throws {
        let url = try XCTUnwrap(URL(string: "https://www.hko.gov.hk/example"))
        let source = TutorWeb.Source(title: "Public title", url: url, excerpt: "Public excerpt")
        let attempt = ApplePublicLookup { .init(scope: .web, sources: [source]) }
        let first = try await attempt.run()
        let second = try await attempt.run()
        XCTAssertTrue(first.contains("Public excerpt"))
        XCTAssertFalse(second.contains("Public excerpt"))
        let result = await attempt.result
        XCTAssertEqual(result?.sources, [source])
    }

    func testRelayRedirectDelegateRefusesCrossOriginAndSameOriginRedirects() throws {
        let original = try XCTUnwrap(URL(string: "https://api.example.com/v1/responses"))
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: original) // Never resumed. Only the redirect delegate is exercised.
        let http = try XCTUnwrap(HTTPURLResponse(url: original, statusCode: 302, httpVersion: nil, headerFields: nil))
        for address in ["https://api.example.com/other", "https://different.example.com/v1/responses"] {
            let target = try XCTUnwrap(URL(string: address))
            let didRefuse = expectation(description: "Refused redirect")
            CloudTransport().urlSession(session, task: task, willPerformHTTPRedirection: http, newRequest: URLRequest(url: target)) {
                XCTAssertNil($0)
                didRefuse.fulfill()
            }
            wait(for: [didRefuse], timeout: 1)
        }
    }

    func testAppleWebDefaultsOffAndExplicitOptInIsScoped() throws {
        let suite = "Goodnotebility.AppleWeb.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertFalse(TutorRelayWeb.appleEnabled("workspace1", defaults: defaults))
        TutorRelayWeb.setAppleEnabled(true, scope: "workspace1", defaults: defaults)
        XCTAssertTrue(TutorRelayWeb.appleEnabled("workspace1", defaults: defaults))
        TutorRelayWeb.setAppleEnabled(false, scope: "workspace1", defaults: defaults)
        XCTAssertFalse(TutorRelayWeb.appleEnabled("workspace1", defaults: defaults))
        XCTAssertFalse(TutorRelayWeb.appleEnabled("workspace2", defaults: defaults))
    }

    func testApplePublicTurnDiscardsUngroundedCurrentAnswer() throws {
        for missing in [nil, TutorWeb.Result(scope: .web, sources: [])] {
            let result = try OnDeviceTutor.groundedReply("Unverified forecast fixture", evidence: missing)
            XCTAssertNil(result.1)
            XCTAssertFalse(result.0.contains("forecast fixture"))
        }
        let row = TutorWeb.Source(title: "Public fixture", url: URL(string: "https://www.hko.gov.hk")!, excerpt: "Fixture")
        let valid = TutorWeb.Result(scope: .web, sources: [row])
        let grounded = try OnDeviceTutor.groundedReply("Grounded fixture", evidence: valid)
        XCTAssertEqual(grounded.0, "Grounded fixture")
        XCTAssertEqual(grounded.1, valid)
    }

    @MainActor
    func testOnlySettingsVerifiesWithSyntheticInputAndSearchNeedsConfirmedMethod() async throws {
        var profile = try TutorProfile(endpoint: "https://relay.example.com/v1", key: "test-secret", assistant: "demo", naming: "demo")
        let draft = "今天几号？香港什么天气？ alice@example.invalid"
        let query = try XCTUnwrap(TutorPublicTopic.query(draft, forced: false, originalAuthorized: false))
        let ledger = RelayRequestLedger()
        let fixture = relayFixture(search: true, annotations: true)
        let exchange: @Sendable (URLRequest) async throws -> TutorRelayWeb.HTTPReply = { request in
            await ledger.record(request)
            return .init(status: 200, content: fixture)
        }
        func checkedInputs() async throws -> [String] {
            let requests = await ledger.requests
            return try requests.map { request in
                let body = try relayRequestBody(request)
                assertRelayOmitsPrivateFields(body)
                return try XCTUnwrap(body["input"] as? String)
            }
        }
        XCTAssertFalse(TutorRelayWeb.ready(profile))
        do { _ = try await TutorRelayWeb.answer(profile, question: query, forced: true, validate: {}, exchange: exchange); XCTFail("Unverified send must not probe") }
        catch {
            let inputs = try await checkedInputs()
            XCTAssertTrue(inputs.isEmpty)
        }
        let method = try await TutorRelayWeb.verify(profile, validate: {}, exchange: exchange)
        let verified = TutorRelayWeb.recordingVerification(method, for: profile)
        XCTAssertTrue(TutorRelayWeb.ready(verified))
        XCTAssertFalse(TutorRelayWeb.ready(TutorRelayWeb.recordingVerification(.unsupported, for: profile)))
        XCTAssertNil(profile.searchAccess)
        XCTAssertEqual(verified.searchAccess?.verification, .responses)
        XCTAssertTrue(verified.searchAccess?.enabled == true)
        XCTAssertEqual(TutorRelayWeb.recordingVerification(.unsupported, for: profile).searchAccess?.verification, .unsupported)
        let probeInputs = try await checkedInputs()
        XCTAssertEqual(probeInputs, [TutorRelayWeb.sample])
        let result = try await TutorRelayWeb.answer(verified, question: query, forced: true, validate: {}, exchange: exchange)
        XCTAssertNotNil(result.evidence)
        let answerInputs = try await checkedInputs()
        XCTAssertEqual(answerInputs, [TutorRelayWeb.sample, "Hong Kong current date and weather forecast today"])
        profile.searchAccess = .init(enabled: false, verification: .responses)
        do { _ = try await TutorRelayWeb.answer(profile, question: query, forced: true, validate: {}, exchange: exchange); XCTFail("Off must stay off") }
        catch {
            let inputs = try await checkedInputs()
            XCTAssertEqual(inputs.count, 2)
        }
    }

    @MainActor
    func testLegacyOrRevokedWebGrantsCannotEnableSearch() throws {
        let suite = "TutorVerifiedWeb." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let p = TutorPermissions(defaults: defaults), receiver = "public-web:relay:https://relay.example/v1"
        XCTAssertNil(p.confirmedWeb(scope: "guest", receiver: receiver))
        p.setWeb(true, scope: "guest", receiver: receiver, originalAuthorized: true)
        XCTAssertNil(p.confirmedWeb(scope: "guest", receiver: receiver))
        p.setWeb(true, scope: "guest", receiver: receiver, afterVerification: true)
        let granted = try XCTUnwrap(p.confirmedWeb(scope: "guest", receiver: receiver))
        XCTAssertFalse(granted.originalAuthorized)
        XCTAssertNil(p.confirmedWeb(scope: "other", receiver: receiver))
        XCTAssertNil(p.confirmedWeb(scope: "guest", receiver: "other"))
        p.setWeb(false, scope: "guest", receiver: receiver)
        XCTAssertThrowsError(try p.checkWeb(granted))
        XCTAssertNil(p.confirmedWeb(scope: "guest", receiver: receiver))
        p.setWeb(true, scope: "guest", receiver: receiver, afterVerification: true)
        p.revoke("guest")
        XCTAssertNil(p.confirmedWeb(scope: "guest", receiver: receiver))
    }

    func testOrdinaryAnswerRemainsIndependentOfWebAndNarrowFallbackCannotAttachPrivateContent() throws {
        XCTAssertEqual(TutorWeb.offlinePrompt("给我答案"), "给我答案")
        XCTAssertNotEqual(TutorWeb.offlinePrompt("香港今天天气？"), "香港今天天气？")
        var profile = try TutorProfile(endpoint: "https://relay.example/v1", key: "fixture", assistant: "selected", naming: "name")
        profile.briefModel = "not-selected-for-fallback"
        let body: TutorJSON = ["offlineSourceFallback":true, "question":"public fixture", "image":"PRIVATE_FIXTURE",
                               "history":[["role":"user","content":"PRIVATE_FIXTURE"]], "pages":["PRIVATE_FIXTURE"]]
        let payload = try TutorProvider.payload(profile, naming: false, body: body)
        XCTAssertEqual(payload["model"] as? String, "selected")
        XCTAssertNil(payload["tools"])
        let turns = try XCTUnwrap(payload["messages"] as? [TutorJSON])
        XCTAssertEqual(turns.count, 2)
        XCTAssertEqual(turns.last?["content"] as? String, "public fixture")
        XCTAssertFalse(String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self).contains("PRIVATE_FIXTURE"))
    }

    @MainActor
    func testOutboundPlanWithPendingEditAndExistingWideGrantSendsOnlyPublicQuery() async throws {
        let (p, profile, access, id, suite) = try outboundSetup()
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let broad: TutorDisclosure = [.question, .materials, .history, .notes, .transcript]
        try await p.authorize(broad, scope: id.scope, receiver: profile.base.absoluteString,
                              label: "fixture", validate: {}, prompt: { _, _ in true })
        XCTAssertTrue(p.permits(broad, scope: id.scope, receiver: profile.base.absoluteString))

        let plan = outboundPlan(id, access, input: TutorInput(text: "香港今天天气？"), pending: true)
        XCTAssertTrue(plan.fields.isEmpty)
        let lookup = try XCTUnwrap(plan.lookup)
        XCTAssertEqual(lookup.query, "Hong Kong weather forecast today")
        let ledger = RelayRequestLedger()
        let grounded = relayFixture(search: true, annotations: true)
        for response in [TutorRelayWeb.HTTPReply(status: 200, content: grounded), .init(status: 503, content: Data())] {
            let reply = try await TutorSendPlan.relayReply(lookup, profile: profile, language: "zh-Hans", validate: {
                try p.checkWeb(try XCTUnwrap(lookup.permit))
            }, exchange: { request in
                await ledger.record(request)
                return response
            }, permitsTextFallback: { _ in true }, textFallback: { _ in
                XCTFail("A known public topic must not be retried as ordinary chat")
                return ""
            })
            XCTAssertEqual(reply.evidence != nil, response.status == 200)
            if response.status == 503 { XCTAssertEqual(reply.answer, TutorWeb.noLiveEvidence) }
        }
        let requests = await ledger.requests
        XCTAssertEqual(requests.count, 2)
        for request in requests {
            XCTAssertEqual(request.url, profile.base.appendingPathComponent("responses"))
            let payload = try relayRequestBody(request)
            XCTAssertEqual(Set(payload.keys), ["model", "instructions", "input", "tools", "tool_choice",
                                                "store", "stream", "max_output_tokens", "include"])
            XCTAssertEqual(payload["input"] as? String, lookup.query)
            XCTAssertEqual(payload["tool_choice"] as? String, "required")
            assertRelayOmitsPrivateFields(payload)
        }
    }

    @MainActor
    func testOutboundPlanRejectsStalePermissionAndFreezesLegacyFallbackToExactText() async throws {
        let (p, profile, _, id, suite) = try outboundSetup()
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let receiver = TutorPermissions.relayWebReceiver(profile.base)
        p.setWeb(true, scope: id.scope, receiver: receiver, originalAuthorized: true, afterVerification: true)
        let permit = try XCTUnwrap(p.confirmedWeb(scope: id.scope, receiver: receiver))
        let access = TutorSendPlan.Access(target: id.target,
            lookup: .relay(profile: profile.id, protocolVersion: .responses, consent: profile.searchAccess?.revision),
            permit: permit)
        let query = "What is the latest opening time for the public exhibition?"
        let plan = outboundPlan(id, access, input: TutorInput(text: query), pending: true)
        let lookup = try XCTUnwrap(plan.lookup)
        XCTAssertEqual(lookup.query, query)
        let ledger = RelayRequestLedger()
        let reply = try await TutorSendPlan.relayReply(lookup, profile: profile, language: "en",
            validate: { try p.checkWeb(permit) }, exchange: { request in
                await ledger.record(request)
                return .init(status: 503, content: Data())
            }, permitsTextFallback: { $0["question"] as? String == query }, textFallback: { body in
                XCTAssertEqual(Set(body.keys), ["question", "language", "offlineSourceFallback"])
                XCTAssertEqual(body["question"] as? String, query)
                let payload = try TutorProvider.payload(profile, naming: false, body: body)
                let messages = try XCTUnwrap(payload["messages"] as? [TutorJSON])
                XCTAssertEqual(messages.count, 2)
                XCTAssertEqual(messages.last?["content"] as? String, query)
                XCTAssertNil(payload["tools"])
                return "A text-only fixture"
            })
        XCTAssertEqual(reply.answer, TutorWeb.noLiveEvidence + "\n\nA text-only fixture")
        XCTAssertNil(reply.evidence)

        // Reusing a verified profile ID at a different endpoint must not let a
        // preview authorize the replacement recipient. Isolate the receiver check:
        // keep the ID, protocol and verification revision equal to the preview.
        var replacement = try TutorProfile(endpoint: "https://replacement.invalid/v1", key: "replacement-fixture",
                                           assistant: profile.assistant, naming: profile.naming, id: profile.id)
        replacement.searchAccess = profile.searchAccess
        let replaced = RelayRequestLedger()
        do {
            _ = try await TutorSendPlan.relayReply(lookup, profile: replacement, language: "en",
                validate: { try p.checkWeb(permit) }, exchange: { request in
                    await replaced.record(request)
                    return .init(status: 503, content: Data())
                }, permitsTextFallback: { _ in XCTFail("Changed recipient cannot ask for a fallback"); return true },
                textFallback: { _ in XCTFail("Changed recipient cannot retry"); return "" })
            XCTFail("A request preview for one receiver must not authorize another")
        } catch CloudFailure.identity { }
        let replacedCalls = await replaced.requests
        XCTAssertTrue(replacedCalls.isEmpty, "A different receiver must not see the previewed question.")

        // Simulate a settings revision while the relay response is suspended.
        let stale = RelayRequestLedger()
        do {
            _ = try await TutorSendPlan.relayReply(lookup, profile: profile, language: "en",
                validate: { try p.checkWeb(permit) }, exchange: { request in
                    await stale.record(request)
                    await MainActor.run { p.setWeb(false, scope: id.scope, receiver: receiver) }
                    return .init(status: 503, content: Data())
                }, permitsTextFallback: { _ in XCTFail("Revoked search cannot ask for a fallback"); return true },
                textFallback: { _ in XCTFail("Revoked search cannot retry"); return "" })
            XCTFail("A delayed response must not outlive the request grant")
        } catch {
            XCTAssertThrowsError(try p.checkWeb(permit))
        }
        let staleCalls = await stale.requests
        XCTAssertEqual(staleCalls.count, 1)
        do {
            _ = try await TutorSendPlan.relayReply(lookup, profile: profile, language: "en", validate: {
                try p.checkWeb(permit)
            }, exchange: { request in
                await stale.record(request)
                return .init(status: 503, content: Data())
            }, permitsTextFallback: { _ in true }, textFallback: { _ in XCTFail(); return "" })
            XCTFail("Already revoked: zero additional dispatches")
        } catch { }
        let afterRevocation = await stale.requests
        XCTAssertEqual(afterRevocation.count, 1)
    }

    @MainActor
    func testOutboundPlanRetainsPrivateLocalAndForcedRoutesAndDetectsContextChange() throws {
        let (_, profile, access, id, suite) = try outboundSetup()
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let input = TutorInput(text: "香港今天天气？")
        let publicPlan = outboundPlan(id, access, input: input)
        let unavailable = TutorSendPlan.Access(target: id.target)
        XCTAssertNotEqual(publicPlan, outboundPlan(id, unavailable, input: input))
        let changed = TutorSendPlan.Identity(workspace: id.workspace, book: id.book, thread: id.thread, board: id.board,
            scope: id.scope, generation: id.generation + 1, revision: "new", permissionEpoch: "new",
            target: .relay(UUID(), profile.base))
        XCTAssertNotEqual(publicPlan, outboundPlan(changed, access, input: input))
        let reopened = TutorSendPlan.Identity(workspace: id.workspace, book: id.book, thread: UUID(), board: id.board,
            scope: id.scope, generation: id.generation, revision: "new-recipient", permissionEpoch: nil,
            target: .relay(UUID(), profile.base))
        XCTAssertNotEqual(publicPlan, outboundPlan(reopened, access, input: input))
        XCTAssertTrue(id.permitsLocalQuestionRecovery(in: reopened))
        XCTAssertFalse(id.permitsLocalQuestionRecovery(in: changed))
        let otherBook = TutorSendPlan.Identity(workspace: id.workspace, book: UUID(), thread: id.thread, board: id.board,
            scope: id.scope, generation: id.generation, revision: nil, permissionEpoch: nil, target: id.target)
        XCTAssertFalse(id.permitsLocalQuestionRecovery(in: otherBook))
        let privatePlan = outboundPlan(id, access, input: input, privateContext: true)
        XCTAssertEqual(privatePlan.fields, [.picture, .board, .workspace, .history, .memory])
        XCTAssertEqual(outboundPlan(id, access, input: input, pending: true, privateContext: true).mode,
                       .blocked(.pendingEdit))
        let attachment = TutorInput(text: "/web 香港天气", pages: ["SYNTHETIC-IMAGE"])
        XCTAssertEqual(outboundPlan(id, access, input: attachment).mode, .blocked(.privateContext))
        XCTAssertEqual(outboundPlan(id, access, input: TutorInput(text: "解释教材", pages: ["SYNTHETIC-IMAGE"]),
                                     attached: true).fields, [.picture, .attachments, .board, .workspace, .history, .memory])
        let retry = input.forPublicLookup(try XCTUnwrap(publicPlan.lookup))
        XCTAssertEqual(outboundPlan(id, unavailable, input: retry).mode, .blocked(.searchUnavailable))
        XCTAssertEqual(outboundPlan(id, access, input: input.withoutWebSearch(), textOnly: true).fields, [.history, .memory])
        let local = TutorSendPlan.Identity(workspace: id.workspace, book: id.book, thread: id.thread, board: id.board,
            scope: id.scope, generation: id.generation, revision: "local", permissionEpoch: nil, target: .apple)
        XCTAssertEqual(outboundPlan(local, .init(target: .apple), input: input).mode, .local)
    }

    @MainActor
    private func outboundSetup() throws -> (TutorPermissions, TutorProfile, TutorSendPlan.Access, TutorSendPlan.Identity, String) {
        let suite = "TutorOutboundPlan." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let p = TutorPermissions(defaults: defaults)
        let initial = try TutorProfile(endpoint: "https://relay.example.com/v1", key: "test-only", assistant: "fixture", naming: "fixture")
        let profile = TutorRelayWeb.recordingVerification(.responses, for: initial)
        let receiver = TutorPermissions.relayWebReceiver(profile.base)
        let target = TutorSendPlan.Target.relay(profile.id, profile.base)
        let identity = TutorSendPlan.Identity(workspace: "fixture-workspace", book: UUID(), thread: UUID(), board: "fixture-board",
            scope: "fixture", generation: 7, revision: "fixture-revision", permissionEpoch: nil, target: target)
        p.setWeb(true, scope: identity.scope, receiver: receiver, afterVerification: true)
        let access = TutorSendPlan.Access(target: target,
            lookup: .relay(profile: profile.id, protocolVersion: .responses, consent: profile.searchAccess?.revision),
            permit: try XCTUnwrap(p.confirmedWeb(scope: identity.scope, receiver: receiver)))
        return (p, profile, access, identity, suite)
    }

    @MainActor
    private func outboundPlan(_ identity: TutorSendPlan.Identity, _ access: TutorSendPlan.Access, input: TutorInput,
                              pending: Bool = false, privateContext: Bool = false, attached: Bool = false,
                              textOnly: Bool = false) -> TutorSendPlan {
        TutorSendPlan(identity: identity, access: access, input: input, forced: false, canvas: false,
                      privateContext: privateContext, pendingEdit: pending, selection: nil, selectedObject: nil,
                      hasAttachment: attached, pinned: false, textOnly: textOnly, includeBoard: true, inspect: true,
                      includeHistory: true, includeMemory: true, permitsPublicRoute: TutorIntent(input.text, continuing: false).permitsPublicOnlyRoute)
    }

    @MainActor
    func testAutomaticTopicsContainNoPrivateProseAndRawPermissionIsScoped() throws {
        let suite = UUID().uuidString
        let d = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { d.removePersistentDomain(forName: suite) }
        let p = TutorPermissions(defaults: d), receiver = TutorPermissions.appleWebReceiver
        let raw = "今天几号？香港什么天气？ 联系 alice@example.invalid"
        let initial = try XCTUnwrap(p.webPermit(scope: "one", receiver: receiver, existingConsent: true))
        XCTAssertFalse(initial.originalAuthorized)
        let publicQuery = TutorPublicTopic.query(raw, forced: false, originalAuthorized: initial.originalAuthorized)
        XCTAssertEqual(publicQuery, "Hong Kong current date and weather forecast today")
        XCTAssertEqual(TutorPublicTopic.canonical("我在這份筆記寫了機密 A9。香港明日天氣如何？"), "Hong Kong weather forecast tomorrow")
        XCTAssertEqual(TutorPublicTopic.canonical("What's the latest JUPAS deadline? My ID is 123456"), "JUPAS official deadlines")
        XCTAssertNil(TutorPublicTopic.canonical("latest pineapple prices"))
        for request in ["搜索网页：Stanford tuition", "搜尋網頁：Stanford tuition", "search the web for Stanford tuition"] {
            XCTAssertEqual(TutorWeb.forcedQuery(request, button: false), request)
            XCTAssertNil(TutorPublicTopic.query(request, forced: true, originalAuthorized: false))
            XCTAssertEqual(TutorPublicTopic.query(request, forced: true, originalAuthorized: true), request)
        }
        for topic in ["HKDSE", "JUPAS", "Apple", "NASA", "James Webb Space Telescope",
                      "International Space Station", "Olympic Games", "United Nations"] {
            for suffix in ["official timetable", "official deadlines", "latest official announcements"] {
                let query = topic + " " + suffix
                XCTAssertEqual(TutorPublicTopic.canonical(query), query)
            }
        }
        XCTAssertEqual(publicQuery.flatMap { TutorPublicTopic.canonical($0) }, publicQuery)
        XCTAssertNil(TutorPublicTopic.query("不要联网，香港什么天气？", forced: false, originalAuthorized: true))
        XCTAssertNil(TutorPublicTopic.query("My student number is PRIVATE-123", forced: true, originalAuthorized: false))
        XCTAssertNil(TutorPublicTopic.query("what is 2 + 2?", forced: false, originalAuthorized: true))
        p.setWeb(true, scope: "one", receiver: receiver, originalAuthorized: true)
        let expanded = try XCTUnwrap(p.webPermit(scope: "one", receiver: receiver, existingConsent: false))
        XCTAssertTrue(expanded.originalAuthorized)
        XCTAssertEqual(TutorPublicTopic.query(raw, forced: false, originalAuthorized: expanded.originalAuthorized), raw)
        XCTAssertFalse(try XCTUnwrap(p.webPermit(scope: "two", receiver: receiver, existingConsent: true)).originalAuthorized)
        p.setWeb(true, scope: "one", receiver: receiver, originalAuthorized: false)
        XCTAssertThrowsError(try p.checkWeb(expanded))
        p.setWeb(false, scope: "one", receiver: receiver)
        XCTAssertNil(p.webPermit(scope: "one", receiver: receiver, existingConsent: true))
    }

    private func relayRequestBody(_ req: URLRequest) throws -> TutorJSON {
        let data = try XCTUnwrap(req.httpBody)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? TutorJSON)
    }

    private func assertRelayOmitsPrivateFields(_ body: TutorJSON, file: StaticString = #filePath, line: UInt = #line) {
        for key in ["messages", "history", "canvas", "attachments", "images", "user", "metadata", "previous_response_id"] {
            XCTAssertNil(body[key], file: file, line: line)
        }
        XCTAssertEqual(body["store"] as? Bool, false, file: file, line: line)
    }

    private func relayFixture(search: Bool, annotations: Bool) -> Data {
        let citation = ["type": "url_citation", "url": "https://www.hko.gov.hk/example", "title": "Public notice"]
        let text: TutorJSON = ["type": "output_text", "text": "A reply.", "annotations": annotations ? [citation] : []]
        let message: TutorJSON = ["type": "message", "role": "assistant", "content": [text]]
        let call: TutorJSON = ["type": "web_search_call", "status": "completed", "action": ["type": "search"]]
        return (try? JSONSerialization.data(withJSONObject: ["status": "completed", "output": search ? [call, message] : [message]])) ?? Data()
    }

    func testWebResearchIsExplicitAndSendsOnlyQueryAndLanguage() throws {
        XCTAssertNil(TutorWeb.command("look online for entropy"))
        XCTAssertNil(TutorWeb.command("/website algebra"))
        XCTAssertEqual(TutorWeb.command(" /WEB  entropy "), "entropy")
        XCTAssertEqual(TutorWeb.command("/web"), "")
        XCTAssertThrowsError(try TutorWeb.request(query:"",language:"en",authenticated:false))
        XCTAssertThrowsError(try TutorWeb.request(query:String(repeating:"x",count:241),language:"en",authenticated:false))
        let req = try TutorWeb.request(query:"entropy", language:"en", authenticated:false)
        XCTAssertFalse(req.httpShouldHandleCookies)
        XCTAssertEqual(req.url, TutorWeb.endpoint)
        XCTAssertNil(req.value(forHTTPHeaderField:"Authorization"))
        let body = try JSONDecoder().decode([String:String].self, from:XCTUnwrap(req.httpBody))
        XCTAssertEqual(body,["query":"entropy","language":"en"])
    }

    func testWebRedirectDelegateRejectsASecondOrigin() throws {
        let req = try TutorWeb.request(query:"gravity",language:"en",authenticated:false)
        let target = try XCTUnwrap(URL(string:"https://public.edu/next"))
        let redirect = try XCTUnwrap(HTTPURLResponse(url:TutorWeb.endpoint,statusCode:307,httpVersion:nil,
                                                     headerFields:["Location":target.absoluteString]))
        let session = URLSession(configuration:.ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with:req) // never resumed; no actual network request
        CloudTransport().urlSession(session,task:task,willPerformHTTPRedirection:redirect,
                                    newRequest:URLRequest(url:target)) { next in
            XCTAssertNil(next)
        }
        // No task was started in this test.
        XCTAssertEqual(task.state,.suspended)
    }

    func testWebExcerptsAreDataAndAppleDoesNotFallBack() async throws {
        let url = try XCTUnwrap(URL(string:"https://public.edu/item"))
        let source = TutorWeb.Source(title:"Study",url:url,excerpt:"Energy statement.")
        XCTAssertTrue(source.verified)
        let evidence = try TutorWeb.evidence(.init(scope:.wikipedia,sources:[source]))
        let result = try await OnDeviceTutor.webAnswer(query:"energy",evidence:evidence,available:{ .ready }) { prompt, instructions in
            XCTAssertEqual(instructions, try TutorPrompts.joined(["publicEvidence", "language"]))
            XCTAssertTrue(prompt.contains("Energy statement"))
            XCTAssertFalse(prompt.contains(url.absoluteString))
            return "Local answer [1]"
        }
        XCTAssertEqual(result,"Local answer [1]")
        do {
            _ = try await OnDeviceTutor.webAnswer(query:"energy",evidence:evidence,available:{ .intelligenceOff }) { _,_ in
                XCTFail("Unavailable on-device model must not generate"); return "wrong"
            }
            XCTFail("A source-only view is required")
        } catch { XCTAssertEqual(error as? OnDeviceTutor.Status,.intelligenceOff) }
    }

    func testProviderIsExclusiveAndSwitchesWithoutChangingKeychainProfile() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let scope = TutorVault.scope(subject: suite, personal: true)
        let guest = TutorVault.scope(subject: "", personal: false)
        let sample = try TutorProfile(endpoint: "https://fixture.invalid/v1", key: "fixture-only",
                                      assistant: "test-assistant", naming: "test-naming")
        try TutorVault.save(sample, scope: scope)
        defer { try? TutorVault.remove(scope) }
        var local = 0, remote = 0
        func run() {
            TutorModelChoice.read(scope, defaults: defaults).route(apple: { local += 1 }, custom: { remote += 1 })
        }
        XCTAssertEqual(TutorModelChoice.read(scope, defaults: defaults), .custom)
        run()
        TutorModelChoice.apple.save(scope, defaults: defaults)
        run()
        XCTAssertEqual(remote, 1)
        XCTAssertEqual(local, 1)
        XCTAssertEqual(TutorModelChoice.read(guest, defaults: defaults), .custom)
        TutorModelChoice.custom.save(scope, defaults: defaults)
        run()
        XCTAssertEqual(remote, 2)
        XCTAssertEqual(local, 1)
        XCTAssertEqual(try TutorVault.read(scope), sample)
    }

    func testOfflineTextAndUnavailableModelCannotUseRemoteProvider() async throws {
        let localQuestion = "Summarize this sentence."
        let outgoing = TutorInput(text: localQuestion)
        try OnDeviceTutor.checkInput(outgoing, canvas: false, selection: false)
        let result = try await OnDeviceTutor.ask("  " + localQuestion, available: { .ready }) { text in
            XCTAssertEqual(text, localQuestion)
            return "local result"
        }
        XCTAssertEqual(result, "local result")
        for reason: OnDeviceTutor.Status in [.requiresSystem, .unsupportedDevice, .intelligenceOff, .preparing, .unsupportedLanguage, .unavailable] {
            var remoteCalls = 0
            let attempt: Task<String, Error> = TutorModelChoice.apple.route(apple: {
                Task {
                    try await OnDeviceTutor.ask(localQuestion, available: { reason }) { _ in
                        XCTFail("Unavailable model was invoked")
                        return ""
                    }
                }
            }, custom: { remoteCalls += 1; return Task { "remote" } })
            do { _ = try await attempt.value; XCTFail("Expected unavailable") }
            catch { XCTAssertEqual(error as? OnDeviceTutor.Status, reason) }
            XCTAssertEqual(remoteCalls, 0)
        }
        for (input, canvas, focus) in [
            (TutorInput(text: "photo", pages: ["fake"]), false, false),
            (outgoing, true, false), (outgoing, false, true),
            (outgoing.continuing("other provider"), false, false),
            (TutorInput(text: "draw a parabola"), false, false)
        ] {
            XCTAssertThrowsError(try OnDeviceTutor.checkInput(input, canvas: canvas, selection: focus))
        }
        let reply = TutorTurn(question: "local question", answer: "local answer", sources: [], output: nil,
                              providerID: OnDeviceTutor.providerID)
        var thread = TutorThread()
        thread.turns = [reply]
        XCTAssertTrue(thread.history(for: "custom-id").isEmpty)
        XCTAssertTrue(thread.history(for: "managed-admin-v1").isEmpty)
    }

    func testCancelledModelReplyDoesNotEscape() async {
        let task = Task {
            try await OnDeviceTutor.ask("question", available: { .ready }) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return "cancelled result"
            }
        }
        do { _ = try await task.value; XCTFail("Cancelled result escaped") }
        catch { XCTAssertTrue(error is CancellationError) }
    }

    func testScopeBalanceOnFailureAndRefusedAccess() {
        let url = URL(fileURLWithPath: "/fixture")
        var finishes = 0
        XCTAssertThrowsError(try NotebookBackup.withGrant(url, start: { _ in false }, stop: { _ in finishes += 1 }) {
            XCTFail("Unscoped access")
        })
        XCTAssertEqual(finishes, 0)
        XCTAssertThrowsError(try NotebookBackup.withGrant(url, start: { _ in true }, stop: { _ in finishes += 1 }) { () throws -> Void in
            throw DocumentError.invalid
        })
        XCTAssertEqual(finishes, 1)
    }

    @MainActor
    func testFileBackupRoundTripNeverOverwritesAndRestoresAnIndependentBook() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(root: root.appendingPathComponent("Library", isDirectory: true))
        let old = library.current
        var note = Recording()
        let audio = Data([0, 0, 0, 24]) + Data("ftypM4A ".utf8) + Data(repeating: 7, count: 256)
        note.clips = [.init(duration: 1, audio: audio)]
        var board = Board.notebook()
        board.blocks = [BoardBlock(kind: .recording, recording: note), BoardBlock(kind: .text, text: "portable")]
        let path = (0...3).map { i in
            PKStrokePoint(location: CGPoint(x: 4096 + i, y: 4096), timeOffset: Double(i) / 60,
                          size: CGSize(width: 2, height: 2), opacity: 1, force: 1, azimuth: 0, altitude: 1)
        }
        board.drawing = PKDrawing(strokes: [PKStroke(ink: PKInk(.pen, color: .blue),
            path: PKStrokePath(controlPoints: path, creationDate: Date()))])
        try old.store.save(board)
        let archive = try NotebookBackup.archive(try old.store.load())
        let date = Date(timeIntervalSince1970: 100), id = UUID()
        let url = try NotebookBackup.write(archive, to: root, title: "../Test/📓", date: date, id: id)
        XCTAssertEqual(url.deletingLastPathComponent().standardizedFileURL.path, root.standardizedFileURL.path)
        XCTAssertThrowsError(try NotebookBackup.write(Data([0]), to: root, title: "../Test/📓", date: date, id: id))
        XCTAssertEqual(try Data(contentsOf: url), archive)
        let before = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
        let retryID = UUID()
        XCTAssertThrowsError(try NotebookBackup.write(archive, to: root, title: "../Test/📓", date: date, id: retryID,
            stageWrite: { data, stage in
                try data.prefix(data.count / 2).write(to: stage)
                throw CocoaError(.fileWriteOutOfSpace)
            })) { XCTAssertEqual(($0 as? CocoaError)?.code, .fileWriteOutOfSpace) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted(), before)
        XCTAssertEqual(try Data(contentsOf: url), archive)
        let second = try NotebookBackup.write(archive, to: root, title: "../Test/📓", date: date, id: retryID)
        let retried = try NotebookBackup.read(second)
        XCTAssertEqual(retried.blocks.first?.recording, note)
        XCTAssertEqual(retried.blocks.last?.text, "portable")
        XCTAssertEqual(retried.drawing.strokes.first?.path.count, path.count)
        XCTAssertEqual(retried.pages, board.pages)
        XCTAssertNotEqual(url, second)
        let restored = try NotebookBackup.read(url)
        XCTAssertEqual(restored.blocks.first?.recording?.clips.first?.audio, audio)
        XCTAssertEqual(restored.pages, board.pages)
        try library.create(restored, title: "Restored")
        XCTAssertNotEqual(library.current.id, old.id)
        XCTAssertEqual(try library.current.store.load().blocks.first?.recording, note)
        XCTAssertEqual(try old.store.load().blocks.first?.recording, note)
        let corrupt = root.appendingPathComponent("bad.mwpk")
        try Data(archive.prefix(16)).write(to: corrupt)
        XCTAssertThrowsError(try NotebookBackup.read(corrupt))
        XCTAssertThrowsError(try NotebookBackup.read(old.store.url)) // refers to a private audio sidecar
        XCTAssertEqual(library.books.count, 2)
    }
}


extension NativeServicesTests {
    func testEmbeddingCacheKeyKeepsScopeRevisionAndOriginalUTF8Separate() {
        func key(_ scope: String, _ revision: Int, _ text: String) -> Data {
            SemanticSearch.vectorKey(scope: scope, language: "en", revision: revision, dimension: 8, text: text)
        }
        XCTAssertEqual(key("a", 1, "same"), key("a", 1, "same"))
        XCTAssertNotEqual(key("a", 1, "same"), key("b", 1, "same"))
        XCTAssertNotEqual(key("a", 1, "same"), key("a", 2, "same"))
        XCTAssertNotEqual(key("a", 1, "é"), key("a", 1, "e\u{301}"))
    }

    func testInferenceCancellationCannotReleaseAnotherOwner() async throws {
        let gate = LocalInferenceGate()
        let (active, entered) = AsyncStream<Void>.makeStream()
        let (hold, unlock) = AsyncStream<Void>.makeStream()
        defer { unlock.finish() }
        let owner = Task {
            try await LocalInferenceGate.run(.background, gate: gate) {
                entered.finish()
                for await _ in hold {}
                return 1
            }
        }
        for await _ in active {}
        let waiter = Task {
            try await LocalInferenceGate.run(.interactive, gate: gate) {
                XCTFail("Cancelled waiter must not enter")
            }
        }
        waiter.cancel()
        do { try await waiter.value; XCTFail("Expected cancellation") }
        catch is CancellationError {}
        unlock.finish()
        let first = try await owner.value
        let next = try await LocalInferenceGate.run(.interactive, gate: gate) { 2 }
        XCTAssertEqual(first, 1)
        XCTAssertEqual(next, 2)
    }
}

extension NativeServicesTests {
    @MainActor
    func testRecordingSubtitleExportHandlesLegacyCueOrderWithoutEditingTranscript() async throws {
        func exported(_ value: Recording, _ ext: String) async throws -> String {
            let url = try await VoiceFiles.export(value, ext: ext)
            defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
            return try String(contentsOf: url, encoding: .utf8)
        }
        let clip = Recording.Clip(duration: 10, audio: Data([0, 0, 0, 16] + Array("ftypM4A 0000".utf8)))
        var note = Recording(clips: [clip])
        note.transcript = [
            .init(time: 4, text: "late"), .init(time: 1, text: "raw", edited: "edited"),
            .init(time: 1, text: "same"), .init(time: 1.0004, text: "near"),
            .init(time: 10, text: "at end")
        ]
        let original = note.transcript
        XCTAssertTrue(note.valid)
        let srt = try await exported(note, "srt")
        XCTAssertEqual(srt, "1\n00:00:01,000 --> 00:00:04,000\nedited\nsame\nnear\n\n2\n00:00:04,000 --> 00:00:09,999\nlate\n\n3\n00:00:09,999 --> 00:00:10,000\nat end\n")
        let txt = try await exported(note, "txt")
        let md = try await exported(note, "md")
        XCTAssertTrue(txt.hasPrefix("00:04  late\n00:01  edited"))
        XCTAssertTrue(md.hasPrefix("**00:04**  late\n\n**00:01**  edited"))
        XCTAssertEqual(note.transcript, original)

        note.clips = [.init(duration: 0.0005, audio: clip.audio)]
        note.transcript = [.init(time: 0, text: "start"), .init(time: 0.0005, text: "end")]
        let short = try await exported(note, "srt")
        XCTAssertEqual(short, "1\n00:00:00,000 --> 00:00:00,001\nstart\nend\n")
        note.transcript = []
        let empty = try await exported(note, "srt")
        XCTAssertEqual(empty, "")
    }
}

extension NativeServicesTests {
    @MainActor
    func testProtectedSpotlightRejectsThePreviousWorkspaceAndGenerationIncludingGuestReturn() {
        let guest = Library.key("")
        let account = Library.key("synthetic-owner")
        func permits(_ source: String, _ seen: UInt64, _ shown: String, _ intended: String, _ live: UInt64) -> Bool {
            StudySpotlightProtection.owns(workspace: source, generation: seen, currentWorkspace: shown,
                                         intendedWorkspace: intended, currentGeneration: live)
        }
        XCTAssertTrue(permits(guest, 1, guest, guest, 1))
        XCTAssertFalse(permits(guest, 1, guest, account, 1))
        XCTAssertFalse(permits(guest, 1, account, account, 2))
        XCTAssertFalse(permits(guest, 1, guest, guest, 3))
        XCTAssertTrue(permits(account, 2, account, account, 2))
    }

    @MainActor
    func testLateSpotlightNotificationUsesOnlyTheLiveAuthorizedNotebookSnapshot() {
        let id = UUID()
        let oldBook = Notebook(id: id, name: "old workspace", filename: "old.mwpk",
                               directory: URL(fileURLWithPath: "/fixtures/spotlight-old"))
        var live = Notebook(id: id, name: "current workspace", filename: "current.mwpk",
                            directory: URL(fileURLWithPath: "/fixtures/spotlight-current"))
        var archived = live
        archived.id = UUID()
        archived.archived = true
        XCTAssertNil(StudySpotlightProtection.incrementalTitles(changed: id, in: [live, archived],
                    allowed: [StudyAccess.contentKey(oldBook)]))
        let allowed = [StudyAccess.contentKey(oldBook), StudyAccess.contentKey(live)]
        XCTAssertEqual(StudySpotlightProtection.incrementalTitles(changed: id, in: [live, archived],
                       allowed: Set(allowed)), [.init(id: id, title: "current workspace")])
        live.archived = true
        XCTAssertNil(StudySpotlightProtection.incrementalTitles(changed: id, in: [live], allowed: Set(allowed)))
    }

    @MainActor
    func testSpotlightGenerationOnlyRefreshDoesNotRepublishTheWidget() {
        XCTAssertTrue(StudySpotlightProtection.generationOnly(previous: 1, current: 2, inputsChanged: false))
        XCTAssertFalse(StudySpotlightProtection.generationOnly(previous: 1, current: 1, inputsChanged: false))
        XCTAssertFalse(StudySpotlightProtection.generationOnly(previous: 1, current: 2, inputsChanged: true))
    }

    @MainActor
    func testSpotlightUpgradeUsesOnlyTheNamedProtectedIndexAndRetriesOnlyItsLegacyDomain() async throws {
        let protection = StudySpotlightProtection()
        let destination = protection.index { (name: String, protection: FileProtectionType) in
            (name: name, protection: protection)
        }
        XCTAssertEqual(destination.name, "bar.miles.MilesWrite.recent.protected")
        XCTAssertEqual(destination.protection, .complete)
        XCTAssertEqual(StudySpotlightProtection.protectedDomain, "bar.miles.MilesWrite.recent.protected")
        XCTAssertNotEqual(StudySpotlightProtection.protectedDomain, "bar.miles.MilesWrite.recent")

        var removals = [[String]]()
        var protectedPublications = 0
        @MainActor func prepareThenPublish(_ index: StudySpotlightProtection, fail: Bool = false) async throws {
            try await index.prepareWrite { domains in
                removals.append(domains)
                if fail { throw CocoaError(.fileWriteNoPermission) }
            }
            protectedPublications += 1
        }
        do {
            try await prepareThenPublish(protection, fail: true)
            XCTFail("A failed legacy cleanup must not authorize a publication")
        } catch let error as CocoaError {
            XCTAssertEqual(error.code, .fileWriteNoPermission)
        }
        XCTAssertEqual(protectedPublications, 0)
        try await prepareThenPublish(protection)
        try await prepareThenPublish(protection)
        XCTAssertEqual(protectedPublications, 2)
        // Starting again after a previous version wrote a legacy entry retries
        // the same app domain; there is no persistent pass stamp.
        try await prepareThenPublish(StudySpotlightProtection())
        XCTAssertEqual(protectedPublications, 3)
        XCTAssertEqual(removals, Array(repeating: ["bar.miles.MilesWrite.recent"], count: 3))
    }

    @MainActor
    func testSpotlightUpgradeDoesNotAuthorizeCancelledWorkAfterLegacyCleanup() async throws {
        let protection = StudySpotlightProtection()
        let (entered, signal) = AsyncStream<Void>.makeStream()
        var resumeDelete: CheckedContinuation<Void, Never>?
        let stale = Task {
            try await protection.prepareWrite { domains in
                XCTAssertEqual(domains, ["bar.miles.MilesWrite.recent"])
                await withCheckedContinuation { continuation in
                    resumeDelete = continuation
                    signal.yield(())
                    signal.finish()
                }
            }
        }
        for await _ in entered { break }
        stale.cancel()
        let resume = try XCTUnwrap(resumeDelete)
        resume.resume()
        do {
            try await stale.value
            XCTFail("Cancelled permission work must not be admitted even if deletion completed")
        } catch is CancellationError {}
        // A completed deletion also cleared the old domain for the current task.
        try await protection.prepareWrite { _ in XCTFail("Repeated successful cleanup within one process") }
    }
}

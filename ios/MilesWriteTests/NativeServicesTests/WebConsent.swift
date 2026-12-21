import XCTest
import Foundation
import PencilKit
@testable import MilesWrite

extension NativeServicesTests {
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
}

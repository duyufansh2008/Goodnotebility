import XCTest
import Foundation
import PencilKit
@testable import MilesWrite

extension NativeServicesTests {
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
}

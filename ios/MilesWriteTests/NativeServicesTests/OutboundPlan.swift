import XCTest
import Foundation
import PencilKit
@testable import MilesWrite

extension NativeServicesTests {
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
}

import PencilKit
import XCTest
import UIKit
import ZIPFoundation
@testable import MilesWrite

extension AssistantTests {
    func testProviderAddressDiscoveryAndRequestPrivacy() throws {
        let key = UUID().uuidString
        for input in ["", "http://provider.invalid/api", "https://a:b@provider.invalid",
                      "https://provider.invalid/?secret=test", "https://provider.invalid/#fragment",
                      "https://provider.invalid/../private", "https://a.invalid/%2e%2e/other", "https://bad host"] {
            XCTAssertThrowsError(try TutorProvider.endpoint(input))
        }
        XCTAssertThrowsError(try TutorProvider.credential("a\r\nb"))
        XCTAssertThrowsError(try TutorProvider.credential("  "))
        let base = try TutorProvider.endpoint("https://provider.invalid/tenant/v2/chat/completions/")
        XCTAssertEqual(base.absoluteString, "https://provider.invalid/tenant/v2")
        let list = try TutorProvider.request(base: base, key: key, body: nil)
        XCTAssertEqual(list.url?.absoluteString, "https://provider.invalid/tenant/v2/models")
        XCTAssertEqual(list.httpMethod, "GET")
        XCTAssertFalse(list.httpShouldHandleCookies)
        XCTAssertNil(list.httpBody)
        XCTAssertNil(list.value(forHTTPHeaderField: "Cookie"))
        XCTAssertNil(list.value(forHTTPHeaderField: "X-Write-Subject"))
        XCTAssertNil(list.value(forHTTPHeaderField: "Origin"))
        XCTAssertEqual(list.value(forHTTPHeaderField: "Authorization"), "Bearer " + key)
        let data = Data(#"{"data":[{"id":"z"},{"id":"a"},{"id":"a"},{"id":" "},{"name":"x"}]}"#.utf8)
        XCTAssertEqual(try TutorProvider.models(data), ["a", "z"])
        XCTAssertThrowsError(try TutorProvider.models(Data(#"{"data":[]}"#.utf8)))
    }

    func testProviderRoutingSeparatesModelsAndDoesNotLeakHistory() throws {
        let key = UUID().uuidString
        let profile = try TutorProfile(endpoint: "https://provider.invalid", key: key,
                                       assistant: "my-assistant", naming: "my-namer")
        var thread = TutorThread()
        thread.turns = [TutorTurn(question: "legacy", answer: "private", sources: [], output: nil),
                        TutorTurn(question: "changed", answer: "old account", sources: [], output: nil, providerID: "before")]
        XCTAssertTrue(thread.history(for: profile.id.uuidString).isEmpty)
        thread.turns.append(TutorTurn(question: "new question", answer: "answer", sources: [], output: nil, providerID: profile.id.uuidString))
        let body: TutorJSON = ["history": thread.history(for: profile.id.uuidString), "question": "explain",
                                "threadId": "local thread", "pages": ["data:image/jpeg;base64,AAAA"],
                                "board": ["items": [["ref": 1, "name": "mock file"]]]]
        for naming in [true, false] {
            let payload = try TutorProvider.payload(profile, naming: naming, body: body)
            XCTAssertEqual(payload["model"] as? String, naming ? "my-namer" : "my-assistant")
            let request = try TutorProvider.request(base: profile.base, key: key, body: payload)
            XCTAssertEqual(request.url?.absoluteString, "https://provider.invalid/v1/chat/completions")
            let text = String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self)
            for secret in ["local thread", "legacy", "old account", key] { XCTAssertFalse(text.contains(secret)) }
            XCTAssertEqual(text.contains("new question"), !naming)
            XCTAssertEqual(text.contains("mock file"), !naming)
        }
        XCTAssertThrowsError(try TutorProvider.title("a\nb"))
        XCTAssertEqual(try TutorProvider.title("“新画板”"), "新画板")
    }

    func testUntrustedModelCannotAutoInsertOrRequestDisabledSources() throws {
        func parse(_ content: String, enabled: Bool) throws -> TutorStream {
            let bytes = try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": content]]]])
            return try TutorProvider.parse(bytes, naming: false, catalogEnabled: enabled)
        }
        let inspect = #"{"kind":"inspect","ref":1,"page":1}"#
        XCTAssertThrowsError(try parse(inspect, enabled: false))
        XCTAssertEqual(try parse(inspect, enabled: true).proposal?["kind"] as? String, "inspect")
        let suggestion = try parse(#"{"kind":"text","text":"draft","place":true}"#, enabled: false)
        XCTAssertEqual(suggestion.proposal?["place"] as? Bool, false)
        XCTAssertEqual(try parse("普通回答", enabled: false).answer, "普通回答")
    }

    func testVaultKeysSeparateGuestAndAccounts() {
        let one = TutorVault.scope(subject: "alpha", personal: true)
        let guest = TutorVault.scope(subject: "", personal: false)
        XCTAssertNotEqual(one, guest)
        XCTAssertNotEqual(one, TutorVault.scope(subject: "beta", personal: true))
        XCTAssertEqual(guest, TutorVault.scope(subject: "alpha", personal: false))
        XCTAssertFalse(one.contains("alpha"))
    }

    @MainActor
    func testPermissionAndProviderDispatchOnlySendTheApprovedFieldsToTheCurrentReceiver() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let permissions = TutorPermissions(defaults: defaults)
        let profile = try TutorProfile(endpoint: "https://provider.invalid", key: UUID().uuidString,
                                       assistant: "model", naming: "title")
        let receiver = profile.base.absoluteString
        let question: TutorJSON = ["question": "public-fixture-1", "language": "en"]
        let material: TutorJSON = ["question": "private-fixture-2", "pages": ["data:image/jpeg;base64,AAAA"],
            "board": ["items": [["kind": "recording", "name": "recording-fixture"]]]]
        var requests = [URLRequest]()
        let disclosure = TutorDisclosure.content(material, naming: false)
        XCTAssertEqual(disclosure, [.question, .materials, .transcript])
        _ = try TutorProvider.payload(profile, naming: false, body: question)
        XCTAssertTrue(requests.isEmpty)
        enum Change { case none, workspace, recipient, revoke }
        final class Context {
            var scope = "guest"
            var recipient: String
            init(_ value: String) { recipient = value }
        }
        func dispatch(_ body: TutorJSON, allow: Bool, change: Change = .none) async throws {
            let context = Context(receiver)
            let data = TutorDisclosure.content(body, naming: false)
            let verify = try await permissions.approve(data, scope: "guest", receiver: receiver, label: receiver,
                validate: {
                    guard context.scope == "guest", context.recipient == receiver else { throw CancellationError() }
                }, prompt: { _, _ in
                    switch change {
                    case .workspace: context.scope = "other"
                    case .recipient: context.recipient = "https://other.invalid"
                    case .revoke: permissions.revoke("guest")
                    case .none: break
                    }
                    return allow
                })
            _ = try await TutorProvider.respond(profile, naming: false, body: body, verify: verify, transport: { request in
                requests.append(request)
                return Data(#"{"choices":[{"message":{"role":"assistant","content":"ok"}}]}"#.utf8)
            }, update: { _ in })
        }
        do { try await dispatch(material, allow: false); XCTFail("Denied") } catch is TutorError {}
        for change in [Change.workspace, .recipient, .revoke] {
            do { try await dispatch(material, allow: true, change: change); XCTFail("Stale route") }
            catch is CancellationError {}
            XCTAssertFalse(permissions.permits(disclosure, scope: "guest", receiver: receiver))
        }
        XCTAssertTrue(requests.isEmpty)
        try await dispatch(question, allow: true)
        XCTAssertEqual(requests.count, 1)
        let sent = try XCTUnwrap(requests.first)
        XCTAssertEqual(sent.url?.host, "provider.invalid")
        let data = try XCTUnwrap(sent.httpBody)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? TutorJSON)
        let messages = try XCTUnwrap(payload["messages"] as? [TutorJSON])
        let user = try XCTUnwrap(messages.last)
        let content = String(decoding: try JSONSerialization.data(withJSONObject: user), as: UTF8.self)
        XCTAssertTrue(content.contains("public-fixture-1"))
        for token in ["recording-fixture", "data:image/", "private-fixture-2"] {
            XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(token))
        }
        permissions.revoke("guest")
        do { try await dispatch(question, allow: false); XCTFail("Revoked") } catch is TutorError {}
        XCTAssertEqual(requests.count, 1)
    }
}

extension AssistantTests {
    @MainActor
    func testIncrementalConsentExplainsTheCurrentTransferWithoutExpandingTheGrant() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let permissions = TutorPermissions(defaults: defaults)
        let scope = "sample", receiver = "managed:miles.bar:to-tokens:v1"
        let label = TutorRoute.managedRecipient
        let earlier: TutorDisclosure = [.materials, .history]
        try await permissions.authorize(earlier, scope: scope, receiver: receiver, label: label,
                                        validate: {}, prompt: { _, _ in true })
        let data = TutorDisclosure.content(["pages": ["private-example"], "context": "private-example"], naming: true)
        var prompts = 0
        func attempt(_ allow: Bool) async throws {
            try await permissions.authorize(data, scope: scope, receiver: receiver, label: label, validate: {},
                prompt: { destination, adding in
                    prompts += 1
                    XCTAssertEqual(adding, .naming)
                    let message = data.consentMessage(destination: destination, adding: adding)
                    XCTAssertTrue(message.contains("miles.bar → To-Tokens"))
                    XCTAssertTrue(message.contains(TutorDisclosure.naming.message))
                    XCTAssertTrue(message.contains(TutorDisclosure.materials.message))
                    XCTAssertFalse(message.contains(TutorDisclosure.history.message))
                    XCTAssertFalse(message.contains("private-example"))
                    return allow
                })
        }
        do { try await attempt(false); XCTFail("Declining the expanded request must block dispatch") }
        catch is TutorError {}
        XCTAssertTrue(permissions.permits(earlier, scope: scope, receiver: receiver))
        XCTAssertFalse(permissions.permits(data, scope: scope, receiver: receiver))
        try await attempt(true)
        try await attempt(false)
        XCTAssertEqual(prompts, 2)
        XCTAssertFalse(permissions.permits(.transcript, scope: scope, receiver: receiver))
        XCTAssertFalse(permissions.permits(data, scope: scope, receiver: "https://provider.invalid"))
        permissions.revoke(scope)
        XCTAssertFalse(permissions.permits(data, scope: scope, receiver: receiver))

        let external = "https://provider.invalid"
        let transcript = TutorDisclosure.transcript.consentMessage(destination: external, adding: .transcript)
        XCTAssertTrue(transcript.contains(external))
        XCTAssertTrue(transcript.contains(TutorDisclosure.transcript.message))
        XCTAssertFalse(transcript.contains(label))
        XCTAssertFalse(transcript.contains(TutorDisclosure.question.message))
    }

    func testEveryConsentMessageHasTranslatedScopeAndPurpose() throws {
        let keys = [
            "建议笔记名称", "整理录音要点", "回答问题或协助编辑", "本次发送：%@",
            "新增授权：%@\n本次还会发送（已授权）：%@",
            "接收方：%@\n用途：%@\n%@\n\n本空间会记住对此接收方的授权，可在「AI 模型」撤回。"
        ]
        for locale in ["en", "zh-Hant"] {
            let folder = try XCTUnwrap(Bundle.main.path(forResource: locale, ofType: "lproj"))
            let bundle = try XCTUnwrap(Bundle(path: folder))
            for key in keys {
                XCTAssertNotEqual(bundle.localizedString(forKey: key, value: "NOT_TRANSLATED", table: "Assistant"),
                                  "NOT_TRANSLATED", "\(locale) \(key)")
            }
        }
    }
}

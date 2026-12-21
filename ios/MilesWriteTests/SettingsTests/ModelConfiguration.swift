import XCTest
import SwiftUI
@testable import MilesWrite

extension SettingsTests {
    @MainActor
    func testExplicitWebRejectionReplacesLastSuccessWithoutGrantingPermissionOrErasingChatSettings() async throws {
        typealias Evidence = TutorModelSettings.WebEvidence
        let profile = try TutorProfile(endpoint: "https://setup.example.com/v1", key: "synthetic-search-key",
                                       assistant: "test-tutor", naming: "test-tutor")
        // Round-trip through the actual vault representation, but never touch a real keychain or origin.
        var stored = Data()
        let store: (TutorProfile) throws -> Void = { stored = try JSONEncoder().encode($0.checked()) }
        XCTAssertTrue(try Evidence.record(.responses, for: profile, persist: store))
        let off = try JSONDecoder().decode(TutorProfile.self, from: stored)
        XCTAssertEqual(Evidence(access: off.searchAccess, allowed: false), .verifiedButOff)
        let result = try await Self.definitiveWebRejection(for: off)
        XCTAssertEqual(result, .unsupported)
        XCTAssertFalse(try Evidence.record(result, for: off, persist: store))
        let reopened = try JSONDecoder().decode(TutorProfile.self, from: stored)
        XCTAssertEqual(Evidence(access: reopened.searchAccess, allowed: false), .unsupported)
        XCTAssertFalse(TutorRelayWeb.ready(reopened))
        XCTAssertEqual(reopened.id, profile.id)
        XCTAssertEqual(reopened.assistant, profile.assistant)
        XCTAssertEqual(reopened.base, profile.base)
        let prior = stored
        XCTAssertFalse(try Evidence.record(.unverified, for: off, persist: store))
        XCTAssertEqual(stored, prior)
    }

    /// Build the fake transport where the nonisolated verifier consumes it, rather than
    /// sending an implicitly main-actor-isolated test closure across the isolation boundary.
    private nonisolated static func definitiveWebRejection(for profile: TutorProfile) async throws -> TutorRelayWeb.Verification {
        let rejection = Data(#"{"error":{"code":"unsupported_value","param":"tools[0].type","message":"web_search not supported"}}"#.utf8)
        return try await TutorRelayWeb.verify(profile, exchange: { _ in .init(status: 400, content: rejection) })
    }

    @MainActor
    func testSavedSearchStatusSeparatesKnownCapabilityFromUserPermission() {
        typealias Evidence = TutorModelSettings.WebEvidence
        XCTAssertEqual(Evidence(access: nil, allowed: true), .unverified)
        XCTAssertEqual(Evidence(access: .init(enabled: true, verification: .unverified), allowed: true), .unverified)
        XCTAssertEqual(Evidence(access: .init(enabled: false, verification: .unsupported), allowed: false), .unsupported)
        for verified: TutorRelayWeb.Verification in [.responses, .preview] {
            XCTAssertEqual(Evidence(access: .init(enabled: false, verification: verified), allowed: true), .verifiedButOff)
            XCTAssertEqual(Evidence(access: .init(enabled: true, verification: verified), allowed: false), .verifiedButOff)
            XCTAssertEqual(Evidence(access: .init(enabled: true, verification: verified), allowed: true), .enabled)
        }
    }

    @MainActor
    func testTutorModelSetupRequiresAnActualPlainTextReplyAndOnlySendsTheFixedSample() async throws {
        let profile = try TutorProfile(endpoint: "https://setup.invalid/v1", key: "synthetic-setup-key",
                                       assistant: "test-tutor", naming: "test-tutor")
        let revision = UUID()
        var checks = 0, exchanges = 0
        let proof = try await TutorModelSettings.TextProof.check(profile, revision: revision, validate: { checks += 1 }) { sample in
            exchanges += 1
            // Inspect the real wire envelope, then feed a synthetic provider response through the real parser.
            let wire = try TutorProvider.payload(profile, naming: false, body: sample)
            XCTAssertEqual(Set(wire.keys), ["model", "messages", "stream"])
            XCTAssertEqual(wire["model"] as? String, "test-tutor")
            let messages = try XCTUnwrap(wire["messages"] as? [TutorJSON])
            XCTAssertEqual(messages.compactMap { $0["role"] as? String }, ["system", "user"])
            XCTAssertEqual(messages.last?["content"] as? String, "Reply with only OK.")
            let reply = Data(#"{"choices":[{"finish_reason":"stop","message":{"role":"assistant","content":"OK"}}]}"#.utf8)
            return try TutorProvider.parse(reply, naming: false, catalogEnabled: false)
        }
        let verified = try XCTUnwrap(proof)
        XCTAssertEqual(verified.revision, revision)
        XCTAssertEqual(verified.receiver, profile.base)
        XCTAssertEqual(verified.model, profile.assistant)
        XCTAssertEqual(verified.keyDigest, TutorModelSettings.TextProof.digest(profile.token))
        XCTAssertNil(profile.searchAccess, "A plain-text check cannot grant web search.")
        XCTAssertEqual(checks, 2)
        XCTAssertEqual(exchanges, 1)

        let toolOnly = try await TutorModelSettings.TextProof.check(profile, revision: revision, validate: {}) { _ in
            try TutorStream.external(text: "a tool was proposed", proposal: ["kind": "inspect"])
        }
        XCTAssertNil(toolOnly, "Never publish a proposed tool call as proof of ordinary chat.")
    }

    @MainActor
    func testTutorModelSetupDiscardsAnOtherwiseValidReplyAfterRevocation() async throws {
        let profile = try TutorProfile(endpoint: "https://setup.invalid/v1", key: "synthetic-setup-key",
                                       assistant: "test-tutor", naming: "test-tutor")
        var permitted = true, calls = 0
        let validate: @MainActor () throws -> Void = {
            if !permitted { throw CancellationError() }
        }
        do {
            _ = try await TutorModelSettings.TextProof.check(profile, revision: UUID(), validate: validate) { _ in
                calls += 1
                permitted = false
                return try TutorStream.external(text: "OK")
            }
            XCTFail("A response arriving after the settings context changed must not change its status.")
        } catch is CancellationError {}
        XCTAssertEqual(calls, 1)
        do {
            _ = try await TutorModelSettings.TextProof.check(profile, revision: UUID(), validate: validate) { _ in
                calls += 1
                return try TutorStream.external(text: "OK")
            }
            XCTFail("A revoked context must never dispatch the probe.")
        } catch is CancellationError {}
        XCTAssertEqual(calls, 1)
    }

    func testCoreMLOnlyAcceptsExistingShortLinePadding() {
        XCTAssertFalse(PaddleSearch.canUseCoreML(width: 0))
        XCTAssertTrue(PaddleSearch.canUseCoreML(width: 1))
        XCTAssertTrue(PaddleSearch.canUseCoreML(width: 320))
        XCTAssertFalse(PaddleSearch.canUseCoreML(width: 321))
        XCTAssertFalse(PaddleSearch.canUseCoreML(width: 1280))
    }

    @MainActor
    func testTutorCaptureRejectsTransientViewportAndAllowsSignedCoordinates() {
        XCTAssertFalse(CanvasController.canCapture(.zero))
        XCTAssertFalse(CanvasController.canCapture(.null))
        XCTAssertFalse(CanvasController.canCapture(.infinite))
        XCTAssertFalse(CanvasController.canCapture(CGRect(x: CGFloat.nan, y: 0, width: 400, height: 500)))
        XCTAssertTrue(CanvasController.canCapture(CGRect(x: -1400, y: -800, width: 400, height: 500)))
    }

    func testTutorLocalizedActionsAndConfirmation() throws {
        let controls = ["画板预览", "将修改红框内的原稿", "确认修改原稿？", "确认修改", "取消",
                        "应用到画板", "应用到这一步", "上一步", "下一步", "放弃", "定位", "朗读这一步",
                        "助教偏好", "撤销助教操作", "加宽助教", "收起助教", "恢复宽度",
                        "本机语音输入", "数学与经济学作图", "AI 整理草图"]
        let keys = controls + TutorStep.Action.allCases.map(\.titleKey)
        for code in ["en", "zh-Hant"] {
            let path = try XCTUnwrap(Bundle.main.path(forResource:code,ofType:"lproj"))
            let locale = try XCTUnwrap(Bundle(path:path))
            for key in keys {
                let value = locale.localizedString(forKey:key,value:"NOT_TRANSLATED",table:nil)
                XCTAssertNotEqual(value,"NOT_TRANSLATED","\(code) missing \(key)")
                XCTAssertFalse(value.isEmpty)
            }
        }
        var turn = TutorTurn(question:"",answer:"",sources:[],output:nil)
        turn.nativeReport = "old language"
        XCTAssertEqual(turn.localizedReport,"old language")
        turn.nativeSteps = [TutorStep(action:.highlight,target:"selection")]
        XCTAssertEqual(turn.localizedReport,TutorStep.Action.highlight.title)
    }
}

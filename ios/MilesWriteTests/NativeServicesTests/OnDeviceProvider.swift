import XCTest
import Foundation
import PencilKit
@testable import MilesWrite

extension NativeServicesTests {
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

import XCTest
import Foundation
@testable import MilesWrite

final class NativeServicesTests: XCTestCase {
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
        board.blocks = [BoardBlock(kind: .recording, recording: note)]
        try old.store.save(board)
        let archive = try NotebookBackup.archive(try old.store.load())
        let date = Date(timeIntervalSince1970: 100), id = UUID()
        let url = try NotebookBackup.write(archive, to: root, title: "../Test/📓", date: date, id: id)
        XCTAssertEqual(url.deletingLastPathComponent().standardizedFileURL.path, root.standardizedFileURL.path)
        XCTAssertThrowsError(try NotebookBackup.write(Data([0]), to: root, title: "../Test/📓", date: date, id: id))
        XCTAssertEqual(try Data(contentsOf: url), archive)
        let second = try NotebookBackup.write(archive, to: root, title: "../Test/📓", date: date)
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

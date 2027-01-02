import Foundation
import XCTest
@testable import MilesWrite

private final class JournalScopeLoginStub: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, url.path == "/write/api/admin-session", request.httpMethod == "POST",
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                             headerFields: ["Content-Type": "application/json"]) else {
            XCTFail("Local history must not call an external service")
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let payload = Data(#"{"role":"user","subject":"\#(UUID().uuidString)","drive":false}"#.utf8)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: payload)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
final class JournalTutorHistoryScopeTests: XCTestCase {
    func testCrossNotebookJournalReadsTheSameHistoryAsTutorInEachActiveSpace() async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let library = Library(root: directory)
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.protocolClasses = [JournalScopeLoginStub.self]
        let account = CloudAccount(configuration: config, stateDirectory: directory)
        var archives: [URL] = []
        defer {
            account.session.invalidateAndCancel()
            try? FileManager.default.removeItem(at: directory)
            for url in archives {
                try? FileManager.default.removeItem(at: url)
                try? FileManager.default.removeItem(at: url.appendingPathExtension("turns"))
            }
        }

        func attach() {
            account.configureSync(id: library.current.id, title: library.current.name, library: library,
                                  save: { true }) { XCTFail("History does not export a notebook"); return Data() }
        }
        func current() -> JournalTutorHistoryScope? {
            JournalTutorHistoryScope.current(account: account, library: library)
        }
        // Record through the normal Tutor conversation writer, using exactly
        // the board key supplied by DeskTutor, not a separate archive format.
        func record(_ answer: String, boardID: String) throws -> UUID {
            let conversations = TutorConversations()
            let turn = TutorTurn(question: "Fixture", answer: answer, sources: [], output: nil)
            let archive = TutorThread.location(boardID)
            archives.append(archive)
            try conversations.append(turn, boardID: boardID)
            return turn.id
        }
        func tutorKey(_ book: Notebook) -> String {
            (account.inAccountWorkspace ? account.subject : "") + ":" + book.id.uuidString
        }

        attach()
        let guest = library.current
        let guestKey = tutorKey(guest)
        let guestTurn = try record("guest answer", boardID: guestKey)
        let guestScope = try XCTUnwrap(current())
        let offline = try await guestScope.read(current: current)
        XCTAssertEqual(offline.histories[guest.id]?.first?.turns.first?.id, guestTurn)
        XCTAssertNil(offline.failure)

        try await account.admin("fixture", "mock")
        XCTAssertTrue(account.inAccountWorkspace)
        let ownerA = account.subject
        attach()
        let privateA = library.current
        let keyA = tutorKey(privateA)
        let turnA = try record("private A", boardID: keyA)
        // Synthetic stale/incorrect-owner archive at precisely the previously
        // used key for the guest book. It must never be read in local space.
        _ = try record("wrong space", boardID: ownerA + ":" + guest.id.uuidString)
        let scopeA = try XCTUnwrap(current())
        let personal = try await scopeA.read(current: current)
        XCTAssertEqual(personal.histories[privateA.id]?.first?.turns.first?.id, turnA)
        XCTAssertNil(personal.histories[guest.id])

        try account.changeWorkspace(guest: true)
        XCTAssertEqual(account.subject, ownerA, "Remains signed in while reading local notes")
        XCTAssertTrue(account.visitingGuest)
        attach()
        let visiting = try XCTUnwrap(current())
        let local = try await visiting.read(current: current)
        XCTAssertEqual(local.histories[guest.id]?.first?.turns.first?.id, guestTurn)
        XCTAssertEqual(local.histories[guest.id]?.first?.turns.first?.answer, "guest answer")
        XCTAssertNil(local.histories[privateA.id])
        XCTAssertNotEqual(visiting, guestScope, "A new visit must not reuse an older sheet")
        do {
            _ = try await scopeA.read(current: current) { _ in
                XCTFail("A stale account must not read its archive")
                return []
            }
            XCTFail("An obsolete history must be rejected")
        } catch is CancellationError {}

        // The same physical device can later switch to another account.
        try await account.admin("another-fixture", "mock")
        XCTAssertNotEqual(account.subject, ownerA)
        XCTAssertTrue(account.inAccountWorkspace)
        attach()
        let privateB = library.current
        let keyB = tutorKey(privateB)
        let turnB = try record("private B", boardID: keyB)
        let scopeB = try XCTUnwrap(current())
        let second = try await scopeB.read(current: current)
        XCTAssertEqual(second.histories[privateB.id]?.first?.turns.first?.id, turnB)
        XCTAssertNil(second.histories[privateA.id])
        XCTAssertNil(second.histories[guest.id])
        // The original archives were neither rewritten nor migrated.
        XCTAssertEqual(try TutorThread.load(guestKey).first?.turns.first?.id, guestTurn)
        XCTAssertEqual(try TutorThread.load(keyA).first?.turns.first?.id, turnA)
        XCTAssertEqual(try TutorThread.load(keyB).first?.turns.first?.id, turnB)
    }

    func testBlockedSwitchNeverFallsBackToAnotherOwnersHistoryAndOldReadCannotPublish() async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let library = Library(root: directory)
        let account = CloudAccount(configuration: .ephemeral, stateDirectory: directory)
        defer {
            account.session.invalidateAndCancel()
            try? FileManager.default.removeItem(at: directory)
        }
        try library.create(Board(), title: "Two")
        let fixture = try XCTUnwrap(library.books.first(where: { $0.id != library.current.id }))
        try library.archive(fixture)
        var save = true
        account.configureSync(id: library.current.id, title: library.current.name, library: library,
                              save: { save }) { Data() }
        func current() -> JournalTutorHistoryScope? {
            JournalTutorHistoryScope.current(account: account, library: library)
        }
        let scope = try XCTUnwrap(current())
        XCTAssertEqual(scope.notebooks.map(\.id), [library.current.id], "Archived notebooks stay excluded")
        var reads: [String] = []
        do {
            _ = try await scope.read(current: current) { id in
                reads.append(id)
                // Simulate a failed switch holding the old library in memory
                // while its previous scope is no longer authorized to read.
                try library.activate(subject: "fixture-locked")
                save = false
                XCTAssertThrowsError(try account.changeWorkspace(guest: true))
                XCTAssertTrue(account.workspaceLocked)
                XCTAssertNil(current())
                return [TutorThread(turns: [TutorTurn(question: "fixture", answer: "stale", sources: [], output: nil)])]
            }
            XCTFail("An old result was returned after ownership changed inside the read")
        } catch is CancellationError {}
        XCTAssertEqual(reads, [":" + scope.notebooks[0].id.uuidString])
        save = true
        // Rebind the synthetic editor after the test-only activation.
        account.configureSync(id: library.current.id, title: library.current.name, library: library,
                              save: { save }) { Data() }
        let restored = try XCTUnwrap(current())
        XCTAssertNotEqual(restored, scope)
        var validReads: [String] = []
        _ = try await restored.read(current: current) { id in
            validReads.append(id)
            return []
        }
        XCTAssertEqual(validReads, [":" + restored.notebooks[0].id.uuidString])
    }

    func testCancellationDoesNotLoadASecondNotebook() async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let library = Library(root: directory)
        let account = CloudAccount(configuration: .ephemeral, stateDirectory: directory)
        defer {
            account.session.invalidateAndCancel()
            try? FileManager.default.removeItem(at: directory)
        }
        try library.create(Board(), title: "Second")
        account.configureSync(id: library.current.id, title: library.current.name, library: library,
                              save: { true }) { Data() }
        let scope = try XCTUnwrap(JournalTutorHistoryScope.current(account: account, library: library))
        XCTAssertEqual(scope.notebooks.count, 2)
        var reads = 0
        let operation = Task { @MainActor in
            do {
                _ = try await scope.read(current: {
                    JournalTutorHistoryScope.current(account: account, library: library)
                }, load: { _ in
                    reads += 1
                    withUnsafeCurrentTask { $0?.cancel() }
                    return []
                })
                XCTFail("Cancelled task returned a snapshot")
            } catch is CancellationError {}
            catch { XCTFail("Unexpected cancellation error: \(error)") }
        }
        await operation.value
        XCTAssertEqual(reads, 1)
    }
}

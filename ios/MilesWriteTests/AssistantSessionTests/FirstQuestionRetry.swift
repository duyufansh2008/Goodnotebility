import XCTest
@testable import MilesWrite

extension AssistantSessionTests {
    @MainActor
    func testFailedFirstQuestionReopensWithoutSendingOrCreatingEmptyHistory() async throws {
        let fixture = FirstQuestionFixture()
        defer { fixture.cleanUp() }
        let transport = FirstQuestionTransport()
        let retry: TutorInput
        do {
            let conversations = TutorConversations()
            try conversations.restore(fixture.board)
            let request = TutorRequestState()
            let plan = fixture.plan(fixture.owner(conversations.current.id))
            let sent = conversations.freezeOrdinary(fixture.question, plan: plan, source: fixture.source)
            guard request.begin(sent) else { return XCTFail("Failed to begin the first question") }
            let (failed, signal) = AsyncStream<Void>.makeStream()
            request.start("first", active: { true }, action: {
                defer { signal.finish() }
                _ = try transport.send(sent)
            }, failed: { error in
                XCTAssertEqual((error as? URLError)?.code, .notConnectedToInternet)
            })
            for await _ in failed {}
            retry = try XCTUnwrap(request.retry)
            XCTAssertTrue(retry.permitsRetry(plan, source: fixture.source))
            XCTAssertNil(request.cancel(hasDraft: false))
            TutorDraftCache.put(nil, boardID: fixture.board, routedRetry: request.retry)
        }

        XCTAssertEqual(transport.requests, [retry])
        let reopened = TutorConversations()
        let second = TutorRequestState()
        try reopened.restore(fixture.board)
        let cached = try XCTUnwrap(TutorDraftCache.takeState(fixture.board))
        reopened.restoreFirstQuestion(cached.routedRetry) { fixture.owner($0) }
        second.restoreRetry(cached.routedRetry)
        XCTAssertNil(second.pending)
        XCTAssertFalse(second.isRunning)
        XCTAssertTrue(reopened.history.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: TutorThread.location(fixture.board).path))
        let restored = try XCTUnwrap(second.retry)
        XCTAssertEqual(restored, retry)
        XCTAssertEqual(transport.requests, [retry])
        let plan = fixture.plan(fixture.owner(reopened.current.id))
        guard restored.permitsRetry(plan, source: fixture.source), second.begin(restored) else {
            return XCTFail("The original ordinary retry must be available after reopening")
        }
        XCTAssertFalse(second.begin(restored))
        let (finished, signal) = AsyncStream<Void>.makeStream()
        second.start("retry", active: { true }, action: {
            defer { signal.finish() }
            let turn = try transport.send(restored)
            second.complete(turn.id)
            try reopened.append(turn, boardID: fixture.board)
        }, failed: { error in XCTFail("Unexpected failure: \(error)") })
        for await _ in finished {}
        XCTAssertEqual(transport.requests, [retry, retry])
        XCTAssertNil(second.retry)
        let persisted = try TutorThread.load(fixture.board)
        XCTAssertEqual(persisted.map(\.id), [plan.identity.thread])
        XCTAssertEqual(persisted.first?.turns.map(\.id), [retry.id])
        XCTAssertEqual(persisted.first?.turns.first?.answer, "answer")
    }

    @MainActor
    func testFirstQuestionCannotReviveChangedIdentityMaterialsOrDeletedHistory() throws {
        let fixture = FirstQuestionFixture()
        defer { fixture.cleanUp() }
        let original = TutorConversations()
        let id = original.current.id
        let owner = fixture.owner(id)
        let plan = fixture.plan(owner)
        let retry = original.freezeOrdinary(fixture.question, plan: plan, source: fixture.source)
        for changed in [fixture.owner(id, generation: 2), fixture.owner(id, book: UUID()),
                        fixture.owner(id, revision: "other"), fixture.owner(id, epoch: "revoked"),
                        fixture.owner(id, target: .apple)] {
            let reopened = TutorConversations()
            reopened.restoreFirstQuestion(retry) { _ in changed }
            XCTAssertNotEqual(reopened.current.id, id)
            XCTAssertFalse(retry.permitsRetry(fixture.plan(changed), source: fixture.source))
        }
        XCTAssertTrue(owner.permitsLocalQuestionRecovery(in: fixture.owner(UUID(), epoch: "revoked")))
        XCTAssertFalse(retry.permitsRetry(plan, source: nil))
        XCTAssertFalse(retry.permitsRetry(plan, source: .init(canvas: "other", revision: 1, viewport: .zero)))
        XCTAssertFalse(retry.permitsRetry(plan, source: .init(canvas: "canvas", revision: 2, viewport: .zero)))
        XCTAssertFalse(retry.permitsRetry(plan, source: .init(canvas: "canvas", revision: 1, viewport: nil)))
        XCTAssertFalse(retry.permitsRetry(fixture.plan(owner, includeBoard: false), source: fixture.source))

        let newer = TutorConversations()
        let turn = TutorTurn(question: "saved", answer: "kept", sources: [], output: nil)
        try newer.append(turn, boardID: fixture.board)
        let savedID = newer.current.id
        let followUp = newer.freezeOrdinary(fixture.question, plan: fixture.plan(fixture.owner(savedID)),
                                            source: fixture.source)
        let reopened = TutorConversations()
        try reopened.restore(fixture.board)
        reopened.restoreFirstQuestion(retry) { fixture.owner($0) }
        XCTAssertEqual(reopened.current.id, savedID)
        XCTAssertEqual(reopened.current.turns.map(\.id), [turn.id])
        XCTAssertTrue(followUp.permitsRetry(fixture.plan(fixture.owner(savedID)), source: fixture.source))
        try TutorThread.persist([], boardID: fixture.board)
        try reopened.restore(fixture.board)
        reopened.restoreFirstQuestion(followUp) { fixture.owner($0) }
        XCTAssertNotEqual(reopened.current.id, savedID)
    }
}

@MainActor
private final class FirstQuestionTransport {
    private(set) var requests: [TutorInput] = []

    func send(_ input: TutorInput) throws -> TutorTurn {
        requests.append(input)
        if requests.count == 1 { throw URLError(.notConnectedToInternet) }
        return TutorTurn(id: input.id, question: input.question, answer: "answer", sources: [], output: nil)
    }
}

@MainActor
private struct FirstQuestionFixture {
    let board = UUID().uuidString
    let book = UUID()
    let question = TutorInput(text: "Explain this paragraph")
    let source = TutorInput.FirstQuestionSource(canvas: "canvas", revision: 1, viewport: .zero)

    func owner(_ thread: UUID, generation: UInt64 = 1, book: UUID? = nil, revision: String = "initial",
               epoch: String = "allowed", target: TutorSendPlan.Target = .managed) -> TutorSendPlan.Identity {
        .init(workspace: "guest", book: book ?? self.book, thread: thread, board: board,
              scope: "test", generation: generation, revision: revision, permissionEpoch: epoch, target: target)
    }

    func plan(_ owner: TutorSendPlan.Identity, includeBoard: Bool = true) -> TutorSendPlan {
        .init(identity: owner, access: .init(target: owner.target), input: question, forced: false, canvas: false,
              privateContext: false, pendingEdit: false, selection: nil, selectedObject: nil, hasAttachment: false,
              pinned: false, textOnly: false, includeBoard: includeBoard, inspect: false, includeHistory: true,
              includeMemory: true, permitsPublicRoute: false)
    }

    func cleanUp() {
        _ = TutorDraftCache.takeState(board)
        let url = TutorThread.location(board)
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: url.appendingPathExtension("turns"))
    }
}

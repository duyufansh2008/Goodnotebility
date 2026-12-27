import PencilKit
import SQLite3
import UIKit
import XCTest
@testable import MilesWrite

extension TutorPracticeTests {
    @MainActor
    func testUnratedReviewDraftReopensTypedTextAndInkPrivatelyAndOnlyOnThatCard() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = TutorMistakeStore(root: root)
        let first = TutorMistake(id: UUID(), book: UUID(), bounds: nil, prompt: "3 × 5", reason: "", solution: "15")
        let second = TutorMistake(id: UUID(), book: first.book, bounds: nil, prompt: "4 × 7", reason: "", solution: "28")
        for scope in ["student", "another-student", ""] {
            try await store.change(scope, previous: nil, new: first)
        }
        try await store.change("student", previous: nil, new: second)
        let storedFirst = try await store.detail("student", id: first.id)
        let original = try XCTUnwrap(storedFirst)
        let (ticket, blank) = try await store.openReviewDraft("student", card: original)
        XCTAssertNil(blank)
        let points = (0..<4).map {
            PKStrokePoint(location: CGPoint(x: 30 + CGFloat($0) * 9, y: 66), timeOffset: Double($0) / 60,
                          size: CGSize(width: 4, height: 4), opacity: 1, force: 1, azimuth: 0, altitude: 1)
        }
        let stroke = PKStroke(ink: PKInk(.pen, color: .black),
                              path: PKStrokePath(controlPoints: points, creationDate: Date(timeIntervalSince1970: 300)))
        let ink = PKDrawing(strokes: [stroke]).dataRepresentation()
        let privateWork = QuestionReviewDraft(answer: "5 + 5 + 5", ink: ink)
        let oldWork = QuestionReviewDraft(answer: "first incomplete line", ink: nil)
        try await store.saveReviewDraft(privateWork, ticket: ticket, sequence: 2)
        try await store.saveReviewDraft(oldWork, ticket: ticket, sequence: 1)
        await store.closeReviewDraft(ticket)

        let reopened = TutorMistakeStore(root: root)
        let (resumed, recovered) = try await reopened.openReviewDraft("student", card: original)
        XCTAssertEqual(recovered, privateWork)
        XCTAssertEqual(try PKDrawing(data: XCTUnwrap(recovered?.ink)).strokes.count, 1)
        let otherCard = try await reopened.detail("student", id: second.id)
        let (_, other) = try await reopened.openReviewDraft("student", card: XCTUnwrap(otherCard))
        XCTAssertNil(other)
        for scope in ["another-student", ""] {
            let copy = try await reopened.detail(scope, id: first.id)
            let (_, hidden) = try await reopened.openReviewDraft(scope, card: XCTUnwrap(copy))
            XCTAssertNil(hidden)
        }
        let currentRecord = try await reopened.detail("student", id: first.id)
        XCTAssertEqual(currentRecord, original)
        let tiles = try await reopened.previews("student")
        XCTAssertTrue(tiles.allSatisfy { $0.attempt.isEmpty && $0.attempts == nil })
        XCTAssertFalse(original.variant.contains(privateWork.answer))
        XCTAssertEqual(original.reviews, 0)
        XCTAssertNil(original.attempts)
        let denied = QuestionReviewDraft(answer: "", ink: nil)
        try await reopened.saveReviewDraft(denied, ticket: resumed, sequence: 2)
        try await reopened.saveReviewDraft(privateWork, ticket: resumed, sequence: 1)
        await reopened.closeReviewDraft(resumed)
        let finalStore = TutorMistakeStore(root: root)
        let (_, cleared) = try await finalStore.openReviewDraft("student", card: original)
        XCTAssertNil(cleared, "Clearing and reopening must not revive a prior queued write")
    }

    @MainActor
    func testClearHandwritingCanOnlyRestoreOntoAnEmptyAnswerInItsOwnLiveReviewSession() throws {
        let access = QuestionReviewAccess()
        let session = UUID(), card = UUID()
        func ticket(_ id: UUID, sessionID: UUID, access: QuestionReviewAccess) -> QuestionReviewTicket {
            .init(route: .init(workspace: "student", card: id), revision: "v1", session: sessionID, access: access)
        }
        let owner = ticket(card, sessionID: session, access: access)
        let points = (0..<4).map {
            PKStrokePoint(location: CGPoint(x: 15 + 6 * CGFloat($0), y: 20), timeOffset: Double($0) / 60,
                          size: CGSize(width: 4, height: 4), opacity: 1, force: 1, azimuth: 0, altitude: 1)
        }
        let ink = PKDrawing(strokes: [PKStroke(ink: PKInk(.pen, color: .blue),
            path: PKStrokePath(controlPoints: points, creationDate: Date(timeIntervalSince1970: 60)))])
        let blank = PKDrawing()
        XCTAssertNil(QuestionReviewInkClear(drawing: blank, ticket: owner))
        let undo = try XCTUnwrap(QuestionReviewInkClear(drawing: ink, ticket: owner))
        let restored = try XCTUnwrap(undo.restore(over: blank, ticket: owner))
        XCTAssertEqual(restored.dataRepresentation(), ink.dataRepresentation())
        XCTAssertNil(undo.restore(over: ink, ticket: owner), "Never overwrite handwriting added since clearing")
        XCTAssertNil(undo.restore(over: blank, ticket: ticket(UUID(), sessionID: session, access: access)))
        XCTAssertNil(undo.restore(over: blank, ticket: ticket(card, sessionID: UUID(), access: access)))
        XCTAssertNil(undo.restore(over: blank, ticket: ticket(card, sessionID: session, access: QuestionReviewAccess())))
        access.revoke()
        XCTAssertNil(undo.restore(over: blank, ticket: owner))
        XCTAssertNil(QuestionReviewInkClear(drawing: ink, ticket: owner))
    }

    @MainActor
    func testReviewInputDoesNotCheckpointAnActiveOrEndedButUncommittedPencilStroke() {
        let input = QuestionReviewInput()
        XCTAssertTrue(input.canCheckpoint)
        input.beganInk(strokeCount: 0)
        XCTAssertTrue(input.usingInk)
        XCTAssertFalse(input.canLeaveWithPreviousDraft)
        input.inkChanged(strokeCount: 1)
        XCTAssertFalse(input.canCheckpoint, "An early update while drawing is not a finished stroke")
        input.endedInk()
        XCTAssertFalse(input.usingInk)
        XCTAssertFalse(input.canCheckpoint, "Pen-up is not PencilKit's final drawing update")
        XCTAssertTrue(input.canLeaveWithPreviousDraft)
        input.inkChanged(strokeCount: 1)
        XCTAssertTrue(input.canCheckpoint, "A real update after pen-up allows the ordinary save")
        XCTAssertFalse(input.canLeaveWithPreviousDraft)
    }

    @MainActor
    func testReviewInputPreservesASafeExitWhenNoDrawingChangeArrivesAndIgnoresAnEarlierStroke() {
        let input = QuestionReviewInput()
        input.beganInk(strokeCount: 0)
        input.endedInk()
        XCTAssertFalse(input.canCheckpoint)
        XCTAssertTrue(input.canLeaveWithPreviousDraft, "A no-change gesture must not leave the student stuck")

        input.beganInk(strokeCount: 0)
        input.endedInk()
        input.inkChanged(strokeCount: 1)
        XCTAssertTrue(input.canCheckpoint, "A single real stroke after a no-op must be sufficient")

        input.beganInk(strokeCount: 1)
        input.inkChanged(strokeCount: 2)
        input.endedInk()
        input.beganInk(strokeCount: 2)
        input.inkChanged(strokeCount: 2)
        XCTAssertFalse(input.canCheckpoint)
        XCTAssertFalse(input.canLeaveWithPreviousDraft)
        input.endedInk()
        input.inkChanged(strokeCount: 2)
        XCTAssertFalse(input.canCheckpoint, "Updates that haven't added this stroke cannot confirm it")
        XCTAssertTrue(input.canLeaveWithPreviousDraft)
        input.inkChanged(strokeCount: 3)
        XCTAssertTrue(input.canCheckpoint)

        input.beganInk(strokeCount: 3)
        input.cancelledInk()
        input.endedInk()
        XCTAssertTrue(input.canCheckpoint, "Native cancellation must not leave a clean card unable to close")
    }

    @MainActor
    func testUnratedReviewDraftSurvivesRejectedGradeAndIsConsumedOnceEvenIfCatalogRefreshFails() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = TutorMistakeStore(root: root)
        let item = TutorMistake(id: UUID(), book: UUID(), bounds: nil, prompt: "7 + 4", reason: "", solution: "11")
        let other = TutorMistake(id: UUID(), book: item.book, bounds: nil, prompt: "Find 3 squared", reason: "", solution: "9")
        let workspace = "student"
        try await store.change(workspace, previous: nil, new: item)
        try await store.change(workspace, previous: nil, new: other)
        let before = try await store.detail(workspace, id: item.id)
        let original = try XCTUnwrap(before)
        let (previousTicket, _) = try await store.openReviewDraft(workspace, card: original)
        let (ticket, _) = try await store.openReviewDraft(workspace, card: original)
        let draft = QuestionReviewDraft(answer: "seven plus four makes 11", ink: nil)
        do {
            try await store.saveReviewDraft(draft, ticket: previousTicket, sequence: 1)
            XCTFail("A replaced view's ticket must not write")
        } catch is TutorError {}
        try await store.saveReviewDraft(draft, ticket: ticket, sequence: 1)

        var rating = original
        rating.grade(.correct, attempt: draft.answer)
        var rejected = rating
        rejected.reason = String(repeating: "x", count: 801)
        do {
            try await store.change(workspace, previous: original, new: rejected, reviewDraft: ticket)
            XCTFail("A rejected write must not run the grade or consume the draft")
        } catch is TutorError {}
        let oldRecord = try await store.detail(workspace, id: original.id)
        XCTAssertEqual(oldRecord, original)
        let (retry, stored) = try await store.openReviewDraft(workspace, card: original)
        XCTAssertEqual(stored, draft)

        // Break an unrelated projection only. The actual card and the protected
        // draft remain valid, so database commit succeeds before list decoding fails.
        var handle: OpaquePointer?
        let database = store.folder(workspace).appending(path: "Questions.sqlite")
        XCTAssertEqual(sqlite3_open_v2(database.path, &handle, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        let connection = try XCTUnwrap(handle)
        defer { sqlite3_close(connection) }
        XCTAssertEqual(sqlite3_exec(connection, "UPDATE faces SET payload=X'00' WHERE id='\(other.id.uuidString)'", nil, nil, nil), SQLITE_OK)
        do {
            try await store.change(workspace, previous: original, new: rating, previews: true, reviewDraft: retry)
            XCTFail("The broken list projection should report a committed rating")
        } catch let receipt as QuestionReviewRefreshFailure {
            XCTAssertEqual(receipt, .ratingRecorded)
        }
        let after = try await store.detail(workspace, id: item.id)
        let scored = try XCTUnwrap(after)
        XCTAssertEqual(scored.reviews, original.reviews + 1)
        XCTAssertEqual(scored.attempt, draft.answer)
        do {
            try await store.change(workspace, previous: original, new: rating, reviewDraft: retry)
            XCTFail("A state refresh error must not grade twice")
        } catch is TutorError {}
        do {
            try await store.saveReviewDraft(draft, ticket: retry, sequence: 2)
            XCTFail("A late write must not resurrect the submitted attempt")
        } catch is TutorError {}
        let (_, empty) = try await store.openReviewDraft(workspace, card: scored)
        XCTAssertNil(empty)
    }

    func testUnratedReviewDraftCannotReviveAcrossCardEditsOrDeletion() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = TutorMistakeStore(root: root)
        let workspace = "student"
        let item = TutorMistake(id: UUID(), book: UUID(), bounds: nil, prompt: "x+2=5", reason: "", solution: "3")
        try await store.change(workspace, previous: nil, new: item)
        let start = try await store.detail(workspace, id: item.id)
        let original = try XCTUnwrap(start)
        let (ticket, _) = try await store.openReviewDraft(workspace, card: original)
        let old = QuestionReviewDraft(answer: "first pass", ink: nil)
        try await store.saveReviewDraft(old, ticket: ticket, sequence: 1)
        var corrected = original
        corrected.prompt = "x+2=7"
        try await store.change(workspace, previous: original, new: corrected)
        let changed = try await store.detail(workspace, id: item.id)
        try await store.change(workspace, previous: XCTUnwrap(changed), new: original)
        do {
            try await store.saveReviewDraft(old, ticket: ticket, sequence: 2)
            XCTFail("A pending write must not revive when the card text changes back")
        } catch is TutorError {}
        let (edited, none) = try await store.openReviewDraft(workspace, card: original)
        XCTAssertNil(none)
        try await store.saveReviewDraft(old, ticket: edited, sequence: 1)
        try await store.change(workspace, previous: original, new: nil)
        do {
            try await store.saveReviewDraft(old, ticket: edited, sequence: 2)
            XCTFail("A deleted card's draft cannot reappear")
        } catch is TutorError {}
        let excludedDraft = try await store.detail(workspace, id: item.id)
        XCTAssertNil(excludedDraft)
    }

    @MainActor
    func testReviewDraftRealSQLiteWriteFailureRetriesWithoutReplacingPreviousAndRevokedAccessCannotCommit() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = TutorMistakeStore(root: root)
        let workspace = "student"
        let question = TutorMistake(id: UUID(), book: UUID(), bounds: nil, prompt: "5 × 7", reason: "", solution: "35")
        try await store.change(workspace, previous: nil, new: question)
        let active = try await store.detail(workspace, id: question.id)
        let original = try XCTUnwrap(active)
        let access = QuestionReviewAccess()
        let (ticket, _) = try await store.openReviewDraft(workspace, card: original, access: access)
        let previous = QuestionReviewDraft(answer: "five groups", ink: nil)
        let latest = QuestionReviewDraft(answer: "five groups of seven", ink: nil)
        try await store.saveReviewDraft(previous, ticket: ticket, sequence: 1)

        // An independent writer holds the synthetic database's real write lock.
        var handle: OpaquePointer?
        let file = store.folder(workspace).appending(path: "Questions.sqlite")
        let status = sqlite3_open_v2(file.path, &handle, SQLITE_OPEN_READWRITE, nil)
        XCTAssertEqual(status, SQLITE_OK)
        let connection = try XCTUnwrap(handle)
        defer { sqlite3_close(connection) }
        XCTAssertEqual(sqlite3_exec(connection, "BEGIN IMMEDIATE", nil, nil, nil), SQLITE_OK)
        do {
            try await store.saveReviewDraft(latest, ticket: ticket, sequence: 2)
            XCTFail("SQLite must reject the write rather than claim this edit was saved")
        } catch is TutorError {}
        XCTAssertEqual(sqlite3_exec(connection, "ROLLBACK", nil, nil, nil), SQLITE_OK)

        let afterFailure = TutorMistakeStore(root: root)
        let (_, preserved) = try await afterFailure.openReviewDraft(workspace, card: original)
        XCTAssertEqual(preserved, previous)
        try await store.saveReviewDraft(latest, ticket: ticket, sequence: 2)
        let (_, recovered) = try await afterFailure.openReviewDraft(workspace, card: original)
        XCTAssertEqual(recovered, latest)

        access.revoke()
        do {
            try await store.saveReviewDraft(previous, ticket: ticket, sequence: 3)
            XCTFail("A writer revoked before admission must not replace the private draft")
        } catch is TutorError {}
        var rated = original
        rated.grade(.correct, attempt: latest.answer)
        do {
            try await store.change(workspace, previous: original, new: rated, reviewDraft: ticket)
            XCTFail("A revoked review ticket cannot grade")
        } catch is TutorError {}
        let remaining = try await store.detail(workspace, id: question.id)
        XCTAssertEqual(remaining, original)
        let (_, stillLatest) = try await afterFailure.openReviewDraft(workspace, card: original)
        XCTAssertEqual(stillLatest, latest)
    }
}

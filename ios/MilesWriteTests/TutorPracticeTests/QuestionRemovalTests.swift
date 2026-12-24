import PencilKit
import SQLite3
import XCTest
@testable import MilesWrite

extension TutorPracticeTests {
    @MainActor
    func testUndoRestoresQuestionHistoryEvidenceAndDraftUnderFreshRevision() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = TutorMistakeStore(root: root)
        let scope = "lesson"
        var item = TutorMistake(id: UUID(), book: UUID(), bounds: nil, prompt: "3 × 5", reason: "sign", solution: "15")
        item.grade(.again, attempt: "12")
        let photo = QuestionPicture(data: Data([3, 5, 15]), kind: .pdf, page: 4)
        let ink = Data([12, 3, 4])
        try await store.change(scope, previous: nil, new: item, image: ink, photo: photo)
        let before = try await store.detail(scope, id: item.id)
        let card = try XCTUnwrap(before)
        let (ticket, _) = try await store.openReviewDraft(scope, card: card)
        let draft = QuestionReviewDraft(answer: "unfinished", ink: PKDrawing().dataRepresentation())
        try await store.saveReviewDraft(draft, ticket: ticket, sequence: 1)

        let (hidden, receipt) = try await store.removeForUndo(scope, generation: 3, card: card, previews: true, access: .init(), review: ticket)
        XCTAssertTrue(hidden.isEmpty)
        let removed = try await store.pictures(scope, id: item.id)
        XCTAssertTrue(removed.isEmpty)
        XCTAssertFalse(ticket.access.isAllowed)
        let ledger = try QuestionLedger(folder: store.folder(scope))
        XCTAssertEqual(try ledger.seen("turn-" + item.id.uuidString), item.id.uuidString)
        XCTAssertTrue(try ledger.cards().isEmpty)
        for (workspace, generation) in [("other", UInt64(3)), (scope, 4)] {
            do {
                _ = try await store.undoRemoval(receipt, scope: workspace, generation: generation, previews: true)
                XCTFail("A different workspace or account cannot restore the question")
            } catch is TutorError {}
        }
        let restored = try await store.undoRemoval(receipt, scope: scope, generation: 3, previews: true)
        XCTAssertEqual(restored.map(\.id), [item.id])
        XCTAssertEqual(restored.first?.hasPicture, true)
        XCTAssertEqual(try ledger.cards(), [card])
        XCTAssertEqual(try ledger.pictures(item.id), [QuestionPicture(data: ink, kind: .ink), photo])
        let (fresh, answer) = try await store.openReviewDraft(scope, card: card)
        XCTAssertNotEqual(fresh.revision, ticket.revision)
        XCTAssertEqual(answer, draft)
        do {
            try await store.saveReviewDraft(.init(answer: "stale", ink: nil), ticket: ticket, sequence: 2)
            XCTFail("An earlier writer cannot modify the restored draft")
        } catch is TutorError {}
        let reopened = TutorMistakeStore(root: root)
        let (_, final) = try await reopened.openReviewDraft(scope, card: card)
        XCTAssertEqual(final, draft)
    }

    @MainActor
    func testUndoQuestionRollbackRetryAndSupersededRemoval() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = TutorMistakeStore(root: root)
        let item = TutorMistake(id: UUID(), book: UUID(), bounds: nil, prompt: "5 × 7", reason: "", solution: "35")
        let scope = "local"
        let stored = try await store.change(scope, previous: nil, new: item, image: Data([42]))
        let card = try XCTUnwrap(stored.first)
        let (_, receipt) = try await store.removeForUndo(scope, generation: 0, card: card, previews: false, access: .init())
        var connection: OpaquePointer?
        let file = store.folder(scope).appending(path: "Questions.sqlite")
        XCTAssertEqual(sqlite3_open_v2(file.path, &connection, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        let db = try XCTUnwrap(connection)
        defer { sqlite3_close(db) }
        // Abort after pictures and the face were inserted. Neither may survive.
        let sql = "CREATE TRIGGER stop BEFORE INSERT ON cards BEGIN SELECT RAISE(ABORT, 'test'); END"
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        do {
            _ = try await store.undoRemoval(receipt, scope: scope, generation: 0, previews: false)
            XCTFail("An aborted insertion must fail")
        } catch is TutorError {}
        let images = try await store.pictures(scope, id: card.id)
        let faces = try await store.previews(scope)
        XCTAssertTrue(images.isEmpty)
        XCTAssertTrue(faces.isEmpty)
        XCTAssertEqual(sqlite3_exec(db, "DROP TRIGGER stop", nil, nil, nil), SQLITE_OK)
        let list = try await store.undoRemoval(receipt, scope: scope, generation: 0, previews: false)
        XCTAssertEqual(list, [card])
        let (_, latest) = try await store.removeForUndo(scope, generation: 0, card: card, previews: false, access: .init())
        do {
            _ = try await store.undoRemoval(receipt, scope: scope, generation: 0, previews: false)
            XCTFail("A consumed receipt must not undo the next deletion")
        } catch is TutorError {}
        var replacement = card
        replacement.solution = "new answer"
        try await store.change(scope, previous: nil, new: replacement)
        do {
            _ = try await store.undoRemoval(latest, scope: scope, generation: 0, previews: false)
            XCTFail("Undo must never overwrite a new question")
        } catch is TutorError {}
        let final = try await store.read(scope)
        XCTAssertEqual(final, [replacement])
    }
    @MainActor
    func testDeletionRequiresCurrentReviewAndLiveWorkspaceEvenAfterQueueing() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = TutorMistakeStore(root: root)
        let item = TutorMistake(id: UUID(), book: UUID(), bounds: nil, prompt: "5 × 8", reason: "", solution: "40")
        let scope = "review"
        let list = try await store.change(scope, previous: nil, new: item)
        let card = try XCTUnwrap(list.first)
        let (old, _) = try await store.openReviewDraft(scope, card: card)
        let (active, _) = try await store.openReviewDraft(scope, card: card)
        for wrong in [nil, old] {
            do {
                _ = try await store.removeForUndo(scope, generation: 1, card: card, previews: true,
                                                  access: .init(), review: wrong)
                XCTFail("Neither a list nor an earlier review can delete an actively reviewed question")
            } catch is TutorError {}
        }
        let unavailable = QuestionReviewAccess { false }
        do {
            _ = try await store.removeForUndo(scope, generation: 1, card: card, previews: true,
                                              access: unavailable, review: active)
            XCTFail("A locked workspace cannot delete a question")
        } catch is CancellationError {}
        let before = try await store.read(scope)
        XCTAssertEqual(before, [card])
        XCTAssertTrue(active.access.isAllowed)
        let access = QuestionReviewAccess()
        let (_, removal) = try await store.removeForUndo(scope, generation: 1, card: card, previews: true,
                                                        access: access, review: active)
        access.revoke()
        do {
            _ = try await store.undoRemoval(removal, scope: scope, generation: 1, previews: true)
            XCTFail("A closed window must not apply its receipt")
        } catch is CancellationError {}
        let after = try await store.read(scope)
        XCTAssertTrue(after.isEmpty)
    }

    @MainActor
    func testDeletionRequiresRestorablePictureAndPreservesHistoricAlias() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = TutorMistakeStore(root: root)
        let scope = "photos"
        let first = TutorMistake(id: UUID(), book: UUID(), bounds: nil, prompt: "3 + 7", reason: "", solution: "10")
        var other = TutorMistake(id: UUID(), book: first.book, bounds: nil, prompt: first.prompt, reason: "", solution: "10")
        try await store.change(scope, previous: nil, new: first)
        try await store.change(scope, previous: nil, new: other)
        let target = try await store.canonicalID(scope, id: other.id)
        XCTAssertEqual(target, first.id)
        other.prompt = "3 + 8"
        let bytes = Data(repeating: 11, count: 1_500_000)
        try await store.change(scope, previous: nil, new: other, image: bytes)
        let full = try await store.detail(scope, id: other.id)
        let card = try XCTUnwrap(full)
        let (_, receipt) = try await store.removeForUndo(scope, generation: 1, card: card, previews: true, access: .init())
        XCTAssertEqual(receipt.alias, first.id.uuidString)
        _ = try await store.undoRemoval(receipt, scope: scope, generation: 1, previews: true)
        let photo = try await store.picture(scope, id: card.id)
        XCTAssertEqual(photo, bytes)
        var connection: OpaquePointer?
        let file = store.folder(scope).appending(path: "Questions.sqlite")
        XCTAssertEqual(sqlite3_open_v2(file.path, &connection, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        let db = try XCTUnwrap(connection)
        defer { sqlite3_close(db) }
        for sql in ["UPDATE pictures SET bytes=zeroblob(1500001)", "DELETE FROM pictures"] {
            XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
            do {
                _ = try await store.removeForUndo(scope, generation: 1, card: card, previews: false, access: .init())
                XCTFail("Deleting before validating every picture would make the undo incomplete")
            } catch is TutorError {}
            let kept = try await store.detail(scope, id: card.id)
            XCTAssertEqual(kept, card)
        }
    }
}

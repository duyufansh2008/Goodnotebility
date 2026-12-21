import XCTest
import UIKit
import Observation
@testable import MilesWrite

final class AssistantSessionTests: XCTestCase {
    @MainActor
    func testCancelledCompletionCannotClearRetryUsingTheSameInputID() async throws {
        let request = TutorRequestState()
        let question = TutorInput(text: "local draft").withoutWebSearch()
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (finished, finish) = AsyncStream<Void>.makeStream()
        let (holdRetry, release) = AsyncStream<Void>.makeStream()
        var resume: CheckedContinuation<Void, Never>?
        defer {
            request.reset()
            resume?.resume()
            release.finish()
        }

        XCTAssertTrue(request.begin(question))
        request.start("first", active: { true }, action: {
            await withCheckedContinuation { continuation in
                resume = continuation
                signal.finish()
            }
            finish.finish()
            throw CloudFailure.identity
        }, failed: { _ in XCTFail("A superseded failure must not reach the panel") })
        for await _ in started {}
        let firstID = try XCTUnwrap(request.id)
        request.partial = "partial"
        XCTAssertNil(request.cancel(hasDraft: false))
        XCTAssertEqual(request.interrupted, "partial")
        XCTAssertEqual(request.retry, question)
        XCTAssertNil(request.pending)
        XCTAssertTrue(request.begin(question))
        request.start("retry", active: { true }, action: {
            for await _ in holdRetry {}
        }, failed: { _ in XCTFail("Retry unexpectedly failed") })
        let retryID = try XCTUnwrap(request.id)
        XCTAssertNotEqual(firstID, retryID)
        resume?.resume()
        resume = nil
        for await _ in finished {}
        XCTAssertEqual(request.id, retryID)
        XCTAssertEqual(request.status, "retry")
        XCTAssertEqual(request.pending, question)
        XCTAssertNil(request.retry)
        XCTAssertTrue(request.interrupted.isEmpty)
    }

    @MainActor
    func testExpiredSessionDoesNotPublishFailedInputOrPartialAnswer() async throws {
        let request = TutorRequestState()
        let owner = TutorConversations()
        let scope = TutorHistoryTicket.Scope(generation: 1, workspace: "guest", book: UUID(), board: "draft")
        owner.present(in: scope)
        let ticket = try XCTUnwrap(owner.ticket)
        XCTAssertTrue(request.begin(TutorInput(text: "old question").withoutWebSearch()))
        request.start("first", active: { owner.accepts(ticket, in: scope) }, action: {
            request.partial = "old answer"
            owner.dismiss()
            throw CloudFailure.identity
        }, failed: { _ in XCTFail("A stale error must not reach the replacement session") })
        _ = try XCTUnwrap(request.id)
        let (finished, signal) = AsyncStream<Void>.makeStream()
        withObservationTracking { _ = request.id } onChange: { signal.finish() }
        for await _ in finished {}
        XCTAssertNil(owner.ticket)
        XCTAssertFalse(request.isRunning)
        XCTAssertNil(request.pending)
        XCTAssertNil(request.retry)
        XCTAssertTrue(request.status.isEmpty)
        XCTAssertTrue(request.partial.isEmpty)
        XCTAssertTrue(request.interrupted.isEmpty)
    }

    @MainActor
    func testCancellationRestoresOnlyAnOrdinaryInputIntoAnEmptyComposer() {
        let request = TutorRequestState()
        let question = TutorInput(text: "draft")
        XCTAssertTrue(request.begin(question))
        XCTAssertEqual(request.cancel(hasDraft: false), question)
        XCTAssertNil(request.retry)
        XCTAssertTrue(request.begin(question))
        XCTAssertNil(request.cancel(hasDraft: true))
        XCTAssertEqual(request.retry, question)
        let privateQuestion = question.withoutWebSearch()
        XCTAssertTrue(request.begin(privateQuestion))
        XCTAssertNil(request.cancel(hasDraft: false))
        XCTAssertEqual(request.retry, privateQuestion)
        request.reset()
        XCTAssertNil(request.retry)
        XCTAssertNil(request.pending)
        XCTAssertFalse(request.isRunning)
    }

    @MainActor
    func testHistoryRequiresTheCurrentPresentationAndAccountForExportAndEdits() throws {
        let conversations = TutorConversations()
        let board = UUID().uuidString
        let location = TutorThread.location(board)
        defer {
            conversations.dismiss()
            try? FileManager.default.removeItem(at: location)
            try? FileManager.default.removeItem(at: location.appendingPathExtension("turns"))
        }
        let scope = TutorHistoryTicket.Scope(generation: 1, workspace: "guest", book: UUID(), board: board)
        let next = TutorHistoryTicket.Scope(generation: 2, workspace: scope.workspace, book: scope.book, board: board)
        let turn = TutorTurn(question: "local", answer: "answer", sources: [], output: nil)
        try conversations.append(turn, boardID: board)
        let id = conversations.current.id
        try conversations.restore(board)
        XCTAssertEqual(conversations.current.id, id)
        XCTAssertEqual(conversations.current.turns.map(\.id), [turn.id])
        conversations.present(in: scope)
        let ticket = try XCTUnwrap(conversations.ticket)
        XCTAssertThrowsError(try conversations.export(id, using: ticket, in: next))
        XCTAssertThrowsError(try conversations.replace([], using: ticket, in: next))
        let url = try conversations.export(id, using: ticket, in: scope)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        conversations.dismissIfStale(in: scope)
        XCTAssertTrue(conversations.accepts(ticket, in: scope))
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        conversations.dismiss()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        conversations.present(in: scope)
        XCTAssertThrowsError(try conversations.replace([], using: ticket, in: scope))
        let current = try XCTUnwrap(conversations.ticket)
        let secondURL = try conversations.export(id, using: current, in: scope)
        defer { try? FileManager.default.removeItem(at: secondURL.deletingLastPathComponent()) }
        conversations.dismissIfStale(in: next)
        XCTAssertNil(conversations.ticket)
        XCTAssertFalse(FileManager.default.fileExists(atPath: secondURL.path))
        XCTAssertEqual(try TutorThread.load(board).map(\.id), [id])
        XCTAssertEqual(conversations.history.map(\.id), [id])
    }

    @MainActor
    func testAttachmentPickerRequiresTheOriginalComposerAndBoardSession() {
        let scope = TutorHistoryTicket.Scope(generation: 1, workspace: "guest", book: UUID(), board: "page")
        let renewed = TutorHistoryTicket.Scope(generation: 2, workspace: scope.workspace, book: scope.book, board: scope.board)
        let switched = TutorHistoryTicket.Scope(generation: 1, workspace: scope.workspace, book: UUID(), board: "other")
        let owner = TutorAttachments(scope: scope)
        let replacement = TutorAttachments(scope: scope)
        XCTAssertTrue(owner.isCurrent(owner, in: scope))
        XCTAssertFalse(owner.isCurrent(replacement, in: scope))
        XCTAssertFalse(owner.isCurrent(owner, in: renewed))
        XCTAssertFalse(owner.isCurrent(owner, in: switched))
        XCTAssertFalse(owner.isCurrent(owner, in: nil))

        owner.pickFile(in: scope)
        XCTAssertTrue(owner.picking)
        owner.picking = false
        XCTAssertTrue(owner.consumeFile(owner, in: scope))
        XCTAssertFalse(owner.consumeFile(owner, in: scope))
        owner.pickFile(in: scope)
        XCTAssertFalse(owner.consumeFile(owner, in: renewed))
        XCTAssertFalse(owner.consumeFile(owner, in: scope))
        owner.pickFile(in: scope)
        XCTAssertFalse(owner.consumeFile(replacement, in: scope))
        owner.pickFile(in: scope)
        owner.clear()
        XCTAssertFalse(owner.consumeFile(owner, in: scope))
    }

    @MainActor
    func testRestoredPreviewsAreRemovedOnlyFromTheirOwnComposer() {
        let attachments = TutorAttachments()
        let draft = TutorInput(text: "summary", name: "file", pages: ["a", "b"])
        attachments.restore(draft)
        attachments.removePage(at: 0)
        let input = attachments.compose(draft.text)
        XCTAssertEqual(input.name, draft.name)
        XCTAssertEqual(input.pages, ["b"])
        XCTAssertEqual(draft.pages, ["a", "b"])
        attachments.clear()
        XCTAssertTrue(attachments.compose("").isEmpty)
        XCTAssertTrue(attachments.name.isEmpty)
        XCTAssertNil(attachments.item)
    }

    @MainActor
    func testReviewedCaptureUsesTheSameViewportForPermissionAndPlacement() throws {
        let frame = CGRect(x: 15, y: 8, width: 32, height: 96)
        var visible = frame
        let image = UIImage()
        let capture = try XCTUnwrap(TutorCanvasCapture(focus: nil, blocks: { [] }, viewport: { visible },
            snapshot: { visible = .zero; return image }, inkContext: { "ink" }, board: { nil }))
        XCTAssertTrue(capture.image === image)
        XCTAssertEqual(capture.context, "ink")
        XCTAssertEqual(capture.area, frame)
    }

    @MainActor
    func testUnextractableVisiblePDFStopsCaptureBeforeReadingPictureOrInk() {
        let document = BoardBlock(kind: .pdf)
        let capture = TutorCanvasCapture(focus: nil, blocks: { [document] }, viewport: { nil },
            snapshot: { XCTFail("An unapproved picture must not be read"); return nil },
            inkContext: { XCTFail("An unapproved description must not be read"); return "" },
            board: { XCTFail("An unapproved board must not be read"); return nil })
        XCTAssertNil(capture)
    }
}

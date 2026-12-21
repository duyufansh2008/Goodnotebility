import Observation
import os
import XCTest
@testable import MilesWrite

final class DeskLifetimeTests: XCTestCase {
    @MainActor
    func testCancellingOneEditorLeavesOtherJobsAndImportCleanupAlone() {
        let files = DeskImportState(), questions = DeskQuestionState()
        let other = DeskQuestionState()
        let progress = Progress(totalUnitCount: 1)
        let media = Task { @MainActor in }
        let external = Task { @MainActor in }
        let collection = Task { @MainActor in }
        let unrelated = Task { @MainActor in }
        files.provider = progress
        files.mediaTask = media
        files.externalTask = external
        questions.collection = collection
        let saved = SavedQuestionScans()
        let note = Notebook(id: UUID(), name: "A", filename: "a.mwpk")
        let source = SavedQuestionScans.Source(workspace: "", generation: 0, book: note)
        let jobs = [saved.submit(source) {}, saved.submit(source) {}]
        other.collection = unrelated

        files.cancelTransient()
        questions.cancelPending()
        XCTAssertTrue(progress.isCancelled)
        XCTAssertTrue(media.isCancelled)
        XCTAssertTrue(external.isCancelled)
        XCTAssertTrue(collection.isCancelled)
        XCTAssertEqual(jobs.count, 2)
        XCTAssertFalse(jobs.contains { $0.isCancelled })
        saved.reconcile(.init(workspace: "", generation: 0, available: false, books: [note]))
        XCTAssertTrue(jobs.allSatisfy { $0.isCancelled })
        XCTAssertFalse(unrelated.isCancelled)
        // The worker owns cleanup and clears the slot when it has finished.
        XCTAssertNotNil(files.externalTask)
        XCTAssertTrue(files.provider === progress)
    }

    @MainActor
    func testCoverPreservesEachSavedQuestionScanUntilOwnerChanges() {
        let questions = DeskQuestionState()
        let interaction = Task { @MainActor in }
        questions.collection = interaction
        let saved = SavedQuestionScans()
        let a = Notebook(id: UUID(), name: "A", filename: "a.mwpk")
        let b = Notebook(id: UUID(), name: "B", filename: "b.mwpk")
        let source = SavedQuestionScans.Source(workspace: "x", generation: 1, book: a)
        let first = saved.submit(source) {}
        questions.cancelPending()
        let second = saved.submit(source) {}
        questions.cancelPending()
        saved.reconcile(.init(workspace: "x", generation: 1, available: true, books: [b, a]))
        XCTAssertTrue(interaction.isCancelled)
        XCTAssertFalse(first.isCancelled)
        XCTAssertFalse(second.isCancelled)
        saved.reconcile(.init(workspace: "x", generation: 2, available: true, books: [b, a]))
        XCTAssertTrue(first.isCancelled)
        XCTAssertTrue(second.isCancelled)
    }

    @MainActor
    func testClosingCoveredEditorCancelsSavedQuestionScans() throws {
        var saved: SavedQuestionScans? = SavedQuestionScans()
        let book = Notebook(id: UUID(), name: "A", filename: "a.mwpk")
        let scan = try XCTUnwrap(saved).submit(.init(workspace: "", generation: 1, book: book)) {}
        XCTAssertFalse(scan.isCancelled)
        saved = nil
        XCTAssertTrue(scan.isCancelled)
    }

    @MainActor
    func testSavedQuestionSourceRejectsMissingMovedArchivedOrForeignNotebook() {
        var book = Notebook(id: UUID(), name: "A", filename: "a.mwpk")
        let source = SavedQuestionScans.Source(workspace: "x", generation: 1, book: book)
        XCTAssertFalse(source.isAvailable(in: .init(workspace: "y", generation: 1, available: true, books: [book])))
        XCTAssertFalse(source.isAvailable(in: .init(workspace: "x", generation: 1, available: true, books: [])))
        book.archived = true
        XCTAssertFalse(source.isAvailable(in: .init(workspace: "x", generation: 1, available: true, books: [book])))
        book.archived = false
        book.directory = book.directory.appending(path: "other")
        XCTAssertFalse(source.isAvailable(in: .init(workspace: "x", generation: 1, available: true, books: [book])))
    }

    @MainActor
    func testSwitchingNotebooksDeliversBothDeltasOnlyToTheirOriginalSource() async {
        let saved = SavedQuestionScans()
        let a = Notebook(id: UUID(), name: "A", filename: "a.mwpk")
        var b = Notebook(id: UUID(), name: "B", filename: "b.mwpk")
        let source = SavedQuestionScans.Source(workspace: "", generation: 1, book: a)
        var delivered: [UUID] = []
        let first = saved.submit(source) { delivered.append(a.id) }
        let second = saved.submit(source) { delivered.append(a.id) }
        let stale = saved.submit(.init(workspace: "", generation: 1, book: b)) { XCTFail("Archived") }
        b.archived = true
        saved.reconcile(.init(workspace: "", generation: 1, available: true, books: [b, a]))
        await first.value
        await second.value
        await stale.value
        XCTAssertEqual(delivered, [a.id, a.id])
        XCTAssertTrue(stale.isCancelled)
    }

    @MainActor
    func testPageProgressOnlyNotifiesOverlayUntilExportEnds() {
        let desk = DeskExportState()
        let surface = NotebookPDFExportSurface(tutorVisible: false, tutorCollapsed: false, staged: nil,
                                               offeredPDF: nil, pendingPDF: nil, inlineSheet: nil)
        let ticket = NotebookPDFExportTicket(book: UUID(), directory: FileManager.default.temporaryDirectory,
                                              workspace: "", generation: 1, canvas: "local", surface: surface)
        let progress = NotebookPDFExportProgress(ticket: ticket, total: 2)
        desk.progress = progress
        let editor = OSAllocatedUnfairLock(initialState: 0)
        let overlay = OSAllocatedUnfairLock(initialState: 0)
        withObservationTracking { _ = desk.progress?.ticket } onChange: { editor.withLock { $0 += 1 } }
        withObservationTracking { _ = progress.completed } onChange: { overlay.withLock { $0 += 1 } }
        progress.completed = 1
        XCTAssertEqual(overlay.withLock { $0 }, 1)
        XCTAssertEqual(editor.withLock { $0 }, 0)
        desk.progress = nil
        XCTAssertEqual(editor.withLock { $0 }, 1)
    }
}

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
        questions.scans[UUID()] = Task { @MainActor in }
        questions.scans[UUID()] = Task { @MainActor in }
        other.collection = unrelated

        files.cancelTransient()
        questions.cancelPending()
        XCTAssertTrue(progress.isCancelled)
        XCTAssertTrue(media.isCancelled)
        XCTAssertTrue(external.isCancelled)
        XCTAssertTrue(collection.isCancelled)
        XCTAssertEqual(questions.scans.count, 2)
        XCTAssertTrue(questions.scans.values.allSatisfy { $0.isCancelled })
        XCTAssertFalse(unrelated.isCancelled)
        // The worker owns cleanup and clears the slot when it has finished.
        XCTAssertNotNil(files.externalTask)
        XCTAssertTrue(files.provider === progress)
    }

    @MainActor
    func testCoverPreservesEachSavedQuestionScanUntilOwnerChanges() {
        let questions = DeskQuestionState()
        let interaction = Task { @MainActor in }
        let first = Task { @MainActor in }
        let second = Task { @MainActor in }
        questions.collection = interaction
        questions.scans[UUID()] = first
        questions.cancelPending(preservingSavedScans: true)
        questions.scans[UUID()] = second
        questions.cancelPending(preservingSavedScans: true)
        XCTAssertTrue(interaction.isCancelled)
        XCTAssertFalse(first.isCancelled)
        XCTAssertFalse(second.isCancelled)
        questions.cancelPending()
        XCTAssertTrue(first.isCancelled)
        XCTAssertTrue(second.isCancelled)
    }

    @MainActor
    func testClosingCoveredEditorCancelsSavedQuestionScans() {
        let scan = Task { @MainActor in }
        var questions: DeskQuestionState? = DeskQuestionState()
        questions?.scans[UUID()] = scan
        questions?.cancelPending(preservingSavedScans: true)
        XCTAssertFalse(scan.isCancelled)
        questions = nil
        XCTAssertTrue(scan.isCancelled)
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

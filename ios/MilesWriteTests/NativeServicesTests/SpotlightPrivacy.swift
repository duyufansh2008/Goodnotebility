import Foundation
import XCTest
@testable import MilesWrite

extension NativeServicesTests {
    @MainActor
    func testProtectedSpotlightRejectsThePreviousWorkspaceAndGenerationIncludingGuestReturn() {
        let guest = Library.key("")
        let account = Library.key("synthetic-owner")
        func permits(_ source: String, _ seen: UInt64, _ shown: String, _ intended: String, _ live: UInt64) -> Bool {
            StudySpotlightProtection.owns(workspace: source, generation: seen, currentWorkspace: shown,
                                         intendedWorkspace: intended, currentGeneration: live)
        }
        XCTAssertTrue(permits(guest, 1, guest, guest, 1))
        XCTAssertFalse(permits(guest, 1, guest, account, 1))
        XCTAssertFalse(permits(guest, 1, account, account, 2))
        XCTAssertFalse(permits(guest, 1, guest, guest, 3))
        XCTAssertTrue(permits(account, 2, account, account, 2))
    }

    @MainActor
    func testLateSpotlightNotificationUsesOnlyTheLiveAuthorizedNotebookSnapshot() {
        let id = UUID()
        let oldBook = Notebook(id: id, name: "old workspace", filename: "old.mwpk",
                               directory: URL(fileURLWithPath: "/fixtures/spotlight-old"))
        var live = Notebook(id: id, name: "current workspace", filename: "current.mwpk",
                            directory: URL(fileURLWithPath: "/fixtures/spotlight-current"))
        var archived = live
        archived.id = UUID()
        archived.archived = true
        XCTAssertNil(StudySpotlightProtection.incrementalTitles(changed: id, in: [live, archived],
                    allowed: [StudyAccess.contentKey(oldBook)]))
        let allowed = [StudyAccess.contentKey(oldBook), StudyAccess.contentKey(live)]
        XCTAssertEqual(StudySpotlightProtection.incrementalTitles(changed: id, in: [live, archived],
                       allowed: Set(allowed)), [.init(id: id, title: "current workspace")])
        live.archived = true
        XCTAssertNil(StudySpotlightProtection.incrementalTitles(changed: id, in: [live], allowed: Set(allowed)))
    }

    @MainActor
    func testSpotlightGenerationOnlyRefreshDoesNotRepublishTheWidget() {
        XCTAssertTrue(StudySpotlightProtection.generationOnly(previous: 1, current: 2, inputsChanged: false))
        XCTAssertFalse(StudySpotlightProtection.generationOnly(previous: 1, current: 1, inputsChanged: false))
        XCTAssertFalse(StudySpotlightProtection.generationOnly(previous: 1, current: 2, inputsChanged: true))
    }

    @MainActor
    func testSpotlightUpgradeUsesOnlyTheNamedProtectedIndexAndRetriesOnlyItsLegacyDomain() async throws {
        let protection = StudySpotlightProtection()
        let destination = protection.index { (name: String, protection: FileProtectionType) in
            (name: name, protection: protection)
        }
        XCTAssertEqual(destination.name, "bar.miles.MilesWrite.recent.protected")
        XCTAssertEqual(destination.protection, .complete)
        XCTAssertEqual(StudySpotlightProtection.protectedDomain, "bar.miles.MilesWrite.recent.protected")
        XCTAssertNotEqual(StudySpotlightProtection.protectedDomain, "bar.miles.MilesWrite.recent")

        var removals = [[String]]()
        var protectedPublications = 0
        @MainActor func prepareThenPublish(_ index: StudySpotlightProtection, fail: Bool = false) async throws {
            try await index.prepareWrite { domains in
                removals.append(domains)
                if fail { throw CocoaError(.fileWriteNoPermission) }
            }
            protectedPublications += 1
        }
        do {
            try await prepareThenPublish(protection, fail: true)
            XCTFail("A failed legacy cleanup must not authorize a publication")
        } catch let error as CocoaError {
            XCTAssertEqual(error.code, .fileWriteNoPermission)
        }
        XCTAssertEqual(protectedPublications, 0)
        try await prepareThenPublish(protection)
        try await prepareThenPublish(protection)
        XCTAssertEqual(protectedPublications, 2)
        // Starting again after a previous version wrote a legacy entry retries
        // the same app domain; there is no persistent pass stamp.
        try await prepareThenPublish(StudySpotlightProtection())
        XCTAssertEqual(protectedPublications, 3)
        XCTAssertEqual(removals, Array(repeating: ["bar.miles.MilesWrite.recent"], count: 3))
    }

    @MainActor
    func testSpotlightUpgradeDoesNotAuthorizeCancelledWorkAfterLegacyCleanup() async throws {
        let protection = StudySpotlightProtection()
        let (entered, signal) = AsyncStream<Void>.makeStream()
        var resumeDelete: CheckedContinuation<Void, Never>?
        let stale = Task {
            try await protection.prepareWrite { domains in
                XCTAssertEqual(domains, ["bar.miles.MilesWrite.recent"])
                await withCheckedContinuation { continuation in
                    resumeDelete = continuation
                    signal.yield(())
                    signal.finish()
                }
            }
        }
        for await _ in entered { break }
        stale.cancel()
        let resume = try XCTUnwrap(resumeDelete)
        resume.resume()
        do {
            try await stale.value
            XCTFail("Cancelled permission work must not be admitted even if deletion completed")
        } catch is CancellationError {}
        // A completed deletion also cleared the old domain for the current task.
        try await protection.prepareWrite { _ in XCTFail("Repeated successful cleanup within one process") }
    }
}

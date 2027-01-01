import Combine
import XCTest
@testable import MilesWrite

final class ICloudAutoBackupTests: XCTestCase {
    private actor Fake: ICloudBackupBackend {
        var owner = ICloudBackupOwner(id: "fixture-apple-A")
        var error: ICloudBackupFailure?
        var sent: [(String, ICloudBackupOwner, String)] = []
        private var verificationError: ICloudBackupFailure?
        private(set) var lists: [ICloudBackupOwner] = []
        private var entries: [ICloudBackupEntry] = []
        private var restoreError: ICloudBackupFailure?
        private(set) var loads: [ICloudBackupEntry] = []
        func prepareHistory(_ entry: ICloudBackupEntry) { entries = [entry] }
        func failRestore(_ failure: ICloudBackupFailure?) { restoreError = failure }
        func failVerification(_ failure: ICloudBackupFailure?) { verificationError = failure }
        private var onReply: (@MainActor @Sendable () throws -> Void)?
        func beforeNextReply(_ action: @escaping @MainActor @Sendable () throws -> Void) { onReply = action }
        let confirmed = Date(timeIntervalSince1970: 2_000)
        func fail(_ problem: ICloudBackupFailure?) { error = problem }
        func signIn(_ id: String) { owner = ICloudBackupOwner(id: id) }
        func uploads() -> [(String, ICloudBackupOwner, String)] { sent }
        func currentOwner() async throws -> ICloudBackupOwner {
            if let verificationError { throw verificationError }
            return owner
        }
        func upload(_ snapshot: ICloudBackupSnapshot, owner: ICloudBackupOwner, scope: String) async throws -> Date {
            guard owner == self.owner else { throw ICloudBackupFailure.accountChanged }
            sent.append((scope, owner, snapshot.id))
            if let error { throw error }
            let action = onReply
            onReply = nil
            try await action?()
            return confirmed
        }
        func list(owner: ICloudBackupOwner, scope: String) async throws -> [ICloudBackupEntry] {
            lists.append(owner) // Count any attempt, including one that throws.
            guard owner == self.owner else { throw ICloudBackupFailure.accountChanged }
            return entries
        }
        func load(_ entry: ICloudBackupEntry, owner: ICloudBackupOwner, scope: String) async throws -> Board {
            guard owner == self.owner else { throw ICloudBackupFailure.accountChanged }
            loads.append(entry)
            if let restoreError { throw restoreError }
            let reply = onReply
            onReply = nil
            try await reply?()
            return Board(blocks: [BoardBlock(kind: .text, text: "restored fixture")])
        }
    }

    @MainActor
    func testPortableAttachmentBudgetCountsEveryPayloadAndPreservesTheCallersError() throws {
        var block = BoardBlock(kind: .image, data: Data([1]))
        block.thumbnail = Data([2])
        block.milesPaper = Data([3])
        block.webPages = [.init(width: 1, height: 1, image: Data([4]), png: true)]
        block.pageInk = [0: Data([5])]
        block.documentInk = [1: Data([6])]
        var recording = Recording()
        recording.clips = [.init(duration: 1, audio: Data([7]))]
        let blocks = [block, BoardBlock(kind: .recording, recording: recording)]
        // Budgeting is independent from document validity: each of the seven byte
        // sources counts, across blocks; equality is allowed.
        try NotebookBackup.checkAttachmentBudget(blocks, limit: 7, oversized: ICloudBackupFailure.tooLarge)
        XCTAssertThrowsError(try NotebookBackup.checkAttachmentBudget(blocks, limit: 6, oversized: ICloudBackupFailure.tooLarge)) {
            XCTAssertEqual($0 as? ICloudBackupFailure, .tooLarge)
        }
        XCTAssertThrowsError(try NotebookBackup.checkAttachmentBudget(blocks, limit: 6, oversized: DriveV2Staging.Failure.tooLarge)) {
            guard case DriveV2Staging.Failure.tooLarge = $0 else { return XCTFail("Wrong Drive limit error") }
        }
    }

    @MainActor
    func testSavedEditorReceiptDoesNotReadWhenOffOrKeepConfirmationAcrossRevocation() async throws {
        let suite = UUID().uuidString, root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let library = Library(root: root), account = CloudAccount(), backend = Fake()
        let prefs = ICloudBackupPreferences(defaults), manager = ICloudAutoBackup(backend: backend, preferences: prefs)
        let book = library.current
        manager.bind(library, account: account)
        let off = await manager.editorReceipt(for: book) { _ in XCTFail("Disabled backup performed a file check"); return nil }
        XCTAssertEqual(off, .unavailable)
        let ownerReady = XCTestExpectation(description: "Synthetic local account available")
        let token = manager.$owner.sink { if $0 != nil { ownerReady.fulfill() } }
        manager.refreshAccount()
        let waited = await XCTWaiter.fulfillment(of: [ownerReady], timeout: 3)
        token.cancel()
        XCTAssertEqual(waited, .completed)
        let owner = try XCTUnwrap(manager.owner)
        manager.turnOn(owner)
        try book.store.save(Board(blocks: [BoardBlock(kind: .text, text: "Offline receipt fixture")]))
        let first = await manager.editorReceipt(for: book)
        XCTAssertEqual(first, .unconfirmed)
        let stamp = try XCTUnwrap(ICloudBackupSnapshot.stamp(book))
        let date = Date(timeIntervalSince1970: 100)
        try prefs.confirm(stamp, date: date, owner: owner, scope: "", book: book.id)
        let verified = await manager.editorReceipt(for: book)
        XCTAssertEqual(verified, .confirmed(date))
        let revoked = await manager.editorReceipt(for: book) { _ in manager.turnOff(); return stamp }
        XCTAssertEqual(revoked, .unavailable)
        let sent = await backend.uploads()
        XCTAssertTrue(sent.isEmpty)
    }

    @MainActor
    func testEncodedArchiveStillHonoursTheLimitWhenThereAreNoAttachments() {
        XCTAssertThrowsError(try NotebookBackup.archive(Board(), limit: 1, oversized: DriveV2Staging.Failure.tooLarge)) {
            guard case DriveV2Staging.Failure.tooLarge = $0 else { return XCTFail("Wrong Drive archive error") }
        }
        XCTAssertThrowsError(try NotebookBackup.archive(Board(), limit: 1)) {
            XCTAssertEqual(($0 as NSError).domain, NSCocoaErrorDomain)
            XCTAssertEqual(($0 as NSError).code, CocoaError.Code.fileReadTooLarge.rawValue)
        }
    }

    @MainActor
    func testMissingIndexedNotebookAppearsInProblemsWithoutFlaggingNewDefault() async throws {
        let suite = UUID().uuidString, root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let library = Library(root: root), backend = Fake()
        let prefs = ICloudBackupPreferences(defaults), owner = try await backend.currentOwner()
        let missing = try library.appendRemote(Board.notebook(), title: "Missing")
        try FileManager.default.removeItem(at: missing.store.url)
        var problems = [ICloudBackupPass.Problem]()
        let result = try await ICloudBackupPass.run(library: library, owner: owner, scope: "",
            backend: backend, preferences: prefs, verify: {}, report: { problems.append($0) })
        XCTAssertEqual(result.unreadable, 1)
        XCTAssertEqual(problems.first?.id, missing.id)
        XCTAssertEqual(problems.first?.stage, .localRead)
        XCTAssertNil(prefs.receipt(owner, scope: "", book: missing.id))
    }

    @MainActor
    func testOnlyDurableArchivesAndServerAcknowledgementsCount() async throws {
        let suite = UUID().uuidString, root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let library = Library(root: root), book = library.current
        let backend = Fake(), prefs = ICloudBackupPreferences(defaults)
        let owner = try await backend.currentOwner()
        let empty = try await ICloudBackupPass.run(library: library, owner: owner, scope: "",
                                                   backend: backend, preferences: prefs, verify: {})
        XCTAssertNil(empty.lastConfirmed)
        let emptyUploads = await backend.uploads()
        XCTAssertTrue(emptyUploads.isEmpty)
        try book.store.save(Board(blocks: [BoardBlock(kind: .text, text: "disk revision")]))
        for failure in [ICloudBackupFailure.offline, .quota, .restricted] {
            await backend.fail(failure)
            var issues = [ICloudBackupPass.Problem]()
            do {
                _ = try await ICloudBackupPass.run(library: library, owner: owner, scope: "",
                                                   backend: backend, preferences: prefs, verify: {},
                                                   report: { issues.append($0) })
                XCTFail("Failed upload appeared confirmed")
            } catch { XCTAssertEqual(error as? ICloudBackupFailure, failure) }
            XCTAssertEqual(issues.map(\.id), [book.id])
            XCTAssertEqual(issues.first?.stage, .upload(failure))
            XCTAssertNil(prefs.receipt(owner, scope: "", book: book.id))
            XCTAssertEqual(try book.store.load().blocks.first?.text, "disk revision")
        }
        await backend.fail(nil)
        let confirmed = Date(timeIntervalSince1970: 2_000)
        let acknowledged = try await ICloudBackupPass.run(library: library, owner: owner, scope: "",
                                   backend: backend, preferences: prefs, now: confirmed, verify: {})
        XCTAssertEqual(acknowledged.lastConfirmed, confirmed)
        XCTAssertEqual(prefs.receipt(owner, scope: "", book: book.id)?.date, confirmed)

        let count = await backend.uploads().count
        _ = try await ICloudBackupPass.run(library: library, owner: owner, scope: "",
                                           backend: backend, preferences: prefs, now: confirmed, verify: {})
        let noDuplicate = await backend.uploads().count
        XCTAssertEqual(noDuplicate, count)
        try book.store.save(Board(blocks: [BoardBlock(kind: .text, text: "new durable revision")]))
        let waiting = try await ICloudBackupPass.run(library: library, owner: owner, scope: "",
                          backend: backend, preferences: prefs, now: confirmed.addingTimeInterval(10), verify: {})
        XCTAssertEqual(waiting.wait, 290)
        XCTAssertEqual(waiting.lastConfirmed, confirmed)
        let noPrematureUpload = await backend.uploads().count
        XCTAssertEqual(noPrematureUpload, count)
    }

    @MainActor
    private func makeBackupFixture() async throws -> (Library, Notebook, Fake, ICloudBackupPreferences, ICloudBackupOwner) {
        let suite = UUID().uuidString, root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let library = Library(root: root), book = library.current
        try book.store.save(Board())
        let backend = Fake()
        let owner = try await backend.currentOwner()
        return (library, book, backend, ICloudBackupPreferences(defaults), owner)
    }

    @MainActor
    func testLateRestoreCannotInstallAfterAppleChangeWorkspaceSwitchOrCancellation() async throws {
        enum Interruption: CaseIterable { case apple, workspace, cancel }
        for interruption in Interruption.allCases {
            let (library, book, backend, prefs, owner) = try await makeBackupFixture()
            let account = CloudAccount(), backup = ICloudAutoBackup(backend: backend, preferences: prefs)
            backup.bind(library, account: account)
            _ = try await backup.backups(for: owner)
            let entry = ICloudBackupEntry(id: String(repeating: "b", count: 64), book: book.id,
                title: "Late", date: .now, digest: String(repeating: "c", count: 64), bytes: 20)
            let before = try Data(contentsOf: book.store.url)
            await backend.beforeNextReply {
                switch interruption {
                case .apple: backup.didChangeAppleAccount()
                case .workspace: try library.activate(subject: "another-account")
                case .cancel: withUnsafeCurrentTask { $0?.cancel() }
                }
            }
            let task = Task { @MainActor in try await backup.restore(entry) }
            do { _ = try await task.value; XCTFail("Stale restore escaped") }
            catch is CancellationError { XCTAssertEqual(interruption, .cancel) }
            catch { XCTAssertEqual(error as? ICloudBackupFailure, .accountChanged) }
            XCTAssertFalse(library.books.contains { $0.name.contains("Late") })
            if interruption == .workspace { try library.activate(subject: "") }
            XCTAssertEqual(library.books.map(\.id), [book.id])
            XCTAssertEqual(try Data(contentsOf: book.store.url), before)
            XCTAssertNil(prefs.receipt(owner, scope: "", book: book.id))
        }
    }

    @MainActor
    func testWorkspaceChangesDuringUploadCannotCommitReceipt() async throws {
        let (library, book, backend, prefs, owner) = try await makeBackupFixture()
        var checks = 0
        do {
            _ = try await ICloudBackupPass.run(library: library, owner: owner, scope: "",
                        backend: backend, preferences: prefs, verify: {
                checks += 1
                if checks == 3 { throw ICloudBackupFailure.accountChanged }
            })
            XCTFail("An old workspace committed a receipt")
        } catch { XCTAssertEqual(error as? ICloudBackupFailure, .accountChanged) }
        let sent = await backend.uploads()
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?.0, "")
        XCTAssertNil(prefs.receipt(owner, scope: "", book: book.id))
        XCTAssertNil(prefs.receipt(owner, scope: "other", book: book.id))
    }

    @MainActor
    func testArchivedDuringSnapshotIsNotHandedToBackend() async throws {
        let (library, book, backend, prefs, owner) = try await makeBackupFixture()
        var checks = 0
        let result = try await ICloudBackupPass.run(library: library, owner: owner, scope: "",
                                      backend: backend, preferences: prefs, verify: {
            checks += 1
            if checks == 2 { try library.archive(book) } // disk work finished, no cloud call yet
        })
        XCTAssertTrue(library.books.contains { $0.id == book.id && $0.archived })
        let sent = await backend.uploads()
        XCTAssertTrue(sent.isEmpty)
        XCTAssertNil(result.lastConfirmed)
        XCTAssertNil(prefs.receipt(owner, scope: "", book: book.id))
    }

    @MainActor
    func testRenameDuringCloudWriteRetriesTheCurrentTitleWithoutConfirmingStaleTitle() async throws {
        let (library, book, backend, prefs, owner) = try await makeBackupFixture()
        await backend.beforeNextReply { try library.rename(book, to: "Renamed fixture") }
        let stale = try await ICloudBackupPass.run(library: library, owner: owner, scope: "",
                                                  backend: backend, preferences: prefs, verify: {})
        XCTAssertNil(stale.lastConfirmed)
        XCTAssertNotNil(stale.wait)
        XCTAssertNil(prefs.receipt(owner, scope: "", book: book.id))
        _ = try await ICloudBackupPass.run(library: library, owner: owner, scope: "",
                                           backend: backend, preferences: prefs, verify: {})
        XCTAssertEqual(prefs.receipt(owner, scope: "", book: book.id)?.stamp.title, "Renamed fixture")
        let sent = await backend.uploads()
        XCTAssertEqual(sent.count, 2)
        XCTAssertNotEqual(sent.first?.2, sent.last?.2)
    }

    @MainActor
    func testOptInAndAppleOwnerDoNotChangeGoogleOrOtherWorkspaces() async throws {
        let suite = UUID().uuidString, root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let library = Library(root: root), account = CloudAccount()
        let backend = Fake(), prefs = ICloudBackupPreferences(defaults)
        let backup = ICloudAutoBackup(backend: backend, preferences: prefs)
        let googleKey = "Drive.sync.boards." + Library.key("fixture")
        defaults.set(true, forKey: googleKey)
        backup.bind(library, account: account)
        XCTAssertFalse(backup.enabled)
        _ = try await backup.backups(for: try await backend.currentOwner())
        let owner = try XCTUnwrap(backup.owner)
        backup.turnOn(owner)
        XCTAssertTrue(backup.enabled)
        XCTAssertEqual(prefs.consent(""), owner.fingerprint)
        XCTAssertNil(prefs.consent("other"))
        XCTAssertTrue(defaults.bool(forKey: googleKey))
        await backend.signIn("fixture-apple-B")
        backup.didChangeAppleAccount()
        _ = try await backup.backups(for: try await backend.currentOwner())
        XCTAssertFalse(backup.enabled)
        XCTAssertNil(prefs.consent(""))
        XCTAssertNotEqual(owner, backup.owner)
        let sent = await backend.uploads()
        XCTAssertTrue(sent.isEmpty)
        XCTAssertTrue(defaults.bool(forKey: googleKey))
    }

    @MainActor
    func testSettingsReceiptIsScopedToTheCurrentBookAndDurableRevision() async throws {
        let suite = UUID().uuidString, root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let library = Library(root: root), account = CloudAccount(), backend = Fake()
        let prefs = ICloudBackupPreferences(defaults)
        let backup = ICloudAutoBackup(backend: backend, preferences: prefs)
        backup.bind(library, account: account)
        _ = try await backup.backups(for: try await backend.currentOwner())
        let owner = try XCTUnwrap(backup.owner), book = library.current
        backup.turnOn(owner)
        XCTAssertEqual(backup.localReceipt(for: book), .unavailable) // no durable file
        try book.store.save(Board(blocks: [BoardBlock(kind: .text, text: "saved")]))
        let stamp = try XCTUnwrap(ICloudBackupSnapshot.stamp(book))
        let date = Date(timeIntervalSince1970: 2_000)
        // Even identical metadata under another notebook, owner or workspace is not a match.
        try prefs.confirm(stamp, date: date, owner: owner, scope: "", book: UUID())
        try prefs.confirm(stamp, date: date, owner: .init(id: "fixture-apple-B"), scope: "", book: book.id)
        try prefs.confirm(stamp, date: date, owner: owner, scope: "other", book: book.id)
        XCTAssertEqual(backup.localReceipt(for: book), .unconfirmed)
        try prefs.confirm(stamp, date: date, owner: owner, scope: "", book: book.id)
        XCTAssertEqual(backup.localReceipt(for: book), .confirmed(date))
        try book.store.save(Board(blocks: [BoardBlock(kind: .text, text: "changed on disk")]))
        XCTAssertEqual(backup.localReceipt(for: book), .unconfirmed)
        let edited = try XCTUnwrap(ICloudBackupSnapshot.stamp(book))
        try prefs.confirm(edited, date: date, owner: owner, scope: "", book: book.id)
        try library.rename(book, to: "Renamed")
        XCTAssertEqual(backup.localReceipt(for: book), .unavailable) // stale selection
        XCTAssertEqual(backup.localReceipt(for: library.current), .unconfirmed)
        backup.turnOff()
        XCTAssertEqual(backup.localReceipt(for: library.current), .unavailable)
        let sent = await backend.uploads()
        XCTAssertTrue(sent.isEmpty)
    }

    @MainActor
    func testRestoreCreatesNewNotebookWithoutEnablingBackupOrOverwritingOriginal() async throws {
        let suite = UUID().uuidString, root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let library = Library(root: root), account = CloudAccount(), backend = Fake()
        let original = library.current
        try original.store.save(Board(blocks: [BoardBlock(kind: .text, text: "original fixture")]))
        let backup = ICloudAutoBackup(backend: backend, preferences: ICloudBackupPreferences(defaults))
        backup.bind(library, account: account)
        _ = try await backup.backups(for: try await backend.currentOwner())
        let entry = ICloudBackupEntry(id: String(repeating: "a", count: 64), book: original.id,
                      title: "Cloud fixture", date: .now, digest: String(repeating: "b", count: 64), bytes: 20)
        let restored = try await backup.restore(entry)
        XCTAssertEqual(library.current.id, original.id)
        XCTAssertEqual(try original.store.load().blocks.first?.text, "original fixture")
        let copy = try XCTUnwrap(library.books.first(where: { $0.id != original.id }))
        XCTAssertEqual(restored.id, copy.id)
        XCTAssertEqual(try copy.store.load().blocks.first?.text, "restored fixture")
        XCTAssertFalse(backup.enabled)
    }
}

extension ICloudAutoBackupTests {
    @MainActor
    func testHistoryRetryOnlyReopensTheAccountThatPresentedTheList() async throws {
        let suite = UUID().uuidString, root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let library = Library(root: root), account = CloudAccount(), backend = Fake()
        let prefs = ICloudBackupPreferences(defaults), manager = ICloudAutoBackup(backend: backend, preferences: prefs)
        manager.bind(library, account: account)
        let ownerA = try await backend.currentOwner()
        _ = try await manager.backups(for: ownerA)
        let lost = XCTestExpectation(description: "Unverified owner after a transient offline check")
        let watcher = manager.$accountFailure.sink { if $0 == .offline { lost.fulfill() } }
        defer { watcher.cancel() }
        await backend.failVerification(.offline)
        manager.refreshAccount()
        let waited = await XCTWaiter.fulfillment(of: [lost], timeout: 3)
        XCTAssertEqual(waited, .completed)
        XCTAssertNil(manager.owner)
        let version = manager.identityVersion
        await backend.signIn("fixture-apple-B")
        await backend.failVerification(nil)
        do {
            _ = try await manager.backups(for: ownerA)
            XCTFail("An old window must not list another account")
        } catch { XCTAssertEqual(error as? ICloudBackupFailure, .accountChanged) }
        let blockedLists = await backend.lists
        XCTAssertEqual(blockedLists, [ownerA])
        XCTAssertNil(manager.owner)
        XCTAssertEqual(manager.identityVersion, version)
        XCTAssertNil(prefs.receipt(ownerA, scope: "", book: library.current.id))
        XCTAssertNil(prefs.receipt(.init(id: "fixture-apple-B"), scope: "", book: library.current.id))
        XCTAssertNil(prefs.consent(""))
        let uploads = await backend.uploads()
        XCTAssertTrue(uploads.isEmpty)
        await backend.signIn(ownerA.id)
        let recovered = try await manager.backups(for: ownerA)
        let recoveredLists = await backend.lists
        XCTAssertTrue(recovered.isEmpty)
        XCTAssertEqual(recoveredLists, [ownerA, ownerA])
        XCTAssertEqual(manager.owner, ownerA)
    }

    @MainActor
    func testHistoryListCanRetryFailureWithoutDisplayingAnUnverifiedEmptyList() {
        var read = ICloudHistoryRead()
        let old = read.request
        read.receive(.failed(.offline), for: old, belongsToCurrentIdentity: true)
        XCTAssertEqual(read.phase, .failed(.offline))
        read.retry()
        let current = read.request
        XCTAssertNotEqual(old, current)
        read.retry() // A second tap during a read cannot start a second request.
        XCTAssertEqual(read.request, current)
        read.receive(.failed(.restricted), for: old, belongsToCurrentIdentity: true)
        XCTAssertEqual(read.phase, .loading)
        let now = Date(timeIntervalSince1970: 123)
        read.receive(.ready([], now), for: current, belongsToCurrentIdentity: true)
        XCTAssertEqual(read.phase, .ready([], now))
    }

    @MainActor
    func testHistoryRefreshHidesOldRowsAndIgnoresAnAccountChangeDuringTheRead() {
        let entry = ICloudBackupEntry(id: "fixture", book: UUID(), title: "Synthetic notebook",
                                     date: Date(timeIntervalSince1970: 1), digest: "test", bytes: 1)
        var read = ICloudHistoryRead()
        read.receive(.ready([entry], entry.date), for: read.request, belongsToCurrentIdentity: true)
        XCTAssertEqual(read.phase, .ready([entry], entry.date))
        read.retry()
        XCTAssertEqual(read.phase, .loading)
        read.receive(.ready([entry], entry.date), for: read.request, belongsToCurrentIdentity: false)
        XCTAssertEqual(read.phase, .loading)
        read.receive(.failed(nil), for: read.request, belongsToCurrentIdentity: true)
        XCTAssertEqual(read.phase, .failed(nil))
    }
}


extension ICloudAutoBackupTests {
    @MainActor
    func testRestoreReportsTheFailedStageWhenAListedBackupHasNoLocalOriginal() async throws {
        let suite = UUID().uuidString, root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let library = Library(root: root), account = CloudAccount(), backend = Fake()
        let prefs = ICloudBackupPreferences(defaults)
        let backup = ICloudAutoBackup(backend: backend, preferences: prefs)
        let local = library.current
        try local.store.save(Board(blocks: [BoardBlock(kind: .text, text: "Unrelated local note")]))
        let before = try Data(contentsOf: local.store.url)
        // A new device may have only an unrelated local notebook, even though
        // the selected backup was already listed successfully.
        let remote = ICloudBackupEntry(id: String(repeating: "d", count: 64), book: UUID(),
            title: "Yesterday's notes", date: .now, digest: String(repeating: "e", count: 64), bytes: 20)
        await backend.prepareHistory(remote)
        backup.bind(library, account: account)
        let owner = try await backend.currentOwner()
        let entries = try await backup.backups(for: owner)
        XCTAssertEqual(entries, [remote])
        let entry = try XCTUnwrap(entries.first)
        let failures: [(ICloudBackupFailure, String)] = [
            (.offline, String(localized: "本次未能从 iCloud 读取这份备份。请检查网络后重试。", table: "Backup")),
            (.offline, String(localized: "本次未能从 iCloud 读取这份备份。请检查网络后重试。", table: "Backup")),
            (.restricted, String(localized: "无法访问 iCloud 备份。请在系统设置中检查访问权限。", table: "Backup")),
            (.invalid, String(localized: "无法核验这份 iCloud 备份。请重新读取备份列表，或选择其他备份。", table: "Backup"))
        ]
        for (failure, expected) in failures {
            await backend.failRestore(failure)
            do {
                _ = try await backup.restore(entry)
                XCTFail("A failed cloud read must not create a notebook")
            } catch {
                XCTAssertEqual(error as? ICloudBackupFailure, failure)
                XCTAssertEqual(ICloudRestoreMessages.message(for: error), expected)
            }
            XCTAssertEqual(library.books.map(\.id), [local.id])
            XCTAssertEqual(try Library.index(at: local.directory), [local])
            XCTAssertEqual(try Data(contentsOf: local.store.url), before)
        }
        await backend.failRestore(nil)
        library.beforeIndexWrite = { _ in throw CocoaError(.fileWriteOutOfSpace) }
        defer { library.beforeIndexWrite = nil }
        do {
            _ = try await backup.restore(entry)
            XCTFail("A failed local installation must not report restore success")
        } catch {
            let failure = try XCTUnwrap(error as? ICloudRestoreWriteFailure)
            XCTAssertEqual((failure.underlying as? CocoaError)?.code, .fileWriteOutOfSpace)
            XCTAssertEqual(ICloudRestoreMessages.message(for: error),
                String(localized: "无法确认新副本已保存到本机。请先在画板列表中查看，再重试。", table: "Backup"))
        }
        XCTAssertEqual(library.books.map(\.id), [local.id])
        XCTAssertEqual(try Library.index(at: local.directory), [local])
        XCTAssertEqual(try Data(contentsOf: local.store.url), before)
        library.beforeIndexWrite = nil

        // An explicit retry succeeds exactly once, without selecting/overwriting
        // the existing note, adopting the remote UUID, or enabling uploads.
        let copy = try await backup.restore(entry)
        XCTAssertNotEqual(copy.id, local.id)
        XCTAssertNotEqual(copy.id, entry.book)
        XCTAssertEqual(library.current.id, local.id)
        XCTAssertEqual(library.books.map(\.id), [local.id, copy.id])
        XCTAssertEqual(try Library.index(at: local.directory).map(\.id), [local.id, copy.id])
        XCTAssertEqual(try copy.store.load().blocks.first?.text, "restored fixture")
        XCTAssertEqual(try Data(contentsOf: local.store.url), before)
        let loaded = await backend.loads
        XCTAssertEqual(loaded, Array(repeating: entry, count: failures.count + 2))
        let lists = await backend.lists
        XCTAssertEqual(lists, [owner])
        let uploads = await backend.uploads()
        XCTAssertTrue(uploads.isEmpty)
        XCTAssertFalse(backup.enabled)
        XCTAssertNil(prefs.consent(""))
    }

    func testRestoreMessagesUseTheBackupLanguageTable() throws {
        let examples = [
            ("本次未能从 iCloud 读取这份备份。请检查网络后重试。",
             "This backup couldn’t be read from iCloud. Check your connection and try again.",
             "本次未能從 iCloud 讀取這份備份。請檢查網絡後重試。"),
            ("本次未能从 iCloud 读取这份备份，请稍后重试。",
             "This backup couldn’t be read from iCloud. Try again later.",
             "本次未能從 iCloud 讀取這份備份，請稍後重試。"),
            ("无法核验这份 iCloud 备份。请重新读取备份列表，或选择其他备份。",
             "This iCloud backup couldn’t be verified. Reload the backup list or choose another backup.",
             "無法驗證這份 iCloud 備份。請重新讀取備份列表，或選擇其他備份。"),
            ("无法确认新副本已保存到本机。请先在画板列表中查看，再重试。",
             "The new copy could not be confirmed as saved on this device. Check the notebook list before trying again.",
             "無法確認新副本已儲存到本機。請先在畫板列表中查看，再重試。"),
            ("此安装未配置 iCloud 备份恢复。",
             "This installation is not configured to restore iCloud backups.",
             "此安裝未設定 iCloud 備份復原。"),
            ("未检测到 iCloud 登录，无法恢复备份。请在系统设置中检查 Apple 账户。",
             "No iCloud sign-in detected. Check your Apple Account in Settings to restore the backup.",
             "未偵測到 iCloud 登入，無法復原備份。請在系統設定中檢查 Apple 帳號。"),
            ("无法访问 iCloud 备份。请在系统设置中检查访问权限。",
             "The iCloud backup can’t be accessed. Check access permissions in Settings.",
             "無法存取 iCloud 備份。請在系統設定中檢查存取權限。"),
            ("iCloud 账户或工作空间已变化，请重新打开备份列表。",
             "The iCloud account or workspace has changed. Reopen the backup list.",
             "iCloud 帳號或工作空間已變更，請重新打開備份列表。"),
            ("无法读取或核验这份 iCloud 备份，请稍后重试。",
             "This iCloud backup couldn’t be read or verified. Try again later.",
             "無法讀取或驗證這份 iCloud 備份，請稍後重試。"),
        ]
        for language in ["en", "zh-Hant"] {
            let url = try XCTUnwrap(Bundle.main.url(forResource: language, withExtension: "lproj"))
            let bundle = try XCTUnwrap(Bundle(url: url))
            for (key, english, traditional) in examples {
                XCTAssertEqual(bundle.localizedString(forKey: key, value: "MISSING", table: "Backup"),
                               language == "en" ? english : traditional)
            }
        }
    }
}

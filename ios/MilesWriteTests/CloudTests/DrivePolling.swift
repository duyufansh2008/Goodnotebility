#if DEBUG
import UIKit
import XCTest
@testable import MilesWrite

/// A tick releases one real worker, then waits for it to request its next
/// interval. Cancellation ends the stream just as cancelling Task.sleep does.
@MainActor
private final class DrivePollDriver {
    let start = ContinuousClock.now
    private var pending: [Duration: AsyncStream<Void>.Continuation] = [:]

    func pause(_ interval: Duration) async throws {
        try Task.checkCancellation()
        let (ticks, wake) = AsyncStream<Void>.makeStream()
        XCTAssertNil(pending[interval], "Duplicate polling task for \(interval)")
        pending[interval] = wake
        defer { pending[interval] = nil }
        for await _ in ticks {}
        try Task.checkCancellation()
    }

    func wait(_ reason: String, until ready: () -> Bool) async throws {
        let limit = ContinuousClock.now + .seconds(10)
        while !ready() {
            try Task.checkCancellation()
            guard ContinuousClock.now < limit else {
                XCTFail("\(reason), waiting intervals: \(pending.keys), calls: \(DriveSessionStub.takeCalls())")
                throw URLError(.timedOut)
            }
            await Task.yield()
        }
    }

    func expectWorkers(_ seconds: Int...) async throws {
        let intervals = Set(seconds.map { Duration.seconds($0) })
        try await wait("Expected intervals: \(seconds)") { Set(self.pending.keys) == intervals }
    }

    func tick(_ seconds: Int) async throws {
        let interval = Duration.seconds(seconds)
        try XCTUnwrap(pending.removeValue(forKey: interval), "Missing \(seconds)s worker").finish()
        try await wait("Worker did not rearm after \(seconds)s tick") { self.pending[interval] != nil }
    }
}

extension CloudTests {
    @MainActor
    private func withPollingAccount(_ run: @MainActor (CloudAccount, Library, DriveSyncScope, DrivePollDriver) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let library = Library(root: root)
        let scope = DriveSyncScope(subject: "drive-unittest", sessionExpiry: 4_000_000_000_000, stateDirectory: root)
        let defaults = UserDefaults.standard
        let keys = [scope.syncKey(.boards), scope.syncKey(.settings), scope.preferenceKey, "fingerDrawing"]
        let prior = keys.map { defaults.object(forKey: $0) }
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.protocolClasses = [DriveSessionStub.self]
        let account = CloudAccount(configuration: config, stateDirectory: root, retryInterval: .milliseconds(20))
        let driver = DrivePollDriver()
        account.pollingInstant = driver.start
        account.pollingWait = driver.pause
        account.pollingState = .active
        DriveSessionStub.update(nil, offline: false)
        defer {
            account.setSync(.settings, enabled: false)
            account.setSync(.boards, enabled: false)
            account.session.invalidateAndCancel()
            for (key, value) in zip(keys, prior) { defaults.set(value, forKey: key) }
            DriveSessionStub.update(nil, offline: false)
            try? FileManager.default.removeItem(at: root)
        }
        defaults.set(false, forKey: scope.syncKey(.boards))
        defaults.set(false, forKey: scope.syncKey(.settings))
        defaults.removeObject(forKey: scope.preferenceKey)
        account.configureSync(id: library.current.id, title: "guest", library: library, save: { true }) { Data() }
        try await account.admin("fixture", "mock")
        XCTAssertEqual(account.subject, scope.subject)
        XCTAssertFalse(account.hasSource)
        XCTAssertFalse(account.isEnabled(.boards))
        XCTAssertFalse(account.isEnabled(.settings))
        _ = DriveSessionStub.takeCalls()

        // Let discovery finish before attaching the editor or settings. Each
        // subsequent receipt then belongs to an unambiguous feed generation.
        account.setSync(.boards, enabled: true)
        try await driver.expectWorkers(20)
        XCTAssertEqual(DriveSessionStub.takeCalls(), [.grant, .start, .list])
        account.setSync(.settings, enabled: true)
        try await driver.expectWorkers(15, 20)
        XCTAssertEqual(DriveSessionStub.takeCalls(), [.grant, .preferences, .upload])
        let saved = try XCTUnwrap(defaults.data(forKey: scope.preferenceKey))
        XCTAssertEqual(try JSONDecoder().decode(DrivePreferences.self, from: saved), DrivePreferences())
        DriveSessionStub.setRemotePreferences(saved)
        try await run(account, library, scope, driver)
    }

    @MainActor
    func testTenLogicalMinutesOfForegroundPollingShareTheFeedWithSettingsAndTheEditor() async throws {
        try await withPollingAccount { account, library, scope, driver in
            let book = library.current
            let board = Board(blocks: [BoardBlock(id: "lesson", kind: .text, text: "chapter one")])
            try book.store.save(board)
            account.configureSync(id: book.id, title: book.name, library: library, save: { true },
                                  savedView: { CGRect.zero }) {
                try WebBoard.export(book.store.load(), visible: .zero)
            }
            try await driver.expectWorkers(15, 20, 30)
            let synced = String(localized: "已同步到 Drive")
            try await driver.wait("Active notebook did not finish its initial upload") {
                !account.syncing && account.backupMessage == synced
            }
            XCTAssertEqual(DriveSessionStub.takeCalls(), [.grant, .start, .upload])
            let url = scope.checkpointURL(for: book.id)
            let checkpoint = try Data(contentsOf: url)
            let version = try BoardFileVersion(book)
            XCTAssertEqual(try DriveSyncRecords.validated(checkpoint).exportedVersion, version)

            // Logical schedule only. No wall-time, battery or native SDK claim.
            for second in stride(from: 5, through: 600, by: 5) {
                account.pollingInstant = driver.start + .seconds(second)
                if second.isMultiple(of: 20) { try await driver.tick(20) }
                if second.isMultiple(of: 15) { try await driver.tick(15) }
                if second.isMultiple(of: 30) { try await driver.tick(30) }
            }
            let calls = DriveSessionStub.takeCalls()
            var expected: [DriveSessionStub.Call] = [.grant, .changes("initial")]
            for _ in 1..<30 { expected += [.grant, .changes("incremental")] }
            XCTAssertEqual(calls, expected)
            let grants = calls.filter { $0 == .grant }.count
            let changes = calls.filter { if case .changes = $0 { return true }; return false }.count
            print("drive-poll-v1 website-session logicalSeconds=600 grants=\(grants) changes=\(changes) total=\(calls.count)")
            XCTAssertEqual(try Data(contentsOf: url), checkpoint)
            XCTAssertEqual(try BoardFileVersion(book), version)
            XCTAssertTrue(account.shelfIssue.isEmpty && account.preferenceIssue.isEmpty)

            // Simulate a delayed shelf pass. Reaching the 35-second limit
            // removes the shared proof and permits an independent active check.
            account.pollingInstant = driver.start + .seconds(635)
            try await driver.tick(30)
            try await driver.wait("Active check did not fall back to its own cursor") {
                DriveSessionStub.reads > 30 && !account.syncing && account.backupMessage == synced
            }
            XCTAssertEqual(DriveSessionStub.takeCalls(), [.grant, .changes("initial")])
            let refreshed = try DriveSyncRecords.validated(Data(contentsOf: url))
            XCTAssertEqual(refreshed.cursor, "incremental")
            XCTAssertEqual(refreshed.exportedVersion, version)
            XCTAssertTrue(refreshed.pending.isEmpty)
            XCTAssertEqual(try book.store.load().blocks.first?.text, "chapter one")

            for state in [UIApplication.State.inactive, .background] {
                account.pollingState = state
                for interval in [15, 20, 30] { try await driver.tick(interval) }
                XCTAssertEqual(DriveSessionStub.takeCalls(), [])
            }
            account.pollingState = .active
            try await driver.tick(20)
            try await driver.tick(30)
            try await driver.tick(15)
            XCTAssertEqual(DriveSessionStub.takeCalls(), [.grant, .changes("incremental")])

            var edited = board
            edited.blocks[0].text = "chapter two"
            try book.store.save(edited)
            let revision = try BoardFileVersion(book)
            XCTAssertNotEqual(revision, version)
            account.didSave()
            try await driver.wait("Local edit lost behind a clean feed") {
                !account.syncing && account.backupMessage == synced
            }
            XCTAssertEqual(DriveSessionStub.takeCalls(), [.grant, .changes("incremental"), .upload])
            let saved = try DriveSyncRecords.validated(Data(contentsOf: url))
            XCTAssertEqual(saved.exportedVersion, revision)
            XCTAssertTrue(saved.pending.isEmpty)
            XCTAssertEqual(try book.store.load().blocks.first?.text, "chapter two")

            account.setSync(.boards, enabled: false)
            try await driver.expectWorkers(15)
            XCTAssertFalse(account.backupEnabled)
            try await driver.tick(15)
            XCTAssertEqual(DriveSessionStub.takeCalls(), [.grant, .preferences, .readPreferences])
            account.setSync(.settings, enabled: false)
            try await driver.expectWorkers()
            XCTAssertEqual(DriveSessionStub.takeCalls(), [])
        }
    }

    @MainActor
    func testFailedFeedKeepsCursorAndChangedPreferencesRequireFreshConfirmation() async throws {
        try await withPollingAccount { account, _, scope, driver in
            DriveSessionStub.setFeed(offline: true)
            try await driver.tick(20)
            XCTAssertFalse(account.shelfIssue.isEmpty)
            XCTAssertEqual(DriveSessionStub.takeCalls(), [.grant, .changes("initial")])
            try await driver.tick(15)
            XCTAssertEqual(DriveSessionStub.takeCalls(), [.grant, .preferences, .readPreferences])

            DriveSessionStub.setFeed()
            try await driver.tick(20)
            XCTAssertTrue(account.shelfIssue.isEmpty)
            try await driver.tick(15)
            XCTAssertEqual(DriveSessionStub.takeCalls(), [.grant, .changes("initial")])
            DriveSessionStub.setFeed(preferencesChanged: true)
            try await driver.tick(20)
            try await driver.tick(15)
            try await driver.tick(15)
            XCTAssertEqual(DriveSessionStub.takeCalls(), [.grant, .changes("incremental"), .grant, .preferences, .readPreferences])

            let defaults = UserDefaults.standard
            defaults.set(!DrivePreferences().fingerDrawing, forKey: "fingerDrawing")
            try await driver.tick(15)
            try await driver.tick(15)
            XCTAssertEqual(DriveSessionStub.takeCalls(), [.grant, .preferences, .readPreferences, .upload])
            let saved = try XCTUnwrap(defaults.data(forKey: scope.preferenceKey))
            XCTAssertEqual(try JSONDecoder().decode(DrivePreferences.self, from: saved), DrivePreferences())
            XCTAssertTrue(account.preferenceIssue.isEmpty)
            account.setSync(.settings, enabled: false)
            try await driver.expectWorkers(20)
            XCTAssertNil(defaults.data(forKey: scope.preferenceKey))
            account.setSync(.boards, enabled: false)
            try await driver.expectWorkers()
            account.setSync(.boards, enabled: true)
            try await driver.expectWorkers(20)
            XCTAssertEqual(DriveSessionStub.takeCalls(), [.grant, .start, .list])
        }
    }
}
#endif

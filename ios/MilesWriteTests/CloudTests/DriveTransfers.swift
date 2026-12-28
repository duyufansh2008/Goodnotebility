import PencilKit
import CryptoKit
import XCTest
@testable import MilesWrite

extension CloudTests {
    @MainActor
    private func eventually(file: StaticString = #fileID, line: UInt = #line, _ check: () -> Bool) async throws {
        func snapshot() -> String {
            let transfers = DriveSessionStub.transfers
            return "reads=\(DriveSessionStub.reads), held=\(transfers.held), cancelled=\(transfers.cancelled)"
        }
        try await waitForTestState("Drive fixture condition", within: .seconds(8),
            observed: snapshot(), file: file, line: line, until: check)
    }

    @MainActor
    func testOfflineRetryDetectsUnsavedSnapshotAndDefersMergeUntilEditorCloses() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let library = Library(root: root)
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.protocolClasses = [DriveSessionStub.self]
        let account = CloudAccount(configuration: config, stateDirectory: root, retryInterval: .milliseconds(30))
        defer {
            account.enableBackup(false)
            account.session.invalidateAndCancel()
            DriveSessionStub.update(nil, offline: false)
            try? FileManager.default.removeItem(at: root)
        }
        DriveSessionStub.update(nil, offline: false)
        account.configureSync(id: library.current.id, title: "guest", library: library, save: { true }) { Data() }
        try await account.admin("fixture", "mock")
        XCTAssertTrue(account.inAccountWorkspace)
        var scene = Board()
        scene.blocks = [BoardBlock(id: "a", kind: .text, title: "test", text: "old")]
        let original = library.current
        defer { UserDefaults.standard.removeObject(forKey: "Drive.bidirectional." + original.id.uuidString) }
        try original.store.save(scene)
        var canvasAllowsReload = true
        var reloadChecks = 0
        account.configureSync(id: original.id, title: original.name, library: library, save: { true }, mayReload: {
            reloadChecks += 1
            return canvasAllowsReload
        }) {
            try WebBoard.export(scene, visible: .zero)
        }

        let checkpointURL = root.appending(path: "Drive-" + library.workspace + "-" + original.id.uuidString + ".plist")
        func stored() throws -> CloudCheckpoint {
            try PropertyListDecoder().decode(CloudCheckpoint.self, from: Data(contentsOf: checkpointURL))
        }
        account.enableBackup(true)
        try await eventually {
            guard let checkpoint = try? stored() else { return false }
            return checkpoint.cursor != nil && checkpoint.pending.isEmpty && !account.syncing
        }
        var second = try stored()
        second.writer = UUID().uuidString.lowercased()
        let remote = try CloudArchive.delta(title: original.name, board: textBoard(["a": "web"]), checkpoint: &second)
        let incoming = try XCTUnwrap(remote.first)
        DriveSessionStub.update(incoming, offline: true)
        account.didSave()
        try await eventually { DriveSessionStub.reads > 0 && !account.syncing }
        // An unsaved edit was made while the request was offline.
        scene.blocks[0].text = "offline"
        account.editingSuspended = true
        account.accountPanelVisible = true
        DriveSessionStub.update(incoming, offline: false)
        try await eventually { account.backupMessage == String(localized: "有远端更改，结束编辑后合并") }
        let readsWhileBlocked = DriveSessionStub.reads
        let checksWhileBlocked = reloadChecks
        XCTAssertEqual(try stored().cursor, "initial")
        XCTAssertEqual(try original.store.load().blocks.first?.text, "old")
        canvasAllowsReload = false
        account.accountPanelVisible = false
        account.editingSuspended = false
        // Closing the last known blocker must re-check the native canvas. It
        // can later become ready without any CloudAccount property changing.
        try await eventually { reloadChecks > checksWhileBlocked }
        XCTAssertEqual(DriveSessionStub.reads, readsWhileBlocked)
        canvasAllowsReload = true
        try await eventually { DriveSessionStub.reads > readsWhileBlocked && !account.syncing }
        XCTAssertEqual(try stored().cursor, "initial")
        XCTAssertEqual(try original.store.load().blocks.first?.text, "old")
        XCTAssertTrue(try library.revisions().isEmpty)
        try original.store.save(scene)
        account.didSave()
        try await eventually { account.conflictingItems == 1 }
        XCTAssertEqual(try original.store.load().blocks.first?.text, "offline")
        let impact = try XCTUnwrap(account.conflictImpact)
        XCTAssertEqual(impact.counts[.text], 1)
        XCTAssertFalse(impact.description.contains("offline"))
        account.resolve(preferRemote: true, expected: UUID())
        XCTAssertEqual(account.conflictImpact?.id, impact.id)
        account.resolve(preferRemote: true, expected: impact.id)
        XCTAssertNil(account.conflictImpact)
        try await eventually { (try? stored().cursor) == "incremental" }
        XCTAssertEqual(try original.store.load().blocks.first?.text, "web")
        XCTAssertEqual(Set(try library.revisions().map(\.reason)), ["cloud", "conflict"])
        let old = try XCTUnwrap(library.revisions().first { $0.reason == "conflict" })
        let restored = try library.restore(old)
        XCTAssertEqual(try restored.store.load().blocks.first?.text, "offline")
        XCTAssertEqual(library.current.id, original.id)
        let client = try await account.driveClient()
        account.configureSync(id: original.id, title: original.name, library: library, save: { true }) { Data() }
        try await account.logout()
        XCTAssertEqual(library.workspace, "")
        XCTAssertFalse(account.backupEnabled)
        do {
            _ = try await client.changesSince(try stored())
            XCTFail("A Drive grant cannot outlive a workspace switch")
        } catch CloudFailure.identity {}
    }

    @MainActor
    func withDriveFixture(timeout: Duration = .seconds(10),
                                  test: @MainActor (CloudAccount, Library, URL) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let library = Library(root: root)
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.protocolClasses = [DriveSessionStub.self]
        let account = CloudAccount(configuration: config, stateDirectory: root, retryInterval: .milliseconds(20),
                                   controlTimeout: timeout)
        DriveSessionStub.update(nil, offline: false)
        defer {
            account.enableBackup(false)
            account.session.invalidateAndCancel()
            DriveSessionStub.update(nil, offline: false)
            try? FileManager.default.removeItem(at: root)
        }
        account.configureSync(id: library.current.id, title: "guest", library: library, save: { true }) { Data() }
        try await account.admin("fixture", "mock")
        let local = library.current
        defer { UserDefaults.standard.removeObject(forKey: "Drive.bidirectional." + local.id.uuidString) }
        let board = try textBoard(["example": "pending ink"])
        account.configureSync(id: local.id, title: local.name, library: library, save: { true }) { board }
        let file = root.appending(path: "Drive-" + library.workspace + "-" + local.id.uuidString + ".plist")
        try await test(account, library, file)
    }

    @MainActor
    func testUnsupportedSavedRecordingCannotBecomeDriveSyncedOnEmptyPoll() async throws {
        try await withDriveFixture { account, library, file in
            let local = library.current
            var scene = Board(blocks: [.init(id: "example", kind: .text, text: "baseline")])
            try local.store.save(scene)
            account.configureSync(id: local.id, title: local.name, library: library, save: { true },
                                  savedView: { CGRect.zero }) {
                try WebBoard.export(local.store.load(), visible: .zero)
            }
            account.enableBackup(true)
            let synced = String(localized: "已同步到 Drive")
            try await eventually { account.backupMessage == synced && !account.syncing }

            func checkpoint() throws -> CloudCheckpoint {
                try PropertyListDecoder().decode(CloudCheckpoint.self, from: Data(contentsOf: file))
            }
            let confirmed = try XCTUnwrap(checkpoint().exportedVersion)
            DriveSessionStub.update(nil, offline: false)
            let validAudio = Data([0, 0, 0, 24]) + Data("ftypM4A ".utf8) + Data(repeating: 5, count: 32)
            let clip = Recording.Clip(duration: 1, audio: validAudio)
            scene.blocks.append(.init(kind: .recording, recording: Recording(clips: [clip])))
            try local.store.save(scene)
            account.didSave()
            for reads in 1...3 {
                if reads > 1 { account.pollActiveBackup() }
                try await eventually {
                    DriveSessionStub.reads >= reads && !account.syncing &&
                        account.backupMessage.contains(WebBoardError.recording.localizedDescription)
                }
                XCTAssertNotEqual(account.backupMessage, synced)
                XCTAssertEqual(try checkpoint().exportedVersion, confirmed)
            }
            XCTAssertTrue(DriveSessionStub.transfers.methods.isEmpty)

            scene.blocks.removeLast()
            try local.store.save(scene)
            account.pollActiveBackup()
            try await eventually { account.backupMessage == synced }
            XCTAssertEqual(try checkpoint().exportedVersion, try BoardFileVersion(local))
        }
    }

    @MainActor
    func testSilentDriveTokenAndUploadReleaseSettingsAndPermitRetry() async throws {
        try await withDriveFixture(timeout: .milliseconds(500)) { account, _, _ in
            for path in ["/write/api/drive-token", "/upload/drive/v3/files"] {
                DriveSessionStub.update(nil, offline: false, hold: path)
                let attempt = Task {
                    await account.perform {
                        let client = try await account.driveClient()
                        try await client.upload([Data("{}".utf8)])
                    }
                }
                try await eventually { DriveSessionStub.transfers.held == 1 && account.canCancel }
                XCTAssertTrue(account.working)
                XCTAssertFalse(account.progress.isEmpty)
                try await eventually { !account.working && DriveSessionStub.transfers.cancelled > 0 }
                await attempt.value
                XCTAssertFalse(account.canCancel)
                XCTAssertFalse(account.message.isEmpty)
                XCTAssertTrue(account.inAccountWorkspace)
            }
            DriveSessionStub.update(nil, offline: false)
            await account.perform {
                let client = try await account.driveClient()
                try await client.upload([Data("{}".utf8)])
            }
            XCTAssertFalse(account.working)
            XCTAssertTrue(account.message.isEmpty)
            XCTAssertEqual(DriveSessionStub.transfers.methods, ["uploadType=multipart&fields=id"])
        }
    }

    @MainActor
    func testCancelManualAndAutomaticTransfersPreservesDriveCheckpoint() async throws {
        try await withDriveFixture { account, _, file in
            DriveSessionStub.update(nil, offline: false, hold: "/upload/drive/v3/files")
            let attempt = Task {
                await account.perform {
                    let client = try await account.driveClient()
                    try await client.upload([Data("{}".utf8)])
                }
            }
            try await eventually { DriveSessionStub.transfers.held == 1 && account.canCancel }
            account.cancelOperation()
            try await eventually { !account.working && DriveSessionStub.transfers.cancelled > 0 }
            await attempt.value
            XCTAssertFalse(account.canCancel)
            XCTAssertFalse(account.message.isEmpty)

            func checkpoint() throws -> CloudCheckpoint {
                try PropertyListDecoder().decode(CloudCheckpoint.self, from: Data(contentsOf: file))
            }
            account.enableBackup(true)
            try await eventually { account.syncing && DriveSessionStub.transfers.held == 2 }
            let pending = try checkpoint()
            XCTAssertFalse(pending.pending.isEmpty)
            account.cancelSync()
            try await eventually { DriveSessionStub.transfers.cancelled >= 2 }
            XCTAssertTrue(account.backupEnabled && account.syncPaused)
            XCTAssertFalse(account.syncing)
            XCTAssertEqual(try checkpoint().pending, pending.pending)
            DriveSessionStub.update(nil, offline: false)
            account.retrySync()
            try await eventually { !account.syncing && (try? checkpoint().pending.isEmpty) == true }
            XCTAssertFalse(account.syncPaused)
            XCTAssertEqual(try checkpoint().board, pending.board)
            XCTAssertEqual(DriveSessionStub.transfers.methods, ["uploadType=multipart&fields=id"])
        }
    }

    @MainActor
    func testStaleDriveGrantDoesNotLeaveUserWaitingOrSendPayload() async throws {
        for status in [403, 401] {
            try await withDriveFixture { account, library, _ in
                DriveSessionStub.update(nil, offline: false, tokenStatus: status)
                await account.perform { _ = try await account.driveClient() }
                XCTAssertFalse(account.working || account.drive)
                XCTAssertFalse(account.message.isEmpty)
                XCTAssertEqual(library.workspace.isEmpty, status == 401)
                XCTAssertTrue(DriveSessionStub.transfers.methods.isEmpty)
            }
        }
    }

    @MainActor
    func testLargeUploadHonorsChunkAcknowledgements() async throws {
        try await withDriveFixture { account, _, _ in
            let client = try await account.driveClient()
            var pack = Data(repeating: 32, count: 4 * 1024 * 1024)
            pack.replaceSubrange(0..<36, with: UUID().uuidString.utf8)
            pack.append(Data("{}".utf8))
            var percentages = [Int]()
            try await client.upload([pack]) { percentages.append($0) }
            XCTAssertEqual(percentages, [24, 49, 74, 99])
            let requests = DriveSessionStub.transfers.methods
            XCTAssertEqual(requests.count, 6)
            XCTAssertEqual(requests.first, "uploadType=resumable&fields=id")
            XCTAssertEqual(requests.last, "bytes 4194304-4194305/4194306")

            DriveSessionStub.update(nil, offline: false, partial: true)
            do {
                try await client.upload([pack])
                XCTFail("A partial acknowledgement must never advance to another chunk.")
            } catch CloudFailure.transient {}
            XCTAssertEqual(DriveSessionStub.transfers.methods.count, 2)
            DriveSessionStub.update(nil, offline: false)
            try await client.upload([pack])
            let resumed = DriveSessionStub.transfers.methods
            XCTAssertEqual(resumed.first, "bytes */4194306")
            XCTAssertEqual(resumed.dropFirst().first, "bytes 1048576-2097151/4194306")
        }
    }
}

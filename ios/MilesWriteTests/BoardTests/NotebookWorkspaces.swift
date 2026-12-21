import XCTest
import PencilKit
import UIKit
@testable import MilesWrite

extension BoardTests {
    @MainActor
    func testAccountWorkspacesKeepGuestAndRemoteCopiesSeparate() throws {
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root)
        let guest = library.current
        XCTAssertEqual(guest.store.url, root.appending(path: "Notebook.mwpk"))
        try guest.store.save(Board(zoom: 2))
        let original = try Data(contentsOf: guest.store.url)
        try library.activate(subject: "account-a")
        XCTAssertNotEqual(library.current.store.url, guest.store.url)
        XCTAssertTrue(try library.current.store.load().drawing.strokes.isEmpty)
        try library.create(Board(zoom: 3), title: "private")
        let privateBoard = library.current
        let copy = try library.appendRemote(Board(zoom: 1.5), title: "remote")
        XCTAssertEqual(library.current, privateBoard)
        XCTAssertThrowsError(try library.open(guest))
        try library.activate(subject: "account-b")
        XCTAssertFalse(library.books.contains(copy))
        XCTAssertThrowsError(try library.open(privateBoard))
        XCTAssertThrowsError(try library.archive(privateBoard))
        XCTAssertEqual(library.books.count, 1)
        try library.activate(subject: "")
        XCTAssertEqual(guest, library.current)
        XCTAssertEqual(try Data(contentsOf: guest.store.url), original)
        let reopened = Library(root: root)
        try reopened.activate(subject: "account-a")
        XCTAssertEqual(reopened.current, privateBoard)
        XCTAssertEqual(try reopened.current.store.load().zoom, 3)
        XCTAssertEqual(reopened.books.last, copy)
        XCTAssertEqual(try copy.store.load().zoom, 1.5)
    }

    @MainActor
    func testCorruptWorkspaceDoesNotReplaceActiveLibrary() throws {
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root)
        let guest = library.current
        try library.activate(subject: "account")
        let index = library.current.directory.appending(path: "Library.json")
        try library.activate(subject: "")
        let invalid = Data("invalid".utf8)
        try invalid.write(to: index)
        XCTAssertThrowsError(try library.activate(subject: "account"))
        XCTAssertEqual(library.workspace, "")
        XCTAssertEqual(library.current, guest)
        XCTAssertEqual(try Data(contentsOf: index), invalid)
    }

    @MainActor
    func testSessionLossStopsAtUnsavedNotebookAndRetries() throws {
        let library = Library(root: store.url.deletingLastPathComponent())
        let guest = library.current
        try library.activate(subject: "account")
        let privateBoard = library.current
        let account = CloudAccount()
        var canSave = false
        account.configureSync(id: privateBoard.id, title: privateBoard.name, library: library,
                              save: { canSave }) { XCTFail("Must not export"); return Data() }
        XCTAssertTrue(account.workspaceLocked)
        XCTAssertFalse(account.backupEnabled)
        XCTAssertEqual(library.current, privateBoard)
        canSave = true
        account.retryWorkspace()
        XCTAssertFalse(account.workspaceLocked)
        XCTAssertEqual(library.current, guest)
        XCTAssertFalse(account.hasSource)
    }

    @MainActor
    func testChooseGuestCopyWithoutChangingGuestOrActiveBoard() async throws {
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root)
        try library.create(Board(zoom: 2.5, inkGroups: ["1": "group"]), title: "选中的画板")
        let guest = library.current
        let source = try Data(contentsOf: guest.store.url)
        try library.create(Board(), title: "已归档")
        let archived = library.current
        try library.archive(archived)
        try library.create(Board(), title: "未选中")
        let untouched = library.current
        let index = root.appending(path: "Library.json")
        let initial = try Data(contentsOf: index)
        try library.activate(subject: "owner")
        let active = library.current
        let candidates = try library.guestCandidates()
        XCTAssertTrue(candidates.contains(guest))
        XCTAssertFalse(candidates.contains(archived))
        let added = try await library.copyGuests([guest.id], into: Library.key("owner")) { true }
        let copy = try XCTUnwrap(added.first)
        XCTAssertEqual(added.count, 1)
        XCTAssertEqual(library.current, active)
        XCTAssertNotEqual(copy.id, guest.id)
        XCTAssertNotEqual(copy.directory, guest.directory)
        XCTAssertEqual(copy.name, guest.name)
        XCTAssertEqual(try Data(contentsOf: copy.store.url), source)
        XCTAssertEqual(try copy.store.load().inkGroups, ["1": "group"])
        XCTAssertFalse(library.books.contains { $0.name == untouched.name })
        XCTAssertEqual(try Data(contentsOf: guest.store.url), source)
        XCTAssertEqual(try Data(contentsOf: index), initial)
        try library.activate(subject: "another-account")
        XCTAssertFalse(library.books.contains(copy))
    }

    @MainActor
    func testGuestCopyCancelledAfterStagingAndFailedBatchLeaveNoVisibleOrOrphanedCopies() async throws {
        let library = Library(root: store.url.deletingLastPathComponent())
        try library.create(Board(), title: "second")
        let second = library.current
        try library.create(Board(), title: "first")
        let first = library.current
        let original = try Data(contentsOf: first.store.url)
        try library.activate(subject: "owner")
        let directory = library.current.directory
        let before = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        let owner = library.workspace
        var checks = 0
        do {
            try await library.copyGuests([first.id], into: owner) {
                checks += 1
                return checks < 3
            }
            XCTFail("A stale confirmation must cancel before indexing")
        } catch is CancellationError {}
        XCTAssertEqual(checks, 3)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted(), before)
        let damaged = Data([0, 1, 2, 3])
        try damaged.write(to: second.store.url)
        do {
            try await library.copyGuests([first.id, second.id], into: owner) { true }
            XCTFail("A corrupt file must reject the entire selection")
        } catch {}
        XCTAssertEqual(library.books.count, 1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted(), before)
        XCTAssertEqual(try Data(contentsOf: first.store.url), original)
        XCTAssertEqual(try Data(contentsOf: second.store.url), damaged)
        try library.activate(subject: "other")
        do {
            try await library.copyGuests([first.id], into: owner) { true }
            XCTFail("A different account must not accept a previous selection")
        } catch is CancellationError {}
        XCTAssertEqual(library.books.count, 1)
    }

    @MainActor
    func testSyncHistoryKeepsNativeInkRecoverableAndScoped() throws {
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root)
        try library.activate(subject: "fixture-a")
        let first = library.current
        let original = Board(drawing: sample(), zoom: 3, inkGroups: ["sample": "group"])
        try first.store.save(original)
        let oldCanvas = library.canvasID
        try library.installSync(Board(zoom: 2), title: "远端", expected: first, reason: "merge")
        XCTAssertNotEqual(library.canvasID, oldCanvas)
        XCTAssertEqual(library.current.id, first.id)
        XCTAssertEqual(library.current.name, "远端")
        XCTAssertEqual(try first.store.load().zoom, 2)
        let entry = try XCTUnwrap(library.revisions().first)
        let restore = try library.restore(entry)
        XCTAssertNotEqual(restore.id, first.id)
        XCTAssertEqual(try restore.store.load().drawing.strokes.count, 1)
        XCTAssertEqual(try restore.store.load().inkGroups, original.inkGroups)
        XCTAssertEqual(try restore.store.load().zoom, 3)
        XCTAssertEqual(library.current.id, first.id)
        XCTAssertThrowsError(try library.installSync(Board(), title: "过时", expected: first, reason: "merge"))
        try library.activate(subject: "fixture-b")
        XCTAssertTrue(try library.revisions().isEmpty)
        XCTAssertThrowsError(try library.restore(entry))
        XCTAssertEqual(try first.store.load().zoom, 2)
    }
}

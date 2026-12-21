import XCTest
import SwiftUI
@testable import MilesWrite

extension SettingsTests {
    @MainActor
    func testRecentWidgetReusesOnlyUnchangedProtectedPublication() throws {
        let access = StudyAccess()
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let rows = ["科学", "Chemistry", "歷史", "Fourth"].map { StudyAccess.Item(id: UUID(), title: $0) }
        var reloads = 0
        func publish(_ books: [StudyAccess.Item], _ workspace: String = "local", reuse: Bool = true) {
            access.publishRecent(books, enabled: true, workspace: workspace, file: file,
                                 allowReuse: reuse) { reloads += 1 }
        }
        // Probe independently. A product regression must never turn into a capability skip.
        let probe = file.appendingPathExtension("probe")
        defer { try? FileManager.default.removeItem(at: probe) }
        try Data([1]).write(to: probe, options: [.atomic, .completeFileProtection])
        func complete(_ url: URL) throws -> Bool {
            let raw = try FileManager.default.attributesOfItem(atPath: url.path)[.protectionKey]
            return raw as? FileProtectionType == .complete || raw as? String == FileProtectionType.complete.rawValue
        }
        try XCTSkipUnless(try complete(probe), "Independent volume probe lacks complete file protection")
        publish(rows, reuse: false)
        XCTAssertTrue(try complete(file))
        let unchanged = try Data(contentsOf: file)
        publish(Array(rows.prefix(3)) + [StudyAccess.Item(id: UUID(), title: "Changed fourth")])
        XCTAssertEqual(reloads, 1)
        XCTAssertEqual(try Data(contentsOf: file), unchanged)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                              ofItemAtPath: file.path)
        publish(rows) // readable but downgraded protection must be repaired
        XCTAssertEqual(reloads, 2)
        let repaired = try FileManager.default.attributesOfItem(atPath: file.path)[.protectionKey]
        XCTAssertTrue(repaired as? FileProtectionType == .complete ||
                      repaired as? String == FileProtectionType.complete.rawValue)
        publish(rows, "another-workspace")
        XCTAssertEqual(reloads, 3)
        publish(rows, "another-workspace", reuse: false) // initial delivery from another scene
        XCTAssertEqual(reloads, 4)
        publish([rows[1], rows[0], rows[2]], "another-workspace")
        XCTAssertEqual(reloads, 5)
        XCTAssertEqual(try JSONDecoder().decode([StudyAccess.Item].self, from: Data(contentsOf: file)),
                       [rows[1], rows[0], rows[2]])
    }

    @MainActor
    func testRecentWidgetRepairsMissingOrCorruptFileAndAlwaysRevokes() throws {
        let access = StudyAccess()
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let rows = [StudyAccess.Item(id: UUID(), title: "Test notebook")]
        var reloads = 0
        func publish(_ list: [StudyAccess.Item], enabled: Bool = true) {
            access.publishRecent(list, enabled: enabled, workspace: "local", file: file,
                                 allowReuse: true) { reloads += 1 }
        }
        publish(rows)
        let first = try Data(contentsOf: file)
        try Data(repeating: 0x20, count: first.count).write(to: file, options: [.atomic, .completeFileProtection])
        publish(rows)
        XCTAssertEqual(reloads, 2)
        XCTAssertEqual(try JSONDecoder().decode([StudyAccess.Item].self, from: Data(contentsOf: file)), rows)
        try FileManager.default.removeItem(at: file)
        publish(rows)
        XCTAssertEqual(reloads, 3)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        publish(rows, enabled: false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        publish(rows)
        publish([]) // workspace lock or an empty authorized shelf
        XCTAssertEqual(reloads, 6)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    @MainActor
    func testStudyRequestsWaitForSaveAndDispatchInOrderExactlyOnce() throws {
        let access = StudyAccess()
        access.send(.create("Revision"))
        access.send(.search("quadratic"))
        let first = try XCTUnwrap(access.request?.id)
        XCTAssertFalse(access.canDispatchRequest(id: first, workspace: "account", boardSaved: false))
        access.activateRequests(in: "account")

        var events: [String] = []
        let route: (StudyAccess.Action) -> Void = { action in
            switch action {
            case .create(let title): events.append("create:" + title)
            case .search(let term): events.append("search:" + term)
            default: XCTFail("Unexpected request")
            }
        }
        access.dispatchRequest(id: first, workspace: "account", boardSaved: false, save: {
            events.append("save failed")
            return false
        }, route: route)
        XCTAssertEqual(events, ["save failed"])
        XCTAssertEqual(access.request?.id, first)
        XCTAssertFalse(access.canDispatchRequest(id: first, workspace: "account", boardSaved: false))
        XCTAssertTrue(access.canDispatchRequest(id: first, workspace: "account", boardSaved: true))

        let save = { events.append("saved"); return true }
        access.dispatchRequest(id: first, workspace: "account", boardSaved: true, save: save, route: route)
        access.dispatchRequest(id: first, workspace: "account", boardSaved: true, save: save, route: route)
        let next = try XCTUnwrap(access.request?.id)
        XCTAssertNotEqual(first, next)
        access.dispatchRequest(id: next, workspace: "account", boardSaved: true, save: save, route: route)
        XCTAssertEqual(events, ["save failed", "saved", "create:Revision", "saved", "search:quadratic"])
        XCTAssertNil(access.request)
    }

    @MainActor
    func testStudyRequestCannotRouteAcrossWorkspaces() throws {
        let access = StudyAccess()
        access.activateRequests(in: "guest")
        access.send(.search("private query"))
        let request = try XCTUnwrap(access.request?.id)
        access.dispatchRequest(id: request, workspace: "guest", boardSaved: false, save: {
            access.updateRequestWorkspace("account")
            access.send(.questions)
            return true
        }, route: { _ in XCTFail("Old request crossed a workspace boundary") })
        let next = try XCTUnwrap(access.request?.id)
        XCTAssertNotEqual(next, request)
        XCTAssertFalse(access.canDispatchRequest(id: next, workspace: "guest", boardSaved: true))
        XCTAssertTrue(access.canDispatchRequest(id: next, workspace: "account", boardSaved: true))
    }

    @MainActor
    func testSelectedNotebookShortcutIsRevocableAndNeverRoutesByTitle() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = FileManager.default.temporaryDirectory.appending(path: suite)
        defer { try? FileManager.default.removeItem(at: root) }
        let shelf = Library(root: root)
        let account = CloudAccount(configuration: .ephemeral, stateDirectory: root)
        @MainActor final class Availability {
            var ready = true
            var unlocked = true
        }
        let state = Availability()
        let access = NotebookShortcutAccess(defaults: defaults, routingReady: { state.ready },
                                            protectedDataAvailable: { state.unlocked }, refreshParameters: {})
        access.bind(library: shelf, account: account)
        let book = shelf.current.id
        @MainActor func share(_ enabled: Bool) {
            access.setShared(enabled, book: book, workspace: "", library: shelf, account: account)
        }

        XCTAssertTrue(access.choices(matching: "", limit: 20).isEmpty)
        share(true)
        let handle = try XCTUnwrap(access.choices(matching: "", limit: 20).first?.id)
        XCTAssertNotEqual(handle, book)
        try shelf.rename("New private title")
        XCTAssertEqual(access.choices(matching: "private", limit: 20).first?.id, handle)
        state.ready = false
        XCTAssertTrue(access.choices(matching: "", limit: 20).isEmpty)
        XCTAssertNil(try XCTUnwrap(access.entities(for: [handle]).first).name)
        XCTAssertTrue(access.entities(for: [book]).isEmpty)
        state.unlocked = false
        XCTAssertFalse(access.canRequest(handle))
        state.unlocked = true
        state.ready = true

        try shelf.activate(subject: "another-account")
        XCTAssertNil(access.notebook(for: handle, library: shelf, account: account))
        XCTAssertTrue(access.entities(for: [handle]).isEmpty)
        try shelf.activate(subject: "")
        XCTAssertEqual(access.notebook(for: handle, library: shelf, account: account)?.id, book)
        share(false)
        share(true)
        XCTAssertFalse(access.canRequest(handle))
        let replacement = try XCTUnwrap(access.choices(matching: "", limit: 20).first?.id)
        XCTAssertNotEqual(replacement, handle)
        try shelf.archive(shelf.current)
        XCTAssertNil(access.notebook(for: replacement, library: shelf, account: account))
        XCTAssertTrue(access.entities(for: [replacement]).isEmpty)
    }

    @MainActor
    func testSpotlightResultNeverResolvesAgainstAnotherWorkspaceOrLegacyUUID() throws {
        let book = Notebook(id: UUID(), name: "Sample", filename: "sample.mwpk")
        let guest = StudyAccess.SpotlightLink(owner: StudyAccess.SpotlightLink.ownerKey(""), bookID: book.id)
        let link = try XCTUnwrap(StudyAccess.SpotlightLink(identifier: guest.identifier))
        XCTAssertEqual(link, guest)
        XCTAssertEqual(link.resolve(in: [book], workspace: "", enabled: true, locked: false)?.id, book.id)
        XCTAssertNil(link.resolve(in: [book], workspace: "another", enabled: true, locked: false))
        XCTAssertNil(link.resolve(in: [book], workspace: "", enabled: false, locked: false))
        XCTAssertNil(link.resolve(in: [book], workspace: "", enabled: true, locked: true))
        var archived = book
        archived.archived = true
        XCTAssertNil(link.resolve(in: [archived], workspace: "", enabled: true, locked: false))
        XCTAssertNil(link.resolve(in: [], workspace: "", enabled: true, locked: false))
        XCTAssertNil(StudyAccess.SpotlightLink(identifier: book.id.uuidString))
        let malformed = "board-v2." + String(repeating: "g", count: 64) + "." + book.id.uuidString
        XCTAssertNil(StudyAccess.SpotlightLink(identifier: malformed))
    }

    @MainActor
    func testSpotlightBookLookupIsSingleUseAndNeverCrossesAChangedOwnerOrCanvas() throws {
        let access = StudyAccess(), book = Notebook(id: UUID(), name: "Synthetic", filename: "sample.mwpk")
        let other = Notebook(id: UUID(), name: "Other", filename: "other.mwpk")
        let scope = "synthetic-student", canvas = "first"
        let link = StudyAccess.SpotlightLink(owner: StudyAccess.SpotlightLink.ownerKey(scope), bookID: book.id)
        access.activateRequests(in: scope)
        func issue() throws -> StudyAccess.SpotlightLanding {
            access.rememberOpenedSpotlightItem(link, workspace: scope, canvas: canvas, generation: 3)
            return try XCTUnwrap(access.spotlightLanding)
        }
        let first = try issue()
        func matches(_ book: Notebook, workspace: String = "synthetic-student", canvas: String = "first",
                     generation: UInt64 = 3, enabled: Bool = true, locked: Bool = false) -> Bool {
            first.matches(book, workspace: workspace, canvas: canvas, generation: generation, enabled: enabled, locked: locked)
        }
        XCTAssertTrue(matches(book))
        XCTAssertFalse(matches(other))
        XCTAssertFalse(matches(book, workspace: "other"))
        XCTAssertFalse(matches(book, canvas: "reloaded"))
        XCTAssertFalse(matches(book, generation: 4))
        XCTAssertFalse(matches(book, enabled: false))
        XCTAssertFalse(matches(book, locked: true))
        var archived = book; archived.archived = true
        XCTAssertFalse(matches(archived))
        let second = try issue()
        access.clearLanding(first.id)
        XCTAssertEqual(access.spotlightLanding?.id, second.id)
        access.clearLanding(second.id)
        XCTAssertNil(access.spotlightLanding)
        _ = try issue()
        access.send(.library)
        XCTAssertNil(access.spotlightLanding)
        _ = try issue()
        access.updateRequestWorkspace("another-owner")
        XCTAssertNil(access.spotlightLanding)
        access.rememberOpenedSpotlightItem(link, workspace: "another-owner", canvas: canvas, generation: 3)
        XCTAssertNil(access.spotlightLanding)
    }

    @MainActor
    func testSpotlightContinuationUsesOnlyABoundedNonemptySearchTerm() {
        XCTAssertNil(StudyAccess.continuationText("  \n "))
        XCTAssertEqual(StudyAccess.continuationText("  機會成本 opportunity cost\n"), "機會成本 opportunity cost")
        let long = String(repeating: "問", count: 150)
        XCTAssertEqual(StudyAccess.continuationText(long), String(long.prefix(96)))
    }

    @MainActor
    func testWidgetReuseRechecksScopeProtectionAndCurrentFileEvenOnSimulator() throws {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let rows = ["A", "B", "C", "D"].map { StudyAccess.Item(id: UUID(), title: $0) }
        let access = StudyAccess()
        var reloads = 0
        func publish(_ books: [StudyAccess.Item], _ scope: String = "one",
                     protection: FileProtectionType? = .complete, enabled: Bool = true) {
            access.publishRecent(books, enabled: enabled, workspace: scope, file: file, allowReuse: true,
                attributesAt: { path in
                    guard let protection else { throw CocoaError(.fileReadNoPermission) }
                    var attrs = try FileManager.default.attributesOfItem(atPath: path)
                    attrs[.protectionKey] = protection
                    return attrs
                }) { reloads += 1 }
        }
        publish(rows)
        publish(Array(rows.prefix(3)) + [.init(id: UUID(), title: "Other fourth")])
        XCTAssertEqual(reloads, 1)
        let bytes = try Data(contentsOf: file)
        publish(rows, protection: nil)
        XCTAssertEqual(reloads, 2)
        publish(rows, protection: .completeUntilFirstUserAuthentication)
        XCTAssertEqual(reloads, 3)
        try Data(repeating: 32, count: bytes.count).write(to: file, options: .atomic)
        publish(rows)
        XCTAssertEqual(reloads, 4)
        XCTAssertEqual(try JSONDecoder().decode([StudyAccess.Item].self, from: Data(contentsOf: file)), Array(rows.prefix(3)))
        publish(rows, "two")
        XCTAssertEqual(reloads, 5)
        publish([rows[1], rows[0]], "two")
        XCTAssertEqual(reloads, 6)
        XCTAssertEqual(try JSONDecoder().decode([StudyAccess.Item].self, from: Data(contentsOf: file)), [rows[1], rows[0]])
        publish(rows, "two", enabled: false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        publish(rows, "two")
        XCTAssertEqual(reloads, 8)
    }
}

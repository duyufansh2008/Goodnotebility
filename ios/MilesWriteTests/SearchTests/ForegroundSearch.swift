import SwiftUI
import UIKit
import XCTest
@testable import MilesWrite

#if DEBUG && targetEnvironment(simulator)
extension SearchTests {
    @MainActor
    func testForegroundSearchOnlyRefreshesForRecognitionInsideItsScope() async throws {
        for scope in [BoardSearchScope.current, .category("Physics"), .all] {
            try await checkForegroundSearch(scope)
        }
    }

}

// Temporary additional coverage for the fixed native services diagnostic.
// Keep the original SearchTests case as well. No changes to the runner or selectors.
extension NativeServicesTests {
    @MainActor
    func testForegroundWindowScopesWithNativeIndexNotifications() async throws {
        for area in [BoardSearchScope.current, .category("Physics"), .all] {
            try await checkForegroundSearch(area)
        }
    }
}

extension XCTestCase {
    @MainActor
    fileprivate func checkForegroundSearch(_ area: BoardSearchScope) async throws {
        let fixture = UUID()
        let folder = URL.temporaryDirectory.appending(path: fixture.uuidString)
        let preferences = try XCTUnwrap(UserDefaults(suiteName: fixture.uuidString))
        let index = BoardSearchIndex()
        defer { preferences.removePersistentDomain(forName: fixture.uuidString) }
        addTeardownBlock {
            // The hosting controller may still retain the probe at teardown.
            // Close SQLite before removing its directory, even on a timeout.
            await index.closeWorkspace()
            if FileManager.default.fileExists(atPath: folder.path) {
                try FileManager.default.removeItem(at: folder)
            }
        }
        // Search cached handwriting while automatic recognition is paused.
        preferences.set(true, forKey: "localOCR")
        preferences.set(true, forKey: "lowPower")
        preferences.set(false, forKey: "imageOCR")
        preferences.set(false, forKey: "semanticSearch")
        let a = Notebook(id: UUID(), name: "Gyroscope", filename: "a.mwpk", category: "Physics", directory: folder)
        let b = Notebook(id: UUID(), name: "Exercises", filename: "b.mwpk", category: "Math", directory: folder)
        let source = Board()
        try a.store.save(source)
        try b.store.save(Board())
        let target = area == .all ? b : a
        let row = BoardSearchIndex.Entry(text: "gyroscope notes", label: "ink", point: .zero,
                                         bounds: CGRect(x: 0, y: 0, width: 80, height: 30))
        // Leave exactly the in-scope target missing. The other notebook has finished indexing.
        try await index.seedForegroundRecognition(area == .all ? a : b, rows: area == .all ? [] : [row], fixture: fixture)
        let title = SearchHit(book: a, snippet: a.name, label: "title", point: source.center, block: nil, page: nil)
        let route = try XCTUnwrap(SearchResume.route(title, bounds: nil, query: "gyroscope", area: area,
            source: .all, current: a.id, document: nil, page: nil, books: [a, b]))
        var search = BoardSearch(books: [a, b], current: area == .current ? b : a, navigate: { _, _, _ in
            XCTFail("An index notification must not open a result.")
        }, resume: route.1)
        let initial = XCTestExpectation(description: "First title hit in \(area)")
        let ignored = XCTestExpectation(description: "Out-of-scope notice delivered in \(area)")
        let refreshed = XCTestExpectation(description: "New handwriting hit in \(area)")
        var queries = [Int]()
        var firstIDs = [UUID]()
        search.foregroundProbe = .init(index: index, started: { queries.append($0) }, received: { id, revision, ids, settled in
            guard area != .all, id == b.id else { return }
            XCTAssertEqual(revision, 0, "\(area)")
            XCTAssertEqual(ids, firstIDs, "\(area)")
            XCTAssertTrue(settled, "Result was cleared or became busy in \(area)")
            XCTAssertEqual(queries, [0], "\(area)")
            ignored.fulfill()
        }, displayed: { scope, revision, ids, owners, inkOwners, ready, coverage in
            XCTAssertEqual(scope, area)
            XCTAssertTrue(ready, "Unexpected progress or read error in \(area)")
            if revision == 0 {
                XCTAssertEqual(owners, [a.id])
                XCTAssertTrue(inkOwners.isEmpty)
                XCTAssertEqual(coverage, .paused)
                firstIDs = ids
                initial.fulfill()
            } else {
                XCTAssertEqual(revision, 1)
                XCTAssertEqual(owners.count, 2)
                XCTAssertEqual(inkOwners, [target.id])
                XCTAssertEqual(Set(owners), Set([a.id, target.id]))
                XCTAssertNil(coverage)
                refreshed.fulfill()
            }
        })

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        // This UIKit window has no SwiftUI App scene to supply scenePhase.
        // Only host on a real foreground scene and verify it stays active.
        let phase: ScenePhase = scene.activationState == .foregroundActive ? .active : .inactive
        let host = UIHostingController(rootView: search.defaultAppStorage(preferences)
            .environment(\.scenePhase, phase))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        window.layoutIfNeeded()

        @MainActor
        func completed(_ event: XCTestExpectation) async -> Bool {
            let result = await XCTWaiter.fulfillment(of: [event], timeout: 8)
            XCTAssertEqual(scene.activationState, .foregroundActive)
            XCTAssertTrue(host.view.window === window && window.isKeyWindow)
            XCTAssertEqual(result, .completed, "\(event.description) failed. Query revisions \(queries)")
            return result == .completed
        }
        guard await completed(initial) else { return }
        XCTAssertTrue(host.view.window === window && window.isKeyWindow)
        XCTAssertEqual(firstIDs.count, 1)
        XCTAssertEqual(queries, [0])
        if area != .all {
            NotificationCenter.default.post(name: .inkIndexReady, object: b.id)
            guard await completed(ignored) else { return }
        }
        try await index.seedForegroundRecognition(target, rows: [row], fixture: fixture)
        NotificationCenter.default.post(name: .inkIndexReady, object: target.id)
        guard await completed(refreshed) else { return }
        XCTAssertEqual(queries, [0, 1], "Expected exactly one refresh in \(area)")
        XCTAssertTrue(host.view.window === window && window.isKeyWindow)
    }
}
#endif

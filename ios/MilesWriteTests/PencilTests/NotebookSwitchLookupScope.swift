import Foundation
import XCTest
@testable import MilesWrite

extension PencilTests {
    @MainActor
    func testNotebookLookupSearchesRecentAndOlderWithinCurrentWorkspace() {
        let workspace = URL(fileURLWithPath: "/fixture-courses")
        func book(_ name: String, _ category: String? = nil) -> Notebook {
            Notebook(id: UUID(), name: name, filename: UUID().uuidString + ".mwpk",
                     category: category, directory: workspace)
        }
        let current = book("Lecture", "Math"), recent = book("Lecture", "Physics"), third = book("Exercise", "Physics")
        let older = (1...6).map { book("Study \($0)") }
        var archived = book("Lecture", "Physics")
        archived.archived = true
        var foreign = book("Lecture", "Physics")
        foreign.directory = URL(fileURLWithPath: "/other-fixture-courses")
        let books = [current, recent, third] + older + [archived, foreign]
        let entries = NotebookSwitchEntry.choices(books, copy: .english, locale: Locale(identifier: "en_US"))
        XCTAssertFalse(NotebookSwitchEntry.needsLookup(8, owner: 1))
        XCTAssertTrue(NotebookSwitchEntry.needsLookup(9, owner: 1))
        XCTAssertFalse(NotebookSwitchEntry.needsLookup(9, owner: nil))
        func ids(_ query: String) -> [UUID] {
            NotebookSwitchEntry.lookupMatches(entries, current: current, query: query).map(\.id)
        }
        XCTAssertEqual(ids(""), older.map(\.id))
        XCTAssertEqual(ids("  \n "), older.map(\.id))
        XCTAssertEqual(ids("Math Lecture"), [current.id])
        XCTAssertEqual(ids("Lecture"), [current.id, recent.id])
        XCTAssertEqual(ids("Physics"), [recent.id, third.id])
        XCTAssertEqual(ids("Physics Lecture"), [recent.id])
        XCTAssertEqual(ids("Exercise"), [third.id])
        XCTAssertEqual(ids("Study 6"), [older[5].id])
        XCTAssertTrue(ids("no match").isEmpty)
        XCTAssertEqual(ids(""), older.map(\.id))
    }

    @MainActor
    func testNotebookLookupNeverReopensCurrentOrChangesWorkspaceFromSearchSnapshot() {
        let directory = URL(fileURLWithPath: "/fixture-workspace")
        let current = Notebook(id: UUID(), name: "Lecture", filename: "a.mwpk", directory: directory)
        let target = Notebook(id: UUID(), name: "Lecture", filename: "b.mwpk", directory: directory)
        XCTAssertEqual(NotebookSwitchEntry.lookupDestination(target, current: current, in: [current, target]), target)
        XCTAssertNil(NotebookSwitchEntry.lookupDestination(current, current: current, in: [current, target]))
        var changed = target
        changed.directory = URL(fileURLWithPath: "/foreign-workspace")
        XCTAssertNil(NotebookSwitchEntry.lookupDestination(changed, current: current, in: [current, changed]))
        XCTAssertNil(NotebookSwitchEntry.lookupDestination(target, current: current, in: [current, changed]))
        changed = target
        changed.archived = true
        XCTAssertNil(NotebookSwitchEntry.lookupDestination(target, current: current, in: [current, changed]))
        changed = target
        changed.filename = "replaced.mwpk"
        XCTAssertNil(NotebookSwitchEntry.lookupDestination(target, current: current, in: [current, changed]))
        XCTAssertNil(NotebookSwitchEntry.lookupDestination(target, current: current, in: [current]))
    }
}

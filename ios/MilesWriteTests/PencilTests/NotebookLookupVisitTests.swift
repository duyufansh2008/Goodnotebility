import Foundation
import XCTest
@testable import MilesWrite

extension PencilTests {
    @MainActor
    func testNotebookLookupVisitOnlyDeliversOneExactSelectionAfterDismissal() {
        let directory = URL(fileURLWithPath: "/fixture-notebook-lookup")
        let book = Notebook(id: UUID(), name: "Lecture", filename: "lecture.mwpk", directory: directory)
        let later = Notebook(id: UUID(), name: "Study", filename: "study.mwpk", directory: directory)
        let other = Notebook(id: UUID(), name: "Other", filename: "other.mwpk", directory: directory)
        let owner = NotebookLookupVisit.Owner(opening: UUID(), canvas: "source", workspace: "local",
                                               generation: 1, book: book.id, directory: directory, filename: book.filename)
        let entries = [NotebookSwitchEntry(book: book, title: book.name),
                       NotebookSwitchEntry(book: later, title: later.name)]
        let books = [book, later, other]
        var visit = NotebookLookupVisit(owner: owner, entries: entries)
        XCTAssertTrue(owner.owns(book))
        XCTAssertFalse(owner.owns(other))
        // A row cannot authorize writing, switching to the current book or
        // substituting a result which was absent from this visit.
        XCTAssertFalse(visit.choose(book, ownedBy: owner, books: books))
        XCTAssertFalse(visit.choose(other, ownedBy: owner, books: books))
        XCTAssertFalse(visit.choose(later, ownedBy: nil, books: books))
        var replacement = later
        replacement.filename = "replacement.mwpk"
        XCTAssertFalse(visit.choose(replacement, ownedBy: owner, books: [book, replacement]))
        XCTAssertFalse(visit.choose(later, ownedBy: owner, books: [book, replacement]))
        replacement = later
        replacement.directory = URL(fileURLWithPath: "/other-workspace")
        XCTAssertFalse(visit.choose(later, ownedBy: owner, books: [book, replacement]))
        replacement = later
        replacement.archived = true
        XCTAssertFalse(visit.choose(later, ownedBy: owner, books: [book, replacement]))
        XCTAssertTrue(visit.choose(later, ownedBy: owner, books: books))
        XCTAssertFalse(visit.choose(other, ownedBy: owner, books: books))
        XCTAssertEqual(visit.finish(ownedBy: owner, books: books), later)
        XCTAssertNil(visit.finish(ownedBy: owner, books: books))
        XCTAssertFalse(visit.choose(later, ownedBy: owner, books: books))
    }

    @MainActor
    func testNotebookLookupVisitDropsCancelledRevokedOrReplacedSelection() {
        let directory = URL(fileURLWithPath: "/fixture-notebook-lookup")
        let book = Notebook(id: UUID(), name: "Lecture", filename: "lecture.mwpk", directory: directory)
        let later = Notebook(id: UUID(), name: "Study", filename: "study.mwpk", directory: directory)
        let source = NotebookLookupVisit.Owner(opening: UUID(), canvas: "source", workspace: "local",
                                                generation: 1, book: book.id, directory: directory, filename: book.filename)
        let next = NotebookLookupVisit.Owner(opening: UUID(), canvas: source.canvas, workspace: "other",
                                              generation: 2, book: book.id, directory: directory, filename: book.filename)
        let entries = [NotebookSwitchEntry(book: later, title: later.name)]
        let books = [book, later]
        var cancelled = NotebookLookupVisit(owner: source, entries: entries)
        XCTAssertNil(cancelled.finish(ownedBy: source, books: books))
        XCTAssertFalse(cancelled.choose(later, ownedBy: source, books: books))
        var revoked = NotebookLookupVisit(owner: source, entries: entries)
        XCTAssertTrue(revoked.choose(later, ownedBy: source, books: books))
        revoked.cancel()
        // Even if the old desk becomes current again, this visit is finished.
        XCTAssertNil(revoked.finish(ownedBy: source, books: books))
        var switched = NotebookLookupVisit(owner: source, entries: entries)
        XCTAssertTrue(switched.choose(later, ownedBy: source, books: books))
        XCTAssertNil(switched.finish(ownedBy: next, books: books))
        XCTAssertNil(switched.finish(ownedBy: source, books: books))
        var disappeared = NotebookLookupVisit(owner: source, entries: entries)
        XCTAssertTrue(disappeared.choose(later, ownedBy: source, books: books))
        var unavailable = later
        unavailable.archived = true
        XCTAssertNil(disappeared.finish(ownedBy: source, books: [book, unavailable]))
        var changedSource = book
        changedSource.filename = "new-source.mwpk"
        XCTAssertFalse(source.owns(changedSource))
    }
}

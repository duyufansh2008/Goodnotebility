import Foundation
import XCTest
@testable import MilesWrite

extension PencilTests {
    @MainActor
    func testLargeNotebookSwitchSearchUsesNamesAndCoursesWithoutAuthorizingStaleBooks() throws {
        let math = Notebook(id: UUID(), name: "Lecture", filename: "math.mwpk", category: "Math")
        let physics = Notebook(id: UUID(), name: "Lecture", filename: "physics.mwpk", category: "Physics")
        let unique = Notebook(id: UUID(), name: "Exercise", filename: "exercise.mwpk", category: "Physics")
        var archived = Notebook(id: UUID(), name: "Lecture", filename: "archived.mwpk", category: "Physics")
        archived.archived = true
        let older = (1...97).map {
            Notebook(id: UUID(), name: "Study \($0)", filename: "study-\($0).mwpk")
        }
        let books = [math, physics, unique, archived] + older
        let choices = NotebookSwitchEntry.choices(books, copy: .english, locale: Locale(identifier: "en_US"))
        XCTAssertEqual(choices.count, 100)
        XCTAssertFalse(NotebookSwitchEntry.needsLookup(8, owner: 1))
        XCTAssertTrue(NotebookSwitchEntry.needsLookup(9, owner: 1))
        XCTAssertFalse(NotebookSwitchEntry.needsLookup(100, owner: nil), "Active text input or other conflicting surface keeps the old direct menu.")
        XCTAssertEqual(choices.prefix(3).map(\.id), [math.id, physics.id, unique.id])
        XCTAssertEqual(NotebookSwitchEntry.matching(choices, query: "Physics Lecture").map(\.id), [physics.id])
        XCTAssertEqual(NotebookSwitchEntry.matching(choices, query: "physics").map(\.id), [physics.id, unique.id])
        XCTAssertEqual(NotebookSwitchEntry.matching(choices, query: "  ").map(\.id), choices.map(\.id))
        XCTAssertEqual(NotebookSwitchEntry.matching(Array(choices.dropFirst(3)), query: "Study 97").first?.id,
                       older.last?.id)
        XCTAssertEqual(NotebookSwitchEntry.destination(physics, in: books), physics)
        var changed = physics
        changed.archived = true
        XCTAssertNil(NotebookSwitchEntry.destination(physics, in: [changed]))
        changed.archived = false
        changed.filename = "replacement.mwpk"
        XCTAssertNil(NotebookSwitchEntry.destination(physics, in: [changed]))
        changed = physics
        changed.directory = URL(fileURLWithPath: "/different-workspace")
        XCTAssertNil(NotebookSwitchEntry.destination(physics, in: [changed]))
        XCTAssertNil(NotebookSwitchEntry.destination(physics, in: [math]))
    }

    @MainActor
    func testSwitchMenuDistinguishesCoursesAndCopiesWithoutRenamingOrReordering() throws {
        func book(_ course: String?, name: String = "Notes") -> Notebook {
            Notebook(id: UUID(), name: name, filename: UUID().uuidString, category: course)
        }
        let physics = book("Physics"), math = book("Math")
        let plain = book(nil), custom = book("Uncategorized")
        let copy1 = book("History"), copy2 = book("History")
        var archived = book("Drafts", name: "Memo")
        archived.archived = true
        let unique = book("Studio", name: "Memo")
        let numbered = book(nil, name: "(1) History · Notes")
        let books = [physics, math, archived, plain, custom, copy1, copy2, numbered, unique]
        let locale = Locale(identifier: "en_US")
        let items = NotebookSwitchEntry.choices(books, copy: .english, locale: locale)
        XCTAssertEqual(items.map(\.book), books.filter { !$0.archived })
        XCTAssertEqual(items.prefix(2).map(\.title), ["Physics · Notes", "Math · Notes"])
        XCTAssertEqual(items.last?.title, unique.name)
        XCTAssertEqual(Set(items.map(\.title)).count, 8)
        let captions = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.title) })
        XCTAssertEqual(captions[plain.id], "Uncategorized, System · Notes")
        XCTAssertEqual(captions[custom.id], "Uncategorized, Custom · Notes")
        XCTAssertEqual(captions[numbered.id], numbered.name)
        XCTAssertEqual(Set([copy1, copy2].compactMap { captions[$0.id] }), ["(2) History · Notes", "(3) History · Notes"])
        let moved = NotebookSwitchEntry.choices(Array(books.reversed()), copy: .english, locale: locale)
        XCTAssertEqual(moved.map(\.id), Array(items.reversed().map(\.id)))
        for item in moved {
            XCTAssertEqual(item.title, captions[item.id])
            XCTAssertFalse(item.title.contains(item.book.filename))
            XCTAssertFalse(item.title.contains(item.id.uuidString))
        }
        XCTAssertEqual(NotebookSwitchEntry.choices([unique, archived], copy: .english, locale: locale).map(\.title), ["Memo"])
    }
}

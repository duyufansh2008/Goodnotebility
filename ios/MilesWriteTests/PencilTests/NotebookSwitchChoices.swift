import Foundation
import XCTest
@testable import MilesWrite

extension PencilTests {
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

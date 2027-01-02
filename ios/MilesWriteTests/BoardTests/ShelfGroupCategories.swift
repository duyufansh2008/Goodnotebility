import XCTest
@testable import MilesWrite

extension BoardTests {
    @MainActor
    func testBatchCategoryTargetSelectionDoesNotMoveOrRecreateUntilExplicitlyConfirmed() throws {
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root)
        try library.create(.notebook(), title: "Student A")
        let a = library.current
        try library.create(.notebook(), title: "Student B")
        let b = library.current
        try library.create(.notebook(), title: "Existing category owner")
        let owner = library.current
        try library.categorize(owner, as: "Physics")
        var target = ShelfCategoryDestination()
        target.choose("Physics")
        XCTAssertEqual(target.target, "Physics")
        XCTAssertEqual(try target.resolve(in: library.categories), "Physics")
        XCTAssertNil(library.books.first(where: { $0.id == a.id })?.category)
        XCTAssertNil(library.books.first(where: { $0.id == b.id })?.category)

        // Another valid operation removes the last note from the destination
        // while a batch's existing-category picker is still open.
        try library.categorize(owner, as: "Chemistry")
        let before = library.books
        XCTAssertThrowsError(try library.categorizeTogether([a, b], as: target.resolve(in: library.categories)))
        XCTAssertEqual(library.books, before)
        XCTAssertFalse(library.categories.contains("Physics"))

        // Typing the same category name deliberately is distinct from a stale
        // picker selection. It can create that category using the normal transaction.
        target.type(" Physics ")
        XCTAssertNil(target.existing)
        try library.categorizeTogether([a, b], as: target.resolve(in: library.categories))
        let cold = Library(root: root)
        XCTAssertEqual(Set(cold.books.filter { $0.category == "Physics" }.map(\.id)), Set([a.id, b.id]))
        XCTAssertEqual(cold.books.first(where: { $0.id == owner.id })?.category, "Chemistry")
        XCTAssertEqual(cold.current.id, owner.id)
    }

    func testCategoryChoiceSharesSearchThresholdAndValidatesManualName() throws {
        let six = ["History", "English", "Math", "Art", "Biology", "Physical education"]
        let seven = six + ["Physics"]
        XCTAssertFalse(ShelfCategoryDestination.needsSearch(six))
        XCTAssertTrue(ShelfCategoryDestination.needsSearch(seven))
        XCTAssertEqual(ShelfCategoryDestination.matching(seven, query: ""), seven)
        XCTAssertEqual(ShelfCategoryDestination.matching(seven, query: "physics"), ["Physics"])
        XCTAssertEqual(ShelfCategoryDestination.matching(seven, query: "no matches"), [])
        var target = ShelfCategoryDestination()
        target.choose("Math")
        target.type("Math") // an unchanged binding must not clear the existing-category intent
        XCTAssertEqual(target.existing, "Math")
        XCTAssertEqual(try target.resolve(in: seven), "Math")
        target.type("  New category  ")
        XCTAssertEqual(try target.resolve(in: seven), "New category")
        target.type("   ")
        XCTAssertThrowsError(try target.resolve(in: seven))
        target.type("A\nB")
        XCTAssertThrowsError(try target.resolve(in: seven))
        target.type(String(repeating: "A", count: 33))
        XCTAssertThrowsError(try target.resolve(in: seven))
    }
}

import Combine
import XCTest
@testable import MilesWrite

extension BoardTests {
    @MainActor
    func testConsecutiveShelfRestoresKeepSameNamedNotebooksAndTheActiveEditorDistinct() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = Library(root: root)
        try library.create(Board(blocks: [BoardBlock(kind: .text, text: "Lesson A")]), title: "Same class")
        try library.categorize(library.current, as: "Course A")
        let a = library.current
        try library.create(Board(blocks: [BoardBlock(kind: .text, text: "Lesson B")]), title: "Same class")
        try library.categorize(library.current, as: "Course B")
        let b = library.current
        XCTAssertEqual(a.name, b.name)
        XCTAssertNotEqual(a.id, b.id)
        try library.create(Board(blocks: [BoardBlock(kind: .text, text: "Current work")]),
                           title: "Keep current", category: "Course A")
        let current = library.current
        let aBytes = try Data(contentsOf: a.store.url)
        let bBytes = try Data(contentsOf: b.store.url)
        let currentBytes = try Data(contentsOf: current.store.url)
        try library.archive(a)
        try library.archive(b)
        let canvas = library.canvasID
        var currentEvents = 0
        let observer = library.$current.dropFirst().sink { _ in currentEvents += 1 }
        defer { observer.cancel() }

        // Capture the two exact presented entries. Restoring the first must
        // not open it or accidentally restore another row of the same name.
        let removedA = try XCTUnwrap(library.books.first(where: { $0.id == a.id }))
        let removedB = try XCTUnwrap(library.books.first(where: { $0.id == b.id }))
        try library.restoreToShelf(removedA)
        XCTAssertEqual(library.current, current)
        XCTAssertEqual(library.canvasID, canvas)
        XCTAssertFalse(try XCTUnwrap(library.books.first(where: { $0.id == a.id })).archived)
        XCTAssertTrue(try XCTUnwrap(library.books.first(where: { $0.id == b.id })).archived)
        XCTAssertEqual(Set(library.books.filter(\.archived).map(\.id)), [b.id])
        let firstColdRead = Library(root: root)
        XCTAssertEqual(firstColdRead.current.id, current.id)
        XCTAssertTrue(ShelfInventory(firstColdRead.books, selected: "Course A").visibleIDs.contains(a.id))
        XCTAssertFalse(ShelfInventory(firstColdRead.books, selected: "Course A").visibleIDs.contains(b.id))

        // Continued restoration uses the same original Library transaction
        // and exact ID for the subsequent entry.
        try library.restoreToShelf(removedB)
        XCTAssertEqual(library.current, current)
        XCTAssertEqual(library.canvasID, canvas)
        XCTAssertEqual(currentEvents, 0)
        XCTAssertFalse(library.books.contains(where: \.archived))
        let cold = Library(root: root)
        XCTAssertEqual(cold.current.id, current.id)
        XCTAssertEqual(cold.books.first(where: { $0.id == a.id })?.category, "Course A")
        XCTAssertEqual(cold.books.first(where: { $0.id == b.id })?.category, "Course B")
        XCTAssertTrue(ShelfInventory(cold.books, selected: "Course B").visibleIDs.contains(b.id))
        XCTAssertEqual(try Data(contentsOf: a.store.url), aBytes)
        XCTAssertEqual(try Data(contentsOf: b.store.url), bBytes)
        XCTAssertEqual(try Data(contentsOf: current.store.url), currentBytes)
        XCTAssertThrowsError(try library.restoreToShelf(removedB))
        XCTAssertEqual(library.current, current)
        XCTAssertEqual(library.canvasID, canvas)
    }
}

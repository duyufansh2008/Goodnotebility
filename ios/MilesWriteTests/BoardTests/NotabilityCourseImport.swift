import PDFKit
import UIKit
import XCTest
@testable import MilesWrite

extension BoardTests {
    @MainActor
    func testNotabilityExplicitSourceMappingKeepsCopiesAndVersionIdentity() throws {
        let root = store.url.deletingLastPathComponent()
        let library = Library(root: root)
        try library.categorize(library.current, as: "Biology")
        try library.create(.notebook(), title: "Chemistry notebook")
        try library.categorize(library.current, as: "Chemistry")
        let active = library.current.id
        let bounds = CGRect(x: 0, y: 0, width: 300, height: 320)
        let name = "第一课.pdf"
        func sample(_ text: String) -> Data {
            UIGraphicsPDFRenderer(bounds: bounds).pdfData { output in
                output.beginPage()
                (text as NSString).draw(at: CGPoint(x: 10, y: 10),
                                         withAttributes: [.font: UIFont.systemFont(ofSize: 20)])
            }
        }
        let originalBio = sample("Biology lesson")
        let originalChem = sample("Chemistry lesson")
        let newBio = sample("Revised biology lesson")
        let bio = try Notability.board(originalBio, name: name)
        let chem = try Notability.board(originalChem, name: name)
        let revised = try Notability.board(newBio, name: name)
        // The student mapped these source groups before these actual imports.
        try library.importNote(bio, title: name, source: "bio:1", category: "Biology")
        try library.importNote(chem, title: name, source: "chem:1", category: "Chemistry")
        let first = try XCTUnwrap(library.books.first { $0.notabilitySource == "bio:1" })
        let second = try XCTUnwrap(library.books.first { $0.notabilitySource == "chem:1" })
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertEqual(library.current.id, active)
        XCTAssertEqual(first.name, second.name)
        let count = library.books.count
        // Re-importing the same version, even to another chosen course, must
        // neither duplicate nor move a student's previous editable copy.
        try library.importNote(bio, title: name, source: "bio:1", category: "Chemistry")
        XCTAssertEqual(library.books.count, count)
        XCTAssertEqual(library.books.first { $0.id == first.id }?.category, "Biology")
        // A vanished mapping cannot quietly create a category or write a copy.
        XCTAssertThrowsError(try library.importNote(bio, title: name, source: "unknown:1", category: "Gone"))
        XCTAssertEqual(library.books.count, count)
        XCTAssertFalse(library.categories.contains("Gone"))
        // A different source version remains a new local copy, not a replacement.
        try library.importNote(revised, title: name, source: "bio:2", category: "Biology")
        try library.importNote(chem, title: name, source: "unmapped:1")
        XCTAssertEqual(library.books.count, count + 2)
        let reopened = Library(root: root)
        XCTAssertEqual(reopened.current.id, active)
        XCTAssertEqual(Set(reopened.categories), ["Biology", "Chemistry"])
        let expected: [(String, String?, Data, String)] = [
            ("bio:1", "Biology", originalBio, "Biology lesson"),
            ("chem:1", "Chemistry", originalChem, "Chemistry lesson"),
            ("bio:2", "Biology", newBio, "Revised biology lesson"),
            ("unmapped:1", nil, originalChem, "Chemistry lesson")
        ]
        for (source, category, bytes, text) in expected {
            let copy = try XCTUnwrap(reopened.books.first { $0.notabilitySource == source })
            XCTAssertEqual(copy.category, category)
            let contents = try copy.store.load()
            let saved = try XCTUnwrap(contents.blocks.first?.data)
            XCTAssertEqual(saved, bytes)
            XCTAssertTrue(PDFDocument(data: saved)?.page(at: 0)?.string?.contains(text) == true)
        }
    }
}

import PDFKit
import UIKit
import XCTest
@testable import MilesWrite

extension DocsTests {
    @MainActor
    func testDuplicateFilePanelContextsFollowPhysicalNotePagesWithoutChangingIdentity() throws {
        let bounds = CGRect(x: 30, y: 40, width: 200, height: 300)
        let pages = NotePages(sheets: [NotePages.Sheet(), NotePages.Sheet()])
        let first = BoardBlock(id: "fixture-first", kind: .pdf, title: "文档.pdf", frame: bounds,
                               pdfSizes: [bounds.size])
        var second = BoardBlock(id: "fixture-second", kind: .pdf, title: "文档.pdf",
                                frame: bounds.offsetBy(dx: 0, dy: NotePages.pitch),
                                pdfSizes: [bounds.size, bounds.size])
        let unique = BoardBlock(id: "fixture-unique", kind: .pdf, title: "另一份讲义.pdf", frame: bounds)
        let blocks = [second, unique, first]
        let viewport = CGRect(x: 0, y: 0, width: 700, height: 800)
        let contexts = FilePanelDuplicateContext.forItems(blocks, pages: pages, viewport: viewport)
        let a = try XCTUnwrap(contexts[first.id]), b = try XCTUnwrap(contexts[second.id])
        XCTAssertNil(contexts[unique.id])
        XCTAssertEqual(a.ordinal, 1)
        XCTAssertEqual(b.ordinal, 2)
        XCTAssertEqual(a.location, .notebookPage(1))
        XCTAssertEqual(b.location, .notebookPage(2))
        XCTAssertEqual(a.leaf, 1)
        XCTAssertEqual(b.leaf, 1)
        XCTAssertEqual(b.leafCount, 2)
        XCTAssertNotEqual(a.menuTitle(first.title), b.menuTitle(second.title))
        XCTAssertTrue(a.menuTitle(first.title).hasSuffix(first.title))
        XCTAssertEqual(FilePanelDuplicateContext.forItems(Array(blocks.reversed()), pages: pages, viewport: viewport), contexts)

        // Reorder the real pages and derive positions anew from that scene;
        // the same physical attachment must keep its disambiguating ordinal.
        let swapped = try XCTUnwrap(pages.reordered(Board(blocks: blocks, pages: pages),
                                                   into: Array(pages.sheets.reversed())))
        let moved = FilePanelDuplicateContext.forItems(swapped.blocks, pages: swapped.pages, viewport: viewport)
        XCTAssertEqual(moved[first.id]?.location, .notebookPage(2))
        XCTAssertEqual(moved[second.id]?.location, .notebookPage(1))
        XCTAssertEqual(moved[first.id]?.ordinal, a.ordinal)
        XCTAssertEqual(moved[second.id]?.ordinal, b.ordinal)

        // Same note page and same names still have distinct context. In the
        // infinite canvas, move the viewport rather than caching coordinates.
        second.frame = bounds.offsetBy(dx: 340, dy: 0)
        let nearby = [first, second]
        let sameSheet = FilePanelDuplicateContext.forItems(nearby, pages: pages, viewport: viewport)
        XCTAssertEqual(sameSheet[first.id]?.location, .notebookPage(1))
        XCTAssertEqual(sameSheet[second.id]?.location, .notebookPage(1))
        XCTAssertNotEqual(sameSheet[first.id]?.ordinal, sameSheet[second.id]?.ordinal)
        let small = CGRect(x: 0, y: 0, width: 270, height: 400)
        let left = FilePanelDuplicateContext.forItems(nearby, pages: nil, viewport: small)
        let right = FilePanelDuplicateContext.forItems(nearby, pages: nil, viewport: small.offsetBy(dx: 340, dy: 0))
        XCTAssertEqual(left[first.id]?.location, .inView)
        XCTAssertEqual(left[second.id]?.location, .right)
        XCTAssertEqual(right[first.id]?.location, .left)
        XCTAssertEqual(right[second.id]?.location, .inView)
        XCTAssertEqual(left[first.id]?.ordinal, right[first.id]?.ordinal)
        XCTAssertEqual(left[second.id]?.ordinal, right[second.id]?.ordinal)
        XCTAssertTrue(FilePanelDuplicateContext.forItems([first], pages: nil, viewport: small).isEmpty)
        let outside = FilePanelDuplicateContext.forItems(nearby, pages: nil, viewport: .null)
        XCTAssertNil(outside[first.id]?.location)
        XCTAssertEqual(outside[first.id]?.ordinal, 1)
    }

    @MainActor
    func testDuplicateFilePanelPDFIdentitySelectsCorrectNativeExportAndPreview() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let bounds = CGRect(x: 0, y: 0, width: 240, height: 300)
        func pdf(_ id: String, words: String, color: UIColor, x: CGFloat) -> BoardBlock {
            let source = UIGraphicsPDFRenderer(bounds: bounds).pdfData { output in
                output.beginPage()
                color.setFill()
                UIBezierPath(rect: CGRect(x: 20, y: 70, width: 120, height: 130)).fill()
                (words as NSString).draw(at: CGPoint(x: 10, y: 10),
                                          withAttributes: [.font: UIFont.systemFont(ofSize: 18)])
            }
            return BoardBlock(id: id, kind: .pdf, title: "文档.pdf", frame: bounds.offsetBy(dx: x, dy: 0),
                              data: source, pdfSizes: [bounds.size])
        }
        let a = pdf("fixture-a", words: "First lecture", color: .systemBlue, x: 0)
        let b = pdf("fixture-b", words: "Second lecture", color: .systemRed, x: 300)
        let scene = Board(blocks: [b, a])
        let contexts = FilePanelDuplicateContext.forItems(scene.blocks, pages: nil,
                                                           viewport: bounds)
        XCTAssertNotEqual(contexts[a.id]?.menuTitle(a.title), contexts[b.id]?.menuTitle(b.title))
        let imageA = await DocumentRasterizer.shared.image(a, preferredEdge: 112)
        let imageB = await DocumentRasterizer.shared.image(b, preferredEdge: 112)
        XCTAssertNotEqual(try XCTUnwrap(imageA?.pngData()), try XCTUnwrap(imageB?.pngData()))

        for (target, other, expectedWords, unexpectedWords) in [(a, b, "First lecture", "Second lecture"),
                                                                (b, a, "Second lecture", "First lecture")] {
            let selected = try XCTUnwrap(FilePanelLayout.selected(scene.blocks, preferred: target.id))
            XCTAssertEqual(selected.id, target.id)
            let export = try DeskShareSession.prepareAnnotatedPDF(selected, in: scene, parent: folder)
            defer { export.discardOwnedDirectory(temporaryRoot: folder) }
            XCTAssertEqual(export.url.lastPathComponent, "文档.pdf")
            XCTAssertEqual(try Data(contentsOf: export.url), try XCTUnwrap(target.data))
            let reopened = try XCTUnwrap(PDFDocument(url: export.url)?.page(at: 0)?.string)
            XCTAssertTrue(reopened.contains(expectedWords))
            XCTAssertFalse(reopened.contains(unexpectedWords))
            XCTAssertEqual(scene.blocks.first { $0.id == target.id }?.title, target.title)
            XCTAssertEqual(scene.blocks.first { $0.id == target.id }?.data, target.data)
            XCTAssertEqual(scene.blocks.first { $0.id == other.id }?.data, other.data)
        }
    }
}

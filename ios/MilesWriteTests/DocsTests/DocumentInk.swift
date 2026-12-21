import PDFKit
import PencilKit
import XCTest
import UniformTypeIdentifiers
@testable import MilesWrite

extension DocsTests {
    @MainActor
    func testAnnotatedPDFKeepsPagesAndReadableSource() throws {
        let rect = CGRect(x: 0, y: 0, width: 200, height: 300)
        let data = UIGraphicsPDFRenderer(bounds: rect).pdfData { context in
            for label in ["alpha", "beta"] {
                context.beginPage()
                (label as NSString).draw(at: CGPoint(x: 20, y: 20), withAttributes: [.font: UIFont.systemFont(ofSize: 16)])
            }
        }
        let points = (0...3).map { n in
            PKStrokePoint(location: CGPoint(x: 40 + 16 * n, y: 80), timeOffset: Double(n) / 50,
                          size: CGSize(width: 5, height: 5), opacity: 1, force: 0.8, azimuth: 0, altitude: 1)
        }
        let path = PKStrokePath(controlPoints: points, creationDate: Date())
        let pen = PKDrawing(strokes: [PKStroke(ink: PKInk(.pen, color: .red), path: path)])
        var block = BoardBlock(kind: .pdf, frame: rect, data: data)
        XCTAssertEqual(Documents.pageCount(block), 2)
        XCTAssertEqual(try Documents.annotatedPDF(block, drawing: PKDrawing()), data)
        let original = try XCTUnwrap(Documents.preview(block, maxSize: rect.size)?.pngData())
        let stamped = try Documents.annotatedPDF(block, drawing: pen)
        let document = try Documents.document(stamped)
        XCTAssertEqual(document.pageCount, 2)
        XCTAssertTrue(document.page(at: 1)?.string?.contains("beta") == true)
        block.data = stamped
        let annotated = try XCTUnwrap(Documents.preview(block, maxSize: rect.size)?.pngData())
        XCTAssertNotEqual(annotated, original)
        block.mode = "double"
        let spread = try XCTUnwrap(Documents.preview(block, maxSize: rect.size))
        XCTAssertGreaterThan(spread.size.width, spread.size.height)
        block.pageInk = [1: Data([0])]
        XCTAssertThrowsError(try Documents.annotatedPDF(block, drawing: PKDrawing()))
    }

    @MainActor
    func testTutorPDFLayoutUsesTheCurrentSourceAndOnlyTheDisplayedPages() throws {
        let rect = CGRect(x: 0, y: 0, width: 120, height: 180)
        func makePDF(_ label: String) -> Data {
            UIGraphicsPDFRenderer(bounds: rect).pdfData { context in
                for index in 0..<3 {
                    context.beginPage()
                    ("\(label)-\(index)" as NSString).draw(at: CGPoint(x: 12, y: 16),
                        withAttributes: [.font: UIFont.systemFont(ofSize: 12)])
                }
            }
        }
        var item = BoardBlock(kind: .pdf, frame: rect.offsetBy(dx: 170, dy: -90),
                              rotation: .pi / 2, data: makePDF("first"), mode: "double")
        let sample = CGRect(x: 5, y: 7, width: 16, height: 23)
        for continuous in [false, true] {
            item.pdfSizes = continuous ? Array(repeating: rect.size, count: 3) : nil
            let resolved = try XCTUnwrap(Documents.tutorPDFLayout(page: 1, in: item))
            let page = try XCTUnwrap(resolved.document.page(at: 1))
            XCTAssertTrue(page.string?.contains("first-1") == true)
            let expected = try XCTUnwrap(Documents.annotationBounds(sample, page: 1, in: item))
            XCTAssertEqual(sample.applying(resolved.toWorld), expected)
        }
        item.pdfSizes = nil
        XCTAssertNil(Documents.tutorPDFLayout(page: 2, in: item))
        XCTAssertNil(Documents.tutorPDFLayout(page: -1, in: item))
        item.data = makePDF("second") // Same block identity is not a document cache key.
        let replaced = try XCTUnwrap(Documents.tutorPDFLayout(page: 0, in: item))
        XCTAssertTrue(replaced.document.page(at: 0)?.string?.contains("second-0") == true)
        item.data = Data([0, 1, 2])
        XCTAssertNil(Documents.tutorPDFLayout(page: 0, in: item))
    }

    @MainActor
    func testPageInkRoundTripRotationGutterAndCorruptRollback() throws {
        let page = CGRect(x: 0, y: 0, width: 200, height: 300)
        let data = UIGraphicsPDFRenderer(bounds: page).pdfData { pdf in
            pdf.beginPage()
            pdf.beginPage()
        }
        let frame = CGRect(x: 1000, y: 1300, width: 816, height: 600)
        var item = BoardBlock(kind: .pdf, frame: frame, rotation: .pi / 2, data: data, mode: "double")
        func stroke(_ spreadX: CGFloat) -> PKStroke {
            // Rotate the double-page spread around its centre by 90 degrees at 2x scale.
            let y = frame.midY + (spreadX - 204) * 2
            let points = (0...4).map { index -> PKStrokePoint in
                let point = CGPoint(x: frame.midX + CGFloat(index) - 2, y: y)
                return PKStrokePoint(location: point,
                              timeOffset: Double(index) / 50, size: CGSize(width: 3, height: 3),
                              opacity: 1, force: 0.8, azimuth: 0, altitude: 1)
            }
            return PKStroke(ink: PKInk(.pen, color: .red), path: PKStrokePath(controlPoints: points, creationDate: Date()))
        }
        var ink = PKDrawing(strokes: [stroke(75), stroke(300), stroke(204), stroke(500)])
        XCTAssertEqual(Documents.focusInk(item, in: ink) { _ in true }, IndexSet([0, 1]))
        let before = ink.strokes.map(\.renderBounds)
        item.pageInk = [1: Data([1, 2])]
        XCTAssertThrowsError(try Documents.collectPageInk(&item, drawing: &ink))
        XCTAssertNil(item.pageInk?[0])
        XCTAssertEqual(ink.strokes.count, 4)
        item.pageInk = nil
        XCTAssertTrue(try Documents.collectPageInk(&item, drawing: &ink))
        XCTAssertEqual(ink.strokes.count, 2)
        XCTAssertEqual(item.pageInk?.count, 2)
        let left = try PKDrawing(data: XCTUnwrap(item.pageInk?[0]))
        let right = try PKDrawing(data: XCTUnwrap(item.pageInk?[1]))
        XCTAssertEqual(left.bounds.midX, 75, accuracy: 1)
        XCTAssertEqual(right.bounds.midX, 92, accuracy: 1)
        XCTAssertFalse(try Documents.collectPageInk(&item, drawing: &ink))
        XCTAssertTrue(try Documents.restorePageInk(&item, drawing: &ink))
        XCTAssertNil(item.pageInk)
        XCTAssertEqual(ink.strokes.count, 4)
        let after = ink.strokes.map(\.renderBounds)
        for target in before {
            XCTAssertTrue(after.contains { abs($0.midX-target.midX) < 1 && abs($0.midY-target.midY) < 1 })
        }
        XCTAssertFalse(try Documents.restorePageInk(&item, drawing: &ink))
    }

    @MainActor
    func testPortableInkRetainsOverlappingStrokeOrder() throws {
        let points = (0...6).map { n in
            PKStrokePoint(location: CGPoint(x: 50 + 10 * n, y: 40), timeOffset: Double(n) / 60,
                          size: CGSize(width: 4, height: 4), opacity: 1, force: 1, azimuth: 0, altitude: 1)
        }
        let strokes = (0..<12).map { i in
            PKStroke(ink: PKInk(.pen, color: i.isMultiple(of: 2) ? .red : .blue),
                     path: PKStrokePath(controlPoints: points, creationDate: Date(timeIntervalSince1970: Double(100 - i))))
        }
        let board = Board(drawing: PKDrawing(strokes: strokes))
        let wire = try WebBoard.export(board, visible: .zero)
        var keys = [String]()
        try CloudArchive.enumerate(wire) { items in keys += items.compactMap { $0["id"] as? String } }
        XCTAssertEqual(keys.count, 12)
        XCTAssertEqual(keys, keys.sorted())
        XCTAssertEqual(Set(keys).count, 12)
    }

    @MainActor
    func testPDFPreservesExistingAnnotationAndAddsReadableInk() throws {
        let bounds = CGRect(x: 0, y: 0, width: 420, height: 600)
        let base = UIGraphicsPDFRenderer(bounds: bounds).pdfData { pdf in
            pdf.beginPage()
            ("Document text" as NSString).draw(at: CGPoint(x: 10, y: 10), withAttributes: [.font: UIFont.systemFont(ofSize: 18)])
            pdf.beginPage()
            ("Page 2" as NSString).draw(at: CGPoint(x: 10, y: 10), withAttributes: [.font: UIFont.systemFont(ofSize: 18)])
        }
        let source = try Documents.document(base)
        let first = try XCTUnwrap(source.page(at: 0))
        let note = PDFAnnotation(bounds: CGRect(x: 20, y: 80, width: 24, height: 24), forType: .text, withProperties: nil)
        note.contents = "Keep existing"
        first.addAnnotation(note)
        let original = try XCTUnwrap(source.dataRepresentation())
        // PDFKit may serialize a separate Popup together with the Text annotation.
        let before = try XCTUnwrap(Documents.document(original).page(at: 0)?.annotations)
        XCTAssertEqual(before.filter { $0.type == "Text" && $0.contents == "Keep existing" }.count, 1)
        XCTAssertFalse(before.contains { $0.type == "Ink" })
        let page = BoardBlock(kind: .pdf, frame: bounds, data: original)
        let points = (0..<16).map { i in
            PKStrokePoint(location: CGPoint(x: CGFloat(i) * 3 + 20, y: 125), timeOffset: Double(i) / 120,
                          size: CGSize(width: 4, height: 4), opacity: 1, force: 1, azimuth: 0, altitude: 1)
        }
        let stroke = PKStroke(ink: PKInk(.pen, color: .blue), path: PKStrokePath(controlPoints: points, creationDate: Date()))
        let output = try Documents.annotatedPDF(page, drawing: PKDrawing(strokes: [stroke]))
        let copy = try Documents.document(output)
        let annotations = try XCTUnwrap(copy.page(at: 0)?.annotations)
        XCTAssertTrue(annotations.contains { $0.contents == "Keep existing" })
        XCTAssertTrue(annotations.contains { $0.type == "Ink" && $0.bounds.contains(CGPoint(x: 38, y: 475)) })
        XCTAssertTrue(try XCTUnwrap(copy.string).contains("Document text"))
        XCTAssertTrue(try XCTUnwrap(copy.page(at: 1)?.annotations.isEmpty))
        let after = try XCTUnwrap(Documents.document(original).page(at: 0)?.annotations)
        XCTAssertEqual(after.map(\.type), before.map(\.type))
        XCTAssertEqual(after.map(\.contents), before.map(\.contents))
        XCTAssertEqual(page.data, original)
    }

    @MainActor
    func testPDFRollReflowEditableInkWebRoundTripAndAnnotatedExport() throws {
        let rect = CGRect(x: 0, y: 0, width: 200, height: 300)
        let bytes = UIGraphicsPDFRenderer(bounds: rect).pdfData { context in
            for _ in 0..<3 { context.beginPage() }
        }
        let sizes = [rect.size, CGSize(width: 100, height: 150), rect.size]
        var item = BoardBlock(kind: .pdf, title: "Three.pdf", frame: rect, data: bytes, pdfSizes: sizes)
        func stroke(_ x: CGFloat, _ y: CGFloat, delta: CGFloat = 4) -> PKStroke {
            let points = (0..<5).map { i in
                PKStrokePoint(location: CGPoint(x: x + CGFloat(i) * delta, y: y),
                              timeOffset: Double(i) / 60, size: CGSize(width: 4, height: 4),
                              opacity: 1, force: 0.75, azimuth: 0, altitude: 1)
            }
            return PKStroke(ink: PKInk(.pen, color: .red), path: PKStrokePath(controlPoints: points, creationDate: Date()))
        }
        // The last stroke starts in the margin between pages and must stay on the desk.
        var drawing = PKDrawing(strokes: [stroke(20, 356), stroke(80, 542), stroke(4, 308)])
        let owned = Documents.focusInk(item, in: drawing) { PDFPageStrip(item).hit($0) != nil }
        XCTAssertEqual(owned, IndexSet([0, 1]))
        var paired = item
        paired.mode = "double"
        paired.updatePDFFrame()
        let reflow = try XCTUnwrap(Documents.reflowPDF(from: item, to: paired, drawing: drawing, above: []))
        XCTAssertEqual(reflow.strokes[0].renderBounds.midY, 40, accuracy: 1)
        XCTAssertEqual(reflow.strokes[1].renderBounds.midY, 376, accuracy: 1)
        XCTAssertEqual(reflow.strokes[2].renderBounds, drawing.strokes[2].renderBounds)
        XCTAssertEqual(reflow.strokes.map { $0.path.creationDate }, drawing.strokes.map { $0.path.creationDate })
        let covered = try XCTUnwrap(Documents.reflowPDF(from: item, to: paired, drawing: drawing, above: [item]))
        XCTAssertEqual(covered.bounds, drawing.bounds)
        XCTAssertTrue(try Documents.collectPageInk(&item, drawing: &drawing))
        XCTAssertEqual(drawing.strokes.count, 1)
        let local = try PKDrawing(data: XCTUnwrap(item.pageInk?[1]))
        XCTAssertEqual(local.bounds.midY, 80, accuracy: 1)
        item.mode = "double"
        item.updatePDFFrame()
        XCTAssertTrue(try Documents.restorePageInk(&item, drawing: &drawing))
        XCTAssertNil(item.pageInk)
        XCTAssertTrue(drawing.strokes.contains { abs($0.renderBounds.midX - 240) < 1 && abs($0.renderBounds.midY - 40) < 1 })
        drawing.strokes.append(stroke(180, 72, delta: 24)) // crosses the gutter, owned by its start
        let exported = try Documents.document(Documents.annotatedPDF(item, drawing: drawing))
        for i in 0..<3 { XCTAssertEqual(exported.page(at: i)?.annotations.count, 1) }
        let file = try WebBoard.export(Board(drawing: drawing, blocks: [item]), visible: rect, forceVersion5: true)
        let decoded = try WebBoard.read(file, viewport: rect.size)
        var copy = try XCTUnwrap(decoded.blocks.first)
        XCTAssertEqual(copy.pdfSizes, sizes)
        XCTAssertEqual(copy.mode, "double")
        XCTAssertEqual(copy.pageInk?.count, 3)
        XCTAssertEqual(decoded.drawing.strokes.count, 1)
        var live = decoded.drawing
        copy.mode = "flip"
        copy.page = 2
        copy.updatePDFFrame()
        XCTAssertTrue(try Documents.restorePageInk(&copy, drawing: &live))
        XCTAssertEqual(live.strokes.count, 2)
        XCTAssertEqual(copy.pageInk?.count, 2)
        XCTAssertNil(copy.pageInk?[2])
    }

    @MainActor
    func testLegacyPDFKeepsVisiblePageAndInkOnMigration() throws {
        let rect = CGRect(x: 0, y: 0, width: 200, height: 300)
        let bytes = UIGraphicsPDFRenderer(bounds: rect).pdfData { context in
            for _ in 0..<3 { context.beginPage() }
        }
        let item = BoardBlock(kind: .pdf, title: "Legacy.pdf", frame: rect, data: bytes, page: 2)
        let points = (0..<6).map { i in
            PKStrokePoint(location: CGPoint(x: 30 + 8 * i, y: 80), timeOffset: Double(i) / 60,
                          size: CGSize(width: 4, height: 4), opacity: 1, force: 0.7, azimuth: 0, altitude: 1)
        }
        let path = PKStrokePath(controlPoints: points, creationDate: Date())
        let ink = PKDrawing(strokes: [PKStroke(ink: PKInk(.pen, color: .black), path: path)])
        let loaded = try BoardStore.decode(BoardStore.encode(Board(drawing: ink, blocks: [item])))
        XCTAssertEqual(loaded.blocks[0].focusFrame, rect)
        XCTAssertEqual(loaded.blocks[0].frame.minY, -632)
        XCTAssertEqual(loaded.drawing.strokes.count, 1)
        XCTAssertEqual(loaded.drawing.bounds.midY, ink.bounds.midY, accuracy: 1)
        let again = try BoardStore.decode(BoardStore.encode(loaded))
        XCTAssertEqual(again.blocks, loaded.blocks)
        XCTAssertEqual(again.drawing.strokes.count, 1)
    }

    @MainActor
    func testVariableAndMaskedStrokesHaveAStandardPDFAppearance() throws {
        let bounds = CGRect(x: 0, y: 0, width: 200, height: 300)
        let data = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            context.beginPage()
            ("Searchable" as NSString).draw(at: CGPoint(x: 20, y: 20),
                                           withAttributes: [.font: UIFont.systemFont(ofSize: 16)])
        }
        let block = BoardBlock(kind: .pdf, frame: bounds, data: data)
        let points = (0..<10).map { i in
            let width = 2 + CGFloat(i)
            return PKStrokePoint(location: CGPoint(x: 40 + CGFloat(i) * 5, y: 85), timeOffset: Double(i) / 60,
                                 size: CGSize(width: width, height: width), opacity: 0.65, force: 1, azimuth: 0, altitude: 1)
        }
        let mask = UIBezierPath(rect: CGRect(x: 36, y: 78, width: 24, height: 14))
        let stroke = PKStroke(ink: PKInk(.marker, color: .orange),
                              path: PKStrokePath(controlPoints: points, creationDate: Date()), mask: mask)
        let exported = try Documents.document(Documents.annotatedPDF(block, drawing: PKDrawing(strokes: [stroke])))
        let annotations = try XCTUnwrap(exported.page(at: 0)?.annotations)
        let mark = try XCTUnwrap(annotations.first { $0.type == "Stamp" })
        XCTAssertTrue(mark.hasAppearanceStream)
        XCTAssertTrue(mark.bounds.contains(CGPoint(x: 50, y: 215)))
        XCTAssertTrue(exported.string?.contains("Searchable") == true)
    }
}

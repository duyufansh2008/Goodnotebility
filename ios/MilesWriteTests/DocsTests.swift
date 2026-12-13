import PDFKit
import PencilKit
import XCTest
@testable import MilesWrite

final class DocsTests: XCTestCase {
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

    func testWorkbookRoundTrip() async throws {
        let rows = [["名称", "数值"], ["多行\nA&B", "12.5"], ["=text()", "003"]]
        let file = try TutorWorkbook.write(BoardBlock(kind: .sheet, title: "测试表格", rows: rows), excel: true)
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let parsed = try await Documents.load(file)
        XCTAssertEqual(parsed.kind, .sheet)
        XCTAssertEqual(parsed.rows, rows)
    }

    func testBookOrderLocalTextAndInactiveScript() throws {
        let data = try XCTUnwrap(Data(base64Encoded: "UEsDBBQAAAAIAGEZjV09rSW2NgAAAD4AAAAWAAAATUVUQS1JTkYvY29udGFpbmVyLnhtbLNJzs8rSczMSy2ysynKzy9Jy8xJVUgrzcnRLUgsybBV8g8I1gcpSc0r0csvSFPSt7PRR2gBAFBLAwQUAAAACABhGY1doaZAxVgAAACfAAAADwAAAE9QUy9jb250ZW50Lm9wZk2O0Q2AIAwFVyEdwC4A7FKwCFEIET4cX4IS+O3dvVRmsicdrGWkFByXqmWoHEXYFRAIf7NTYD3S9vgaL8CFm4WbyXFOlRwSf0UTW9R1M1aWG/Xy93F89QJQSwMEFAAAAAgAYRmNXbSEo3w0AAAAPQAAAA4AAABPUFMvY2gvYS54aHRtbLPJKMnNsbPJSE1MscvITElJzbPRB3NskvJTKu1sCuycMxILSlKLFBxt9AvsbPQhwvpgbQBQSwMEFAAAAAgAYRmNXQ2V2E05AAAAQwAAAA4AAABPUFMvY2gvYi54aHRtbLPJKMnNsbNJyk+ptLMpTi7KLCixy8hMSUnN09C00YcK2BTYOWckFpSkFik42egX2NnoQ9TrgzUDAFBLAQIUAxQAAAAIAGEZjV09rSW2NgAAAD4AAAAWAAAAAAAAAAAAAACAAQAAAABNRVRBLUlORi9jb250YWluZXIueG1sUEsBAhQDFAAAAAgAYRmNXaGmQMVYAAAAnwAAAA8AAAAAAAAAAAAAAIABagAAAE9QUy9jb250ZW50Lm9wZlBLAQIUAxQAAAAIAGEZjV20hKN8NAAAAD0AAAAOAAAAAAAAAAAAAACAAe8AAABPUFMvY2gvYS54aHRtbFBLAQIUAxQAAAAIAGEZjV0NldhNOQAAAEMAAAAOAAAAAAAAAAAAAACAAU8BAABPUFMvY2gvYi54aHRtbFBLBQYAAAAABAAEAPkAAAC0AQAAAAA="))
        let book = try DocumentPackage(data).book()
        XCTAssertEqual(book.pages, ["Chapter B", "Chapter A"])
    }

    func testInvalidFileFailsWithoutSaving() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for ext in ["pdf", "xlsx", "png", "epub", "pptx", "docx", "unknown"] {
            let url = folder.appending(path: "test." + ext)
            try Data("bad".utf8).write(to: url)
            do {
                _ = try await Documents.load(url)
                XCTFail("Invalid " + ext + " file accepted")
            } catch { }
        }
    }
}

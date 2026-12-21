import PDFKit
import PencilKit
import XCTest
import UniformTypeIdentifiers
@testable import MilesWrite

extension DocsTests {
    @MainActor
    func testTypedSheetRangesAndUnsupportedRotation() throws {
        var sheet = BoardBlock(kind: .sheet, rows: [["001", "2", ""]])
        sheet.numberCells = [1: 2]
        SheetFormula.edit("=SUM(A1:B1)", row: 0, column: 2, block: &sheet)
        XCTAssertEqual(sheet.rows[0][2], "2")
        let rotated = BoardBlock(kind: .sheet, rotation: .pi / 12, rows: [["text"]])
        XCTAssertThrowsError(try WebBoard.export(Board(blocks: [rotated]), visible: .zero))
    }

    func testWorkbookRoundTrip() async throws {
        let rows = [["名称", "数值"], ["多行\nA&B", "12.5"], ["=text()", "003"]]
        let file = try TutorWorkbook.write(BoardBlock(kind: .sheet, title: "测试表格", rows: rows), excel: true)
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let parsed = try await Documents.load(file)
        XCTAssertEqual(parsed.kind, .sheet)
        XCTAssertEqual(parsed.rows, rows)
    }

    func testBookOrderLocalTextAndInactiveScript() async throws {
        let data = try XCTUnwrap(Data(base64Encoded: "UEsDBBQAAAAIAGEZjV09rSW2NgAAAD4AAAAWAAAATUVUQS1JTkYvY29udGFpbmVyLnhtbLNJzs8rSczMSy2ysynKzy9Jy8xJVUgrzcnRLUgsybBV8g8I1gcpSc0r0csvSFPSt7PRR2gBAFBLAwQUAAAACABhGY1doaZAxVgAAACfAAAADwAAAE9QUy9jb250ZW50Lm9wZk2O0Q2AIAwFVyEdwC4A7FKwCFEIET4cX4IS+O3dvVRmsicdrGWkFByXqmWoHEXYFRAIf7NTYD3S9vgaL8CFm4WbyXFOlRwSf0UTW9R1M1aWG/Xy93F89QJQSwMEFAAAAAgAYRmNXbSEo3w0AAAAPQAAAA4AAABPUFMvY2gvYS54aHRtbLPJKMnNsbPJSE1MscvITElJzbPRB3NskvJTKu1sCuycMxILSlKLFBxt9AvsbPQhwvpgbQBQSwMEFAAAAAgAYRmNXQ2V2E05AAAAQwAAAA4AAABPUFMvY2gvYi54aHRtbLPJKMnNsbNJyk+ptLMpTi7KLCixy8hMSUnN09C00YcK2BTYOWckFpSkFik42egX2NnoQ9TrgzUDAFBLAQIUAxQAAAAIAGEZjV09rSW2NgAAAD4AAAAWAAAAAAAAAAAAAACAAQAAAABNRVRBLUlORi9jb250YWluZXIueG1sUEsBAhQDFAAAAAgAYRmNXaGmQMVYAAAAnwAAAA8AAAAAAAAAAAAAAIABagAAAE9QUy9jb250ZW50Lm9wZlBLAQIUAxQAAAAIAGEZjV20hKN8NAAAAD0AAAAOAAAAAAAAAAAAAACAAe8AAABPUFMvY2gvYS54aHRtbFBLAQIUAxQAAAAIAGEZjV0NldhNOQAAAEMAAAAOAAAAAAAAAAAAAACAAU8BAABPUFMvY2gvYi54aHRtbFBLBQYAAAAABAAEAPkAAAC0AQAAAAA="))
        let book = try DocumentPackage(data).book()
        XCTAssertEqual(book.pages, ["Chapter B", "Chapter A"])
        XCTAssertEqual(book.chapters, [0: "Chapter B", 1: "Chapter A"])
        async let parsing = DocumentPackage.readerChapters(data)
        let reader = try await parsing
        XCTAssertEqual(reader.pages, book.pages)
        XCTAssertEqual(reader.chapters, book.chapters)
    }

    func testCancelledEPUBReaderChildStopsBeforeOpeningArchive() async {
        let stopped = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            // Bad bytes distinguish an early cancellation from an attempted ZIP read.
            async let parsing = DocumentPackage.readerChapters(Data([0]))
            do { _ = try await parsing; return false }
            catch is CancellationError { return true }
            catch { return false }
        }.value
        XCTAssertTrue(stopped)
    }

    func testDelimitedQuotesLineBreakAndLimit() throws {
        let csv = Data("\u{feff}A,B\r\n\"x,y\",\"line1\n\"\"ok\"\"\"\r\n".utf8)
        XCTAssertEqual(try Documents.delimited(csv, separator: ","), [["A", "B"], ["x,y", "line1\n\"ok\""]])
        XCTAssertThrowsError(try Documents.delimited(Data("\"open".utf8), separator: ","))
        XCTAssertThrowsError(try Documents.delimited(Data(String(repeating: ",", count: 12).utf8), separator: ","))
    }

    func testOfficeRelationshipOrderAndExplicitBreaks() throws {
        // Numeric filenames are out of order. slide3.xml is intentionally orphaned.
        let bytes = try XCTUnwrap(Data(base64Encoded: "UEsDBBQAAAAIAO8tjV2g0mX+TQAAAHwAAAAUAAAAcHB0L3ByZXNlbnRhdGlvbi54bWyzKShKLU7NK0ksyczPU6jIzckrtiqyVSotyrMqUrKzKc5J8UzxKS6BshQyU2yVjEzNlBSKrEDMIs8UIyV9VElzJElDkKQ+whB9ZNvsAFBLAwQUAAAACADvLY1djCCD1UIAAACHAAAAHwAAAHBwdC9fcmVscy9wcmVzZW50YXRpb24ueG1sLnJlbHOzCUrNSSzJzM8rzsgsKLazQeYqeKbYKhV5phgqKYQkFqWnltgqFedkpqQW64MpQ72K3Bwlfex6jLDrMYLp0Ue1FwBQSwMEFAAAAAgA7y2NXaLN3x0eAAAAIAAAABUAAABwcHQvc2xpZGVzL3NsaWRlMS54bWyzKc5JsbMpsLMpsQvOyUxJVTC00S+xs9EHiuiDpABQSwMEFAAAAAgA7y2NXdunogweAAAAIAAAABUAAABwcHQvc2xpZGVzL3NsaWRlMi54bWyzKc5JsbMpsLMpsQvOyUxJVTCy0S+xs9EHiuiDpABQSwMEFAAAAAgA7y2NXTN8WbUeAAAAIAAAABUAAABwcHQvc2xpZGVzL3NsaWRlMy54bWyzKc5JsbMpsLMpsQvOyUxJVTC20S+xs9EHiuiDpABQSwMEFAAAAAgA7y2NXcuqLqAwAAAAPQAAABEAAAB3b3JkL2RvY3VtZW50LnhtbLNJyU8uzU3NK7GzKbCzKbFztNEHMpOKFEoqC1JtlQoS01OV9EESTmAJfaAifbgWAFBLAQIUAxQAAAAIAO8tjV2g0mX+TQAAAHwAAAAUAAAAAAAAAAAAAACAAQAAAABwcHQvcHJlc2VudGF0aW9uLnhtbFBLAQIUAxQAAAAIAO8tjV2MIIPVQgAAAIcAAAAfAAAAAAAAAAAAAACAAX8AAABwcHQvX3JlbHMvcHJlc2VudGF0aW9uLnhtbC5yZWxzUEsBAhQDFAAAAAgA7y2NXaLN3x0eAAAAIAAAABUAAAAAAAAAAAAAAIAB/gAAAHBwdC9zbGlkZXMvc2xpZGUxLnhtbFBLAQIUAxQAAAAIAO8tjV3bp6IMHgAAACAAAAAVAAAAAAAAAAAAAACAAU8BAABwcHQvc2xpZGVzL3NsaWRlMi54bWxQSwECFAMUAAAACADvLY1dM3xZtR4AAAAgAAAAFQAAAAAAAAAAAAAAgAGgAQAAcHB0L3NsaWRlcy9zbGlkZTMueG1sUEsBAhQDFAAAAAgA7y2NXcuqLqAwAAAAPQAAABEAAAAAAAAAAAAAAIAB8QEAAHdvcmQvZG9jdW1lbnQueG1sUEsFBgAAAAAGAAYAlwEAAFACAAAAAA=="))
        let package = try DocumentPackage(bytes)
        XCTAssertEqual(try package.officeText(slides: true), ["Slide 2\n", "Slide 1\n"])
        XCTAssertEqual(try package.officeText(slides: false), ["A", "B\n"])
    }

    func testSpreadBoundariesAndLastOddPage() {
        XCTAssertEqual(Documents.spreadRange(1, count: 5, mode: "double"), 0..<2)
        XCTAssertEqual(Documents.spreadRange(3, count: 5, mode: "flip"), 2..<4)
        XCTAssertEqual(Documents.spreadRange(4, count: 5, mode: "double"), 4..<5)
        XCTAssertEqual(Documents.spreadRange(1, count: 5, mode: "single"), 1..<2)
        XCTAssertTrue(Documents.spreadRange(1, count: 0, mode: "double").isEmpty)
    }

    @MainActor
    func testOfficeAndBookMarkupRemainsEditableAfterSavingAndTurning() throws {
        for kind in [BlockKind.epub, .word, .presentation] {
            var block = BoardBlock(kind: kind, title: "阅读", text: "第一页\u{c}第二页\u{c}第三页", mode: "double")
            let size = try Documents.markupSize(block, index: 1)
            block.frame = CGRect(x: 0, y: 0, width: 2 * size.width + 8, height: size.height)
            let points = (0..<8).map { i in
                PKStrokePoint(location: CGPoint(x: size.width + 120 + CGFloat(i), y: 80),
                              timeOffset: Double(i) / 60, size: CGSize(width: 5, height: 5),
                              opacity: 1, force: 0.8, azimuth: 0, altitude: 1)
            }
            let path = PKStrokePath(controlPoints: points, creationDate: Date())
            var drawing = PKDrawing(strokes: [PKStroke(ink: PKInk(.pen, color: .blue), path: path)])
            let before = drawing.bounds
            let clean = try XCTUnwrap(Documents.preview(block, maxSize: block.frame.size)?.pngData())
            XCTAssertTrue(try Documents.collectPageInk(&block, drawing: &drawing))
            XCTAssertTrue(drawing.strokes.isEmpty)
            XCTAssertNil(block.pageInk)
            XCTAssertNotNil(block.documentInk?[1])
            XCTAssertNil(block.documentInk?[0])
            let marked = try XCTUnwrap(Documents.preview(block, maxSize: block.frame.size)?.pngData())
            XCTAssertNotEqual(clean, marked)
            block.page = 2
            let restored = try BoardStore.decode(BoardStore.encode(Board(blocks: [block])))
            XCTAssertThrowsError(try WebBoard.export(restored, visible: block.frame)) {
                XCTAssertEqual($0 as? WebBoardError, .page)
            }
            block = try XCTUnwrap(restored.blocks.first)
            XCTAssertFalse(try Documents.restorePageInk(&block, drawing: &drawing))
            let annotated = try Documents.document(Documents.annotatedPDF(block, drawing: drawing))
            XCTAssertEqual(annotated.pageCount, 3)
            block.page = 0
            XCTAssertTrue(try Documents.restorePageInk(&block, drawing: &drawing))
            XCTAssertNil(block.documentInk)
            XCTAssertEqual(drawing.strokes.count, 1)
            XCTAssertEqual(drawing.bounds.midX, before.midX, accuracy: 1)
            XCTAssertEqual(drawing.bounds.midY, before.midY, accuracy: 1)
            block.documentInk = [2: Data([1, 2])]
            XCTAssertThrowsError(try Documents.annotatedPDF(block, drawing: drawing))
        }
    }

    @MainActor
    func testOfficeLayoutUsesSlideGeometryEmbeddedBitmapAndPageBreaks() throws {
        // Minimal Office archive containing a reordered slide with a full-size
        // red bitmap and a Word page break followed by a second inline picture.
        let source = """
        UEsDBBQAAAAIAOg4jV3nRr55YAAAAIIAAAAUAAAAcHB0L3ByZXNlbnRhdGlvbi54bWyzKShKLU7NK0ksyczPU6jIzckrtiqyVSotyrMqUrKzKc
        5J8UzxKS6BshQyU2yVDA0MlBSKrEDM4oz8ciV9Oxt9FHXBVQrJFUB1RoaWRgYgxcmVtkpmFqYWIA5INbKddgBQSwMEFAAAAAgA6DiNXbweQYs6
        AAAAUwAAAB8AAABwcHQvX3JlbHMvcHJlc2VudGF0aW9uLnhtbC5yZWxzswlKzUksyczPK87ILCi2s0HmKnim2CoVZ+SXKymEJBalp5YAeTmZKa
        nF+mDKSK8iN0dJ385GH9UMAFBLAwQUAAAACADoOI1dSWaVFZ0AAAABAQAAFQAAAHBwdC9zbGlkZXMvc2xpZGUyLnhtbF2NAQrDIAxFryJeoFrW
        0RXrGQq7gdVCQbsSFexOv6SVMQYmJP6f/1T0lpXgtzjAyDNsA3Ct9nXWqiwQtHotCysjF5wd1ButXElsxi/ZykcrBCozSve+62lBQ3NdGr/uDA
        YXjLMjx8iUwZ36GR/3PwRliYtTxx9YJ6pKLCm+emVhFuCbgMU3nt/IadBIlqSfKdtDNQntQHiseDZv9QdQSwMEFAAAAAgA6DiNXbvjDQI/AAAA
        UwAAACAAAABwcHQvc2xpZGVzL19yZWxzL3NsaWRlMi54bWwucmVsc7MJSs1JLMnMzyvOyCwotrNB5ip4ptgqFWQml5QWpSophCQWpaeW2Crp6e
        nnpqZkJuoX6BXkpSvp29noo5oBAFBLAwQUAAAACADoOI1dUQ/aAkAAAABFAAAADwAAAHBwdC9tZWRpYS9wLnBuZ+sM8HPn5ZLiYmBg4PX0cAkC
        0owgzMEEJCeUB98DUjyeLo4hFXOSf5w/wMDAzMjIcPLfpPdAcQZPVz+XdU4JTQBQSwMEFAAAAAgA6DiNXU1sKhyHAAAAtAAAABEAAAB3b3JkL2
        RvY3VtZW50LnhtbEVO0QrDIAz8FckPuImFUdSf6H5gaugEteIss/v6pcJYnnJ3ubsov7k9YW6sp5hfc9Ww1zxXMKoYVY2y3Khm7qFFVLwRrqwd
        BTWUx4owxAXdlv1Qsbczy3UNYpIXGmDu+AO6tzEUVmdMFj2lBHeSnJo4FZZ1+bC3hqsQkqxP2qabHD7++9R8AVBLAwQUAAAACADoOI1dhA/HVG
        UAAACfAAAAHAAAAHdvcmQvX3JlbHMvZG9jdW1lbnQueG1sLnJlbHOzCUrNSSzJzM8rzsgsKLazQeYqeKbYKhVkJisphCQWpaeW2CrlpqZkJuoX
        6BXkpSvpY1GcWlGSWpSXmAPT4Zufkmqr5IomaquUUVJSUGylr5+ZV5aYk5miV5JaXKJfATJSH9U9AFBLAwQUAAAACADoOI1dUQ/aAkAAAABFAA
        AAEAAAAHdvcmQvbWVkaWEvcC5wbmfrDPBz5+WS4mJgYOD19HAJAtKMIMzBBCQnlAffA1I8ni6OIRVzkn+cP8DAwMzIyHDy36T3QHEGT1c/l3VO
        CU0AUEsBAhQDFAAAAAgA6DiNXedGvnlgAAAAggAAABQAAAAAAAAAAAAAAIABAAAAAHBwdC9wcmVzZW50YXRpb24ueG1sUEsBAhQDFAAAAAgA6D
        iNXbweQYs6AAAAUwAAAB8AAAAAAAAAAAAAAIABkgAAAHBwdC9fcmVscy9wcmVzZW50YXRpb24ueG1sLnJlbHNQSwECFAMUAAAACADoOI1dSWaV
        FZ0AAAABAQAAFQAAAAAAAAAAAAAAgAEJAQAAcHB0L3NsaWRlcy9zbGlkZTIueG1sUEsBAhQDFAAAAAgA6DiNXbvjDQI/AAAAUwAAACAAAAAAAA
        AAAAAAAIAB2QEAAHBwdC9zbGlkZXMvX3JlbHMvc2xpZGUyLnhtbC5yZWxzUEsBAhQDFAAAAAgA6DiNXVEP2gJAAAAARQAAAA8AAAAAAAAAAAAA
        AIABVgIAAHBwdC9tZWRpYS9wLnBuZ1BLAQIUAxQAAAAIAOg4jV1NbCochwAAALQAAAARAAAAAAAAAAAAAACAAcMCAAB3b3JkL2RvY3VtZW50Ln
        htbFBLAQIUAxQAAAAIAOg4jV2ED8dUZQAAAJ8AAAAcAAAAAAAAAAAAAACAAXkDAAB3b3JkL19yZWxzL2RvY3VtZW50LnhtbC5yZWxzUEsBAhQD
        FAAAAAgA6DiNXVEP2gJAAAAARQAAABAAAAAAAAAAAAAAAIABGAQAAHdvcmQvbWVkaWEvcC5wbmdQSwUGAAAAAAgACAAkAgAAhgQAAAAA
        """
        let package = try DocumentPackage(XCTUnwrap(Data(base64Encoded: source, options: .ignoreUnknownCharacters)))
        let slides = try package.officePages(slides: true)
        XCTAssertEqual(slides.count, 1)
        let slide = try XCTUnwrap(slides.first)
        XCTAssertEqual(slide.preview.width, 960)
        XCTAssertEqual(slide.preview.height, 540)
        XCTAssertTrue(slide.text.contains("Study"))
        let image = try XCTUnwrap(UIImage(data: slide.preview.image)?.cgImage)
        let color = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        var pixel: [UInt8] = [0, 0, 0, 0]
        try pixel.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: 1, height: 1,
                                                bitsPerComponent: 8, bytesPerRow: 4, space: color,
                                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        XCTAssertGreaterThan(pixel[0], 180)
        XCTAssertLessThan(pixel[1], 50)
        XCTAssertLessThan(pixel[2], 50)
        let pages = try package.officePages(slides: false)
        XCTAssertEqual(pages.count, 2)
        XCTAssertEqual(pages.map(\.text), ["Title", "Second"])
        XCTAssertEqual(pages.first?.preview.width, 612)
        XCTAssertEqual(pages.last?.preview.height, 792)
    }

    func testInlineSheetOnlyUpdatesTheUnchangedOriginalInItsAdmittedDesk() {
        var original = BoardBlock(kind: .sheet)
        original.rows = [["42"]]
        var draft = original
        draft.rows = [["43"]]

        func decision(_ current: BoardBlock?, owner: UInt64? = 9,
                      edited: BoardBlock? = nil) -> InlineSheetCommit {
            InlineSheetCommit.decision(original: original, draft: edited ?? draft, current: current,
                                       admittedOwner: 9, currentOwner: owner)
        }

        XCTAssertEqual(decision(nil, edited: original), .close)
        XCTAssertEqual(decision(original), .update)
        XCTAssertEqual(decision(nil), .keepDraft)
        var newer = original
        newer.rows = [["67"]]
        XCTAssertEqual(decision(newer), .keepDraft)
        newer = original
        newer.frame.origin.x += 12
        XCTAssertEqual(decision(newer), .keepDraft)
        XCTAssertEqual(decision(original, owner: 10), .keepDraft) // Account generation changed.
        XCTAssertEqual(decision(original, owner: nil), .keepDraft) // Locked or no current desk lease.
        var wrongID = draft
        wrongID.id = UUID().uuidString
        XCTAssertEqual(decision(original, edited: wrongID), .keepDraft)

        let legacy = BoardBlock(kind: .sheet)
        XCTAssertEqual(InlineSheetCommit.decision(original: legacy, draft: InlineSheetCommit.initialDraft(legacy),
                                                current: nil, admittedOwner: 9, currentOwner: 9), .close)
    }
}

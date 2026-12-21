import CoreText
import Darwin
import ImageIO
import PDFKit
import PencilKit
import XCTest
import UIKit
import UniformTypeIdentifiers
import ZIPFoundation
@testable import MilesWrite

final class DocsTests: XCTestCase {
    func testDocumentErrorsUseTranslatedDescriptionsAndKeepSourceFallback() throws {
        for code in ["en", "zh-Hant"] {
            let url = try XCTUnwrap(Bundle.main.url(forResource: code, withExtension: "lproj"))
            let localized = try XCTUnwrap(Bundle(url: url))
            for error in DocumentError.allCases {
                let expected = localized.localizedString(forKey: error.rawValue, value: "MISSING", table: nil)
                XCTAssertNotEqual(expected, "MISSING", "\(code): \(error)")
                XCTAssertFalse(expected.isEmpty)
                XCTAssertEqual(error.message(in: localized), expected)
            }
        }
        for error in DocumentError.allCases {
            XCTAssertEqual(error.localizedDescription, Bundle.main.localizedString(
                forKey: error.rawValue, value: error.rawValue, table: nil))
        }
    }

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
    func testTypedSheetRangesAndUnsupportedRotation() throws {
        var sheet = BoardBlock(kind: .sheet, rows: [["001", "2", ""]])
        sheet.numberCells = [1: 2]
        SheetFormula.edit("=SUM(A1:B1)", row: 0, column: 2, block: &sheet)
        XCTAssertEqual(sheet.rows[0][2], "2")
        let rotated = BoardBlock(kind: .sheet, rotation: .pi / 12, rows: [["text"]])
        XCTAssertThrowsError(try WebBoard.export(Board(blocks: [rotated]), visible: .zero))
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

    @MainActor
    func testStagedDocumentsCanRetryAfterNativeInkSettles() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let canvas = CanvasController(store: BoardStore(url: folder.appending(path: "placement.mwpk")))
        canvas.view.frame = CGRect(x: 0, y: 0, width: 740, height: 560)
        canvas.view.layoutIfNeeded()
        if !canvas.ready { canvas.restore() }
        XCTAssertTrue(canvas.ready)
        for kind in [BlockKind.epub, .word, .presentation] {
            let item = BoardBlock(kind: kind, frame: CGRect(x: 0, y: 0, width: 360, height: 480),
                                  text: "one\u{c}two", mode: "single")
            let before = canvas.blocks.map(\.id)
            canvas.instrument = .pen
            canvas.canvasViewDidBeginUsingTool(canvas.canvas)
            canvas.canvasViewDidEndUsingTool(canvas.canvas)
            XCTAssertTrue(canvas.inkBusy)
            XCTAssertFalse(canvas.placeStagedBlock(item, centerNew: true))
            XCTAssertNotNil(canvas.issue)
            XCTAssertEqual(canvas.blocks.map(\.id), before)

            // The delegate schedules the end-of-stroke handoff on the main queue.
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.async { continuation.resume() }
            }
            XCTAssertFalse(canvas.inkBusy)
            canvas.issue = nil
            XCTAssertTrue(canvas.placeStagedBlock(item, centerNew: true))
            XCTAssertEqual(canvas.blocks.map(\.id), before + [item.id])
            XCTAssertNil(canvas.issue)
        }
    }


    @MainActor
    func testPreparedPDFPagesRetryAfterNativeInkAndZoomThenInsertOnce() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "Lesson.pdf")
        let original = retryHandout()
        try original.write(to: url)
        let candidate = try await Documents.loadForPlacement(url, ownedTemporaryCopy: true)
        let scope = NotebookBackupTicket(book: UUID(), workspace: "guest", generation: 1)
        let selection = DeskFileImportSelection(context: scope, canvas: "editor")

        let existing = BoardBlock(kind: .text, title: "Existing", frame: CGRect(x: 30, y: 40, width: 220, height: 90),
                                  text: "Keep these notes")
        let store = BoardStore(url: folder.appending(path: "notebook.mwpk"))
        var before = Board.notebook()
        before.pages?.sheets.append(.init(pattern: .grid))
        before.blocks = [existing]
        try store.save(before)
        let canvas = CanvasController(store: store)
        canvas.view.frame = CGRect(x: 0, y: 0, width: 740, height: 560)
        canvas.view.layoutIfNeeded()
        if !canvas.ready { canvas.restore() }
        XCTAssertTrue(canvas.ready)
        XCTAssertEqual(canvas.currentPage, 0)
        let page = try XCTUnwrap(canvas.pdfInsertionPage)
        var pending = try XCTUnwrap(DeskPDFPageInsertion(candidate: candidate, selection: selection, destinationPage: page))

        canvas.canvasViewDidBeginUsingTool(canvas.canvas)
        canvas.canvasViewDidEndUsingTool(canvas.canvas)
        XCTAssertTrue(canvas.inkBusy)
        XCTAssertFalse(pending.begin(canInsert: canvas.canInsertPendingPDFPages))
        XCTAssertEqual(pending.status, .retry)
        XCTAssertEqual(canvas.blocks.map(\.id), [existing.id])
        XCTAssertEqual(canvas.pages?.sheets, before.pages?.sheets)
        XCTAssertEqual(pending.candidate.block.data, original)

        // Let the real delegate's end-of-stroke handoff complete, not a fixed-delay guess.
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertFalse(canvas.inkBusy)
        XCTAssertTrue(pending.begin(canInsert: canvas.canInsertPendingPDFPages))
        XCTAssertFalse(pending.begin(canInsert: true)) // A second button tap while splitting is ignored.
        let files = try await NotebookBackup.background { try NotePages.splitPDF(candidate.block) }
        XCTAssertEqual(files.count, 2)

        canvas.beginBoardZoom(at: CGPoint(x: 200, y: 200))
        XCTAssertFalse(canvas.canInsertPendingPDFPages)
        XCTAssertFalse(try pending.commit(canInsert: canvas.canInsertPendingPDFPages) {
            XCTFail("A temporary rejection must not call the insertion transaction.")
            return try canvas.insertPages(files, after: page)
        })
        XCTAssertEqual(pending.status, .retry)
        XCTAssertEqual(canvas.blocks.map(\.id), [existing.id])
        XCTAssertEqual(canvas.pages?.sheets, before.pages?.sheets)
        canvas.endBoardZoom()
        canvas.showPage(1)
        XCTAssertEqual(canvas.currentPage, 1) // The next attempt must keep the original paper anchor.
        XCTAssertFalse(try canvas.insertPages(files, after: UUID()))
        XCTAssertEqual(canvas.pages?.sheets, before.pages?.sheets)

        XCTAssertTrue(pending.begin(canInsert: canvas.canInsertPendingPDFPages))
        let destinationPage = pending.destinationPage
        XCTAssertTrue(try pending.commit(canInsert: canvas.canInsertPendingPDFPages) {
            try canvas.insertPages(files, after: destinationPage)
        })
        XCTAssertFalse(try pending.commit(canInsert: true) { try canvas.insertPages(files, after: page) })
        XCTAssertFalse(pending.begin(canInsert: true))
        XCTAssertEqual(pending.status, .inserted)
        let accepted = try XCTUnwrap(canvas.pages)
        XCTAssertEqual(accepted.sheets.count, 4)
        XCTAssertEqual(accepted.sheets[0].id, before.pages?.sheets[0].id)
        XCTAssertEqual(accepted.sheets[3].id, before.pages?.sheets[1].id)
        XCTAssertEqual(accepted.sheets[3].pattern, .grid)
        XCTAssertEqual(canvas.blocks.map(\.id), [existing.id] + files.map(\.id))
        XCTAssertEqual(canvas.blocks.first?.text, existing.text)
        for (offset, file) in canvas.blocks.dropFirst().enumerated() {
            XCTAssertTrue(accepted.frame(offset + 1).contains(file.frame))
            XCTAssertTrue(try Documents.document(file.data).page(at: 0)?.string?.contains("Lesson \(offset + 1)") == true)
        }

        canvas.undo()
        XCTAssertEqual(canvas.blocks.map(\.id), [existing.id])
        XCTAssertEqual(canvas.pages?.sheets, before.pages?.sheets)
        canvas.redo()
        XCTAssertEqual(canvas.blocks.map(\.id), [existing.id] + files.map(\.id))
        XCTAssertEqual(canvas.pages?.sheets, accepted.sheets)
        canvas.save()
        XCTAssertEqual(canvas.status, .saved)
        let reopened = try store.load()
        XCTAssertEqual(reopened.blocks.map(\.id), [existing.id] + files.map(\.id))
        XCTAssertEqual(reopened.pages?.sheets, accepted.sheets)
        XCTAssertEqual(try Data(contentsOf: url), original)
    }

    @MainActor
    func testSinglePageImportCanRejectAPlanWhenNativeInkMaterializesTheSpareSheet() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = BoardStore(url: folder.appending(path: "late-ink.mwpk"))
        try store.save(Board.notebook())
        let canvas = CanvasController(store: store)
        canvas.view.frame = CGRect(x: 0, y: 0, width: 740, height: 560)
        canvas.view.layoutIfNeeded()
        if !canvas.ready { canvas.restore() }

        let source = retryHandout(pages: 1)
        let candidate = try Documents.pdfForPlacement(named: "Single page.pdf", data: source)
        let block = NotePages.singleImportPage(candidate.block)
        let initial = try XCTUnwrap(canvas.pages)
        let virtual = initial.frame(initial.sheets.count)
        let points = (0...1).map { i in
            PKStrokePoint(location: CGPoint(x: virtual.midX + CGFloat(i) * 24, y: virtual.midY),
                          timeOffset: Double(i) * 0.02, size: CGSize(width: 5, height: 5),
                          opacity: 1, force: 0.8, azimuth: 0, altitude: 1)
        }
        let stroke = PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: points, creationDate: Date()))
        let native = canvas.canvas
        // Write to PencilKit before the delegate delivers its pending drawing change.
        native.delegate = nil
        native.drawing = PKDrawing(strokes: [stroke])
        defer { native.delegate = canvas }
        XCTAssertTrue(canvas.hasUnreportedInk)
        XCTAssertTrue(canvas.canEditPages)

        XCTAssertFalse(try canvas.insertPages([block]))
        XCTAssertTrue(canvas.blocks.isEmpty)
        let settled = try XCTUnwrap(canvas.pages)
        XCTAssertEqual(settled.sheets.count, 2)
        let writtenSheet = try XCTUnwrap(settled.sheets.last)
        XCTAssertEqual(canvas.drawing.strokes.count, 1)

        XCTAssertTrue(try canvas.insertPages([block]))
        XCTAssertEqual(canvas.pages?.sheets.count, 3)
        XCTAssertEqual(canvas.blocks.first?.id, block.id)
        XCTAssertEqual(canvas.blocks.first?.data, source)
        XCTAssertEqual(canvas.drawing.strokes.count, 1)
        XCTAssertTrue(canvas.pages?.sheets.contains(writtenSheet) == true)
    }

    @MainActor
    func testPageToolbarSinglePDFKeepsItsPhysicalOriginAcrossNavigationAndReorder() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "Single lesson.pdf")
        let original = retryHandout(pages: 1)
        try original.write(to: file)
        let candidate = try await Documents.loadForPlacement(file, ownedTemporaryCopy: true)
        XCTAssertTrue(candidate.allowsPDFPageInsertion)
        XCTAssertEqual(Documents.pageCount(candidate.block), 1)
        XCTAssertEqual(candidate.block.data, original)

        let a = NotePages.Sheet(pattern: .lines), b = NotePages.Sheet(pattern: .grid)
        let c = NotePages.Sheet(pattern: .dots)
        let sheets = NotePages(sheets: [a, b, c])
        let scope = NotebookBackupTicket(book: UUID(), workspace: "synthetic guest", generation: 11)
        let desk = "synthetic editor"

        func stroke(sheet: Int, x: CGFloat, y: CGFloat) -> PKStroke {
            let points = (0...1).map { (i: Int) in
                let point = CGPoint(x: x + CGFloat(24 * i), y: sheets.frame(sheet).minY + y + CGFloat(8 * i))
                return PKStrokePoint(location: point, timeOffset: Double(i) * 0.02, size: CGSize(width: 5, height: 5),
                                     opacity: 1, force: 0.8, azimuth: 0, altitude: 1)
            }
            return PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: points, creationDate: Date()))
        }
        let marks = [stroke(sheet: 0, x: 112, y: 190), stroke(sheet: 1, x: 260, y: 330)]
        let page0 = sheets.frame(0)
        let before = Board(drawing: PKDrawing(strokes: marks), center: CGPoint(x: page0.midX, y: page0.midY), pages: sheets)

        func editor(_ name: String, _ initial: Board) throws -> (CanvasController, BoardStore) {
            let store = BoardStore(url: folder.appending(path: name + ".mwpk"), bookID: scope.book)
            try store.save(initial, sharePDF: false)
            let board = CanvasController(store: store)
            board.view.frame = CGRect(x: 0, y: 0, width: 740, height: 560)
            board.view.layoutIfNeeded()
            if !board.ready { board.restore() }
            XCTAssertTrue(board.ready)
            return (board, store)
        }

        func received(_ origin: DeskFileImportSelection.Origin, fileURL: URL? = nil) -> DeskFileImportSelection {
            var picker = DeskFileImportSelection(context: scope, canvas: desk, origin: origin)
            XCTAssertTrue(picker.receive(fileURL ?? file, id: picker.id))
            return picker
        }

        func onA(_ board: CanvasController, fileURL: URL? = nil) throws -> DeskFileImportSelection {
            XCTAssertTrue(board.showPage(0, explicit: true))
            let page = try XCTUnwrap(board.pdfInsertionPage)
            XCTAssertEqual(page, a.id)
            return received(.pageToolbar(page), fileURL: fileURL)
        }

        func verify(_ state: Board, ordering: [UUID], pdfAt: Int?) throws {
            let actual = try XCTUnwrap(state.pages)
            XCTAssertEqual(actual.sheets.map(\.id), ordering)
            let ink = state.drawing.strokes
            XCTAssertEqual(ink.count, 2)
            for (offset, page) in [a, b].enumerated() {
                let index = try XCTUnwrap(actual.sheets.firstIndex(where: { $0.id == page.id }))
                XCTAssertEqual(actual.sheets[index].pattern, page.pattern)
                let mark = try XCTUnwrap(ink.indices.contains(offset) ? ink[offset] : nil)
                XCTAssertTrue(actual.frame(index).contains(mark.renderBounds))
                let want = marks[offset].renderBounds, got = mark.renderBounds
                XCTAssertEqual(mark.path.count, marks[offset].path.count)
                XCTAssertEqual(got.minX, want.minX, accuracy: 0.25)
                XCTAssertEqual(got.minY - actual.frame(index).minY, want.minY - sheets.frame(offset).minY, accuracy: 0.25)
                XCTAssertEqual(got.size.width, want.size.width, accuracy: 0.25)
                XCTAssertEqual(got.size.height, want.size.height, accuracy: 0.25)
            }
            if let pdfAt {
                XCTAssertEqual(state.blocks.map(\.id), [candidate.block.id])
                let pdf = try XCTUnwrap(state.blocks.first)
                XCTAssertEqual(pdf.data, original)
                XCTAssertTrue(actual.frame(pdfAt).contains(pdf.frame))
                XCTAssertTrue(try Documents.document(pdf.data).page(at: 0)?.string?.contains("Lesson 1") == true)
            } else {
                XCTAssertTrue(state.blocks.isEmpty)
            }
        }

        let (board, store) = try editor("navigate", before)
        XCTAssertTrue(board.showPage(sheets.sheets.count, explicit: true))
        XCTAssertEqual(board.pdfInsertionPage, c.id) // The reserve anchors to the last real sheet.
        let picker = try onA(board)
        XCTAssertTrue(board.showPage(1, explicit: true))
        XCTAssertEqual(board.pdfInsertionPage, b.id)
        XCTAssertEqual(try picker.insertToolbarSinglePDF(candidate, into: board, current: scope,
                                                         canvas: desk, writerGeneration: scope.generation), .inserted)
        let newPage = try XCTUnwrap(board.pages?.sheets.dropFirst().first?.id)
        try verify(board.scene, ordering: [a.id, newPage, b.id, c.id], pdfAt: 1)
        board.undo()
        try verify(board.scene, ordering: [a.id, b.id, c.id], pdfAt: nil)
        board.redo()
        try verify(board.scene, ordering: [a.id, newPage, b.id, c.id], pdfAt: 1)
        board.save()
        XCTAssertEqual(board.status, .saved)
        try verify(store.load(), ordering: [a.id, newPage, b.id, c.id], pdfAt: 1)

        let (reordered, _) = try editor("reorder", before)
        let movePicker = try onA(reordered)
        XCTAssertTrue(reordered.applyPageListAction(.move(a.id, by: 1, across: b.id)))
        XCTAssertTrue(reordered.showPage(0, explicit: true))
        XCTAssertEqual(reordered.pdfInsertionPage, b.id)
        XCTAssertEqual(try movePicker.insertToolbarSinglePDF(candidate, into: reordered, current: scope,
                                                             canvas: desk, writerGeneration: scope.generation), .inserted)
        let movedPDF = try XCTUnwrap(reordered.pages?.sheets.dropFirst(2).first?.id)
        try verify(reordered.scene, ordering: [b.id, a.id, movedPDF, c.id], pdfAt: 2)

        let (removed, _) = try editor("remove", before)
        let removedPicker = try onA(removed)
        XCTAssertTrue(removed.applyPageListAction(.delete(a.id)))
        XCTAssertTrue(removed.showPage(0, explicit: true))
        XCTAssertFalse(removed.containsPDFInsertionPage(a.id))
        do {
            // A detached controller cannot keep a first responder. Make sure
            // the failed insertion leaves the very same live editor in place.
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                .first { $0.activationState == .foregroundActive })
            let prior = scene.windows.first(where: \.isKeyWindow)
            let window = UIWindow(windowScene: scene)
            window.rootViewController = removed
            window.makeKeyAndVisible()
            defer { window.isHidden = true; prior?.makeKey() }
            window.layoutIfNeeded()
            removed.instrument = .text
            removed.beginCanvasText(at: CGPoint(x: 160, y: 110))
            XCTAssertTrue(removed.typingOnCanvas)
            let input = try XCTUnwrap(removed.view.subviews.flatMap(\.subviews).first {
                $0.accessibilityIdentifier == "canvas-editor"
            } as? UITextView)
            XCTAssertTrue(input.window === window && input.isFirstResponder)
            XCTAssertEqual(try removedPicker.insertToolbarSinglePDF(candidate, into: removed, current: scope,
                                                                    canvas: desk, writerGeneration: scope.generation), .retry)
            XCTAssertTrue(removed.typingOnCanvas, "Refusal must precede settling the unrelated editor.")
            XCTAssertTrue(input.window === window && input.isFirstResponder)
            XCTAssertEqual(removed.pages?.sheets.map(\.id), [b.id, c.id])
            XCTAssertTrue(removed.blocks.isEmpty)
            XCTAssertEqual(removed.drawing.strokes.count, 1)
            removed.finishCanvasText(cancel: true)
        }

        let (empty, _) = try editor("initial", Board.notebook())
        let initialPage = try XCTUnwrap(empty.pdfInsertionPage)
        let initialPicker = received(.pageToolbar(initialPage))
        let freshGeneration = NotebookBackupTicket(book: scope.book, workspace: scope.workspace, generation: 12)
        let otherWorkspace = NotebookBackupTicket(book: scope.book, workspace: "synthetic other", generation: scope.generation)
        let otherBook = NotebookBackupTicket(book: UUID(), workspace: scope.workspace, generation: scope.generation)
        let refused: [(NotebookBackupTicket, String, UInt64?)] = [
            (scope, desk, nil),
            (freshGeneration, desk, freshGeneration.generation),
            (otherWorkspace, desk, scope.generation),
            (otherBook, desk, scope.generation),
            (scope, "reopened editor", scope.generation)
        ]
        for (context, canvas, writer) in refused {
            XCTAssertEqual(try initialPicker.insertToolbarSinglePDF(candidate, into: empty, current: context,
                                                                    canvas: canvas, writerGeneration: writer), .retry)
        }
        let noOrigin = received(.pageToolbar(nil))
        XCTAssertEqual(try noOrigin.insertToolbarSinglePDF(candidate, into: empty, current: scope,
                                                          canvas: desk, writerGeneration: scope.generation), .retry)
        var cancelled = DeskFileImportSelection(context: scope, canvas: desk, origin: .pageToolbar(initialPage))
        XCTAssertTrue(cancelled.receive(nil, id: cancelled.id))
        XCTAssertEqual(try cancelled.insertToolbarSinglePDF(candidate, into: empty, current: scope,
                                                            canvas: desk, writerGeneration: scope.generation), .retry)
        let normal = received(.ordinary)
        XCTAssertEqual(try normal.insertToolbarSinglePDF(candidate, into: empty, current: scope,
                                                        canvas: desk, writerGeneration: scope.generation), .useExistingPlacement)
        let protected = UIGraphicsPDFRendererFormat()
        protected.documentInfo = [kCGPDFContextOwnerPassword as String: "synthetic-office",
                                  kCGPDFContextAllowsCopying as String: false]
        let protectedFile = folder.appending(path: "Protected.pdf")
        let protectedBytes = retryHandout(protected, pages: 1)
        try protectedBytes.write(to: protectedFile)
        let protectedSingle = try await Documents.loadForPlacement(protectedFile, ownedTemporaryCopy: true)
        let originalProtected = try Documents.document(protectedSingle.block.data)
        XCTAssertEqual(originalProtected.pageCount, 1)
        XCTAssertTrue(originalProtected.isEncrypted)
        XCTAssertFalse(originalProtected.allowsCopying)
        XCTAssertFalse(protectedSingle.allowsPDFPageInsertion)
        let (protectedBoard, _) = try editor("retain-protection", before)
        let protectedPicker = try onA(protectedBoard, fileURL: protectedFile)
        XCTAssertTrue(protectedBoard.showPage(1, explicit: true))
        XCTAssertEqual(protectedBoard.pdfInsertionPage, b.id)
        XCTAssertEqual(try protectedPicker.insertToolbarSinglePDF(protectedSingle, into: protectedBoard, current: scope,
                                                                  canvas: desk, writerGeneration: scope.generation), .inserted)
        let protectedPages = try XCTUnwrap(protectedBoard.pages)
        XCTAssertEqual(protectedPages.sheets.count, 4)
        XCTAssertEqual(protectedPages.sheets.first?.id, a.id)
        XCTAssertEqual(protectedPages.sheets.dropFirst(2).map(\.id), [b.id, c.id])
        XCTAssertEqual(protectedBoard.blocks.map(\.id), [protectedSingle.block.id])
        let embedded = try XCTUnwrap(protectedBoard.blocks.first)
        XCTAssertTrue(protectedPages.frame(1).contains(embedded.frame))
        XCTAssertEqual(embedded.data, protectedBytes)
        let retained = try Documents.document(embedded.data)
        XCTAssertEqual(retained.pageCount, originalProtected.pageCount)
        XCTAssertEqual(retained.isEncrypted, originalProtected.isEncrypted)
        XCTAssertEqual(retained.allowsCopying, originalProtected.allowsCopying)
        XCTAssertEqual(retained.allowsDocumentAssembly, originalProtected.allowsDocumentAssembly)
        XCTAssertEqual(try Data(contentsOf: protectedFile), protectedBytes)

        let multi = try Documents.pdfForPlacement(named: "Multiple.pdf", data: retryHandout())
        XCTAssertEqual(try initialPicker.insertToolbarSinglePDF(multi, into: empty, current: scope,
                                                                canvas: desk, writerGeneration: scope.generation), .useExistingPlacement)
        XCTAssertEqual(empty.pages?.sheets.map(\.id), [initialPage])
        XCTAssertTrue(empty.blocks.isEmpty)
        XCTAssertFalse(empty.undoManager?.canUndo == true)
        XCTAssertEqual(try initialPicker.insertToolbarSinglePDF(candidate, into: empty, current: scope,
                                                               canvas: desk, writerGeneration: scope.generation), .inserted)
        XCTAssertEqual(empty.pages?.sheets.count, 1) // The first harmless import still replaces blank paper.
        XCTAssertEqual(empty.blocks.map(\.id), [candidate.block.id])
        XCTAssertEqual(empty.blocks.first?.data, original)
        XCTAssertEqual(try Data(contentsOf: file), original)
    }

    @MainActor
    func testPendingPDFPageInsertionBindsExactFileDestinationAndExpiry() throws {
        let clock = ContinuousClock()
        let now = clock.now
        let scope = NotebookBackupTicket(book: UUID(), workspace: "guest", generation: 8)
        let selection = DeskFileImportSelection(context: scope, canvas: "editor")
        let candidate = try Documents.pdfForPlacement(named: "Lesson.pdf", data: retryHandout())
        let page = UUID()
        let pending = try XCTUnwrap(DeskPDFPageInsertion(candidate: candidate, selection: selection,
                                                         destinationPage: page, now: now))
        func current(_ ticket: NotebookBackupTicket? = nil, canvas: String = "editor",
                     file: String? = nil, nonce: UUID? = nil, at time: ContinuousClock.Instant? = nil) -> Bool {
            pending.isCurrent(in: ticket ?? scope, canvas: canvas, offerID: file ?? candidate.block.id,
                              nonce: nonce ?? selection.id, now: time ?? now)
        }
        XCTAssertTrue(current())
        XCTAssertFalse(current(NotebookBackupTicket(book: UUID(), workspace: scope.workspace, generation: 8)))
        XCTAssertFalse(current(NotebookBackupTicket(book: scope.book, workspace: "other", generation: 8)))
        XCTAssertFalse(current(NotebookBackupTicket(book: scope.book, workspace: scope.workspace, generation: 9)))
        XCTAssertFalse(current(canvas: "reloaded-editor"))
        XCTAssertFalse(current(file: "replacement"))
        XCTAssertFalse(current(nonce: UUID()))
        XCTAssertFalse(current(at: pending.expiresAt))
        XCTAssertFalse(pending.isCurrent(in: scope, canvas: "editor", offerID: nil, nonce: nil, now: now))

        let protected = UIGraphicsPDFRendererFormat()
        protected.documentInfo = [
            kCGPDFContextOwnerPassword as String: "synthetic-retry-owner",
            kCGPDFContextAllowsCopying as String: false
        ]
        let encrypted = try Documents.pdfForPlacement(named: "Protected.pdf", data: retryHandout(protected))
        XCTAssertFalse(encrypted.allowsPDFPageInsertion)
        XCTAssertNil(DeskPDFPageInsertion(candidate: encrypted, selection: selection, destinationPage: page, now: now))
    }

    @MainActor
    private func retryHandout(_ format: UIGraphicsPDFRendererFormat? = nil, pages: Int = 2) -> Data {
        UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 200, height: 280),
                             format: format ?? UIGraphicsPDFRendererFormat()).pdfData { context in
            for number in 1...pages {
                context.beginPage()
                ("Lesson \(number)" as NSString).draw(at: CGPoint(x: 20, y: 40), withAttributes: [
                    .font: UIFont.systemFont(ofSize: 16)
                ])
            }
        }
    }

    func testDeskFilePickerKeepsOnlyFirstCallbackFromCurrentPicker() {
        let context = NotebookBackupTicket(book: UUID(), workspace: "guest", generation: 8)
        var current = DeskFileImportSelection(context: context, canvas: "editor-1")
        let expired = DeskFileImportSelection(context: context, canvas: "editor-1")
        let file = URL(fileURLWithPath: "/tmp/lesson.pdf")
        let id = current.id
        XCTAssertFalse(current.receive(file, id: expired.id))
        XCTAssertNil(current.url)
        XCTAssertTrue(current.receive(file, id: id))
        XCTAssertFalse(current.receive(nil, id: id))
        XCTAssertEqual(current.url, file)
        XCTAssertTrue(current.ownsDestination(context, canvas: "editor-1"))
        XCTAssertFalse(current.ownsDestination(context, canvas: "reloaded-editor"))
        XCTAssertFalse(current.ownsDestination(NotebookBackupTicket(book: context.book, workspace: "other", generation: 8),
                                               canvas: "editor-1"))
        XCTAssertFalse(current.ownsDestination(NotebookBackupTicket(book: UUID(), workspace: context.workspace, generation: 8),
                                               canvas: "editor-1"))

        var cancelled = DeskFileImportSelection(context: context, canvas: "editor-1")
        let cancelledID = cancelled.id
        XCTAssertTrue(cancelled.receive(nil, id: cancelledID))
        XCTAssertFalse(cancelled.receive(file, id: cancelledID))
        XCTAssertNil(cancelled.url)
    }

    func testCoordinatedSnapshotIsIndependentAndCleanupCannotRemoveSource() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("handout.pdf")
        let original = Data(repeating: 7, count: (1 << 20) + 5)
        try original.write(to: source)
        let snapshot = try XCTUnwrap(Documents.importCopy(source, limit: original.count))
        defer { snapshot.discard() }
        XCTAssertNotEqual(snapshot.file, source)
        XCTAssertEqual(snapshot.file.lastPathComponent, source.lastPathComponent)
        let newer = Data("new revision".utf8)
        try newer.write(to: source, options: .atomic)
        XCTAssertEqual(try Data(contentsOf: snapshot.file), original)
        snapshot.discard()
        XCTAssertFalse(fm.fileExists(atPath: snapshot.file.path))
        XCTAssertEqual(try Data(contentsOf: source), newer)
        XCTAssertNil(try Documents.importCopy(source, limit: original.count, ownedTemporaryCopy: true))
    }

    func testCoordinatedSnapshotRefusesOversizeAndDirectoryWithoutChangingEither() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("exam.mwpk")
        let bytes = Data([1, 2, 3])
        try bytes.write(to: source)
        XCTAssertThrowsError(try CoordinatedImportSnapshot.make(source, limit: 2, oversized: DocumentError.large)) {
            XCTAssertEqual($0 as? DocumentError, .large)
        }
        XCTAssertThrowsError(try CoordinatedImportSnapshot.make(root, limit: 32, oversized: DocumentError.large))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path), ["exam.mwpk"])
        XCTAssertEqual(try Data(contentsOf: source), bytes)
    }

    func testTextImportSizeErrorsPreserveGlobalLimitAndInputFiles() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }

        let prefix = Data("Text fixture\n".utf8)
        let suffix = Data([0x0A])
        func state(_ file: FileHandle) throws -> stat {
            var information = stat()
            guard fstat(file.fileDescriptor, &information) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            return information
        }
        func verifyOriginal(_ url: URL, initial: stat, count: Int, _ label: String) throws {
            // URL.resourceValues may still cache the length from before truncate.
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let current = try state(file)
            XCTAssertEqual(current.st_dev, initial.st_dev, label)
            XCTAssertEqual(current.st_ino, initial.st_ino, label)
            XCTAssertEqual(current.st_size, off_t(count), label)
            XCTAssertEqual(try file.read(upToCount: prefix.count), prefix, label)
            try file.seek(toOffset: UInt64(count - suffix.count))
            XCTAssertEqual(try file.read(upToCount: suffix.count), suffix, label)
            XCTAssertTrue((try file.read(upToCount: 1) ?? Data()).isEmpty, label)
        }

        for ext in ["TXT", "md", "Csv", "tsv"] {
            let url = root.appendingPathComponent("attachment." + ext)
            try prefix.write(to: url)
            let original = try FileHandle(forReadingFrom: url)
            defer { try? original.close() }
            let identity = try state(original)
            for (count, expected) in [(Documents.maxTextBytes + 1, DocumentError.text),
                                      (Documents.maxBytes + 1, DocumentError.large)] {
                do {
                    let writer = try FileHandle(forWritingTo: url)
                    defer { try? writer.close() }
                    try writer.truncate(atOffset: UInt64(count))
                    try writer.seek(toOffset: UInt64(count - suffix.count))
                    try writer.write(contentsOf: suffix)
                }
                try verifyOriginal(url, initial: identity, count: count, "Before import: \(ext), \(count) bytes")
                for owned in [false, true] {
                    let label = "\(ext), \(count) bytes, ownedTemporaryCopy=\(owned)"
                    do {
                        _ = try await Documents.load(url, ownedTemporaryCopy: owned)
                        XCTFail("Oversized text was accepted: \(label)")
                    } catch { XCTAssertEqual(error as? DocumentError, expected, label) }
                    try verifyOriginal(url, initial: identity, count: count, "After reject: \(label)")
                }
            }
        }
    }

    func testTextImportKeepsExactByteBoundaryAndDecoders() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let boundary = root.appendingPathComponent("lesson.txt")
        try Data(repeating: 65, count: Documents.maxTextBytes).write(to: boundary)
        let boardText = try await Documents.load(boundary)
        XCTAssertEqual(boardText.text.utf8.count, Documents.maxTextBytes)
        let note = root.appendingPathComponent("lesson.MD")
        try Data([0xff, 0xfe, 0x2d, 0x4e]).write(to: note)
        let markdown = try await Documents.load(note, ownedTemporaryCopy: true)
        XCTAssertEqual(markdown.text, "中")
        for (ext, separator) in [("CSV", ","), ("TSV", "\t")] {
            let url = root.appendingPathComponent("table." + ext)
            try Data(("A" + separator + "中").utf8).write(to: url)
            let table = try await Documents.load(url)
            XCTAssertEqual(table.rows, [["A", "中"]])
        }
    }

    @MainActor
    func testFilesPDFRoutingRetainsPagesAndRequiresAnUnambiguousType() async throws {
        let rect = CGRect(x: 0, y: 0, width: 300, height: 400)
        let bytes = UIGraphicsPDFRenderer(bounds: rect).pdfData { context in
            context.beginPage()
            context.beginPage()
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let named = root.appendingPathComponent("讲义.PDF")
        try bytes.write(to: named)
        // Both the Files picker copy and an open-in-place URL use the direct loader.
        for owned in [false, true] {
            let ordinary = try await Documents.load(named, ownedTemporaryCopy: owned)
            XCTAssertEqual(ordinary.kind, .pdf)
            XCTAssertEqual(ordinary.pdfSizes, [rect.size, rect.size])
            XCTAssertEqual(ordinary.data, bytes)
        }

        let typed = try XCTUnwrap(Documents.importedPDF(named: "讲义", ext: "", providerDeclaresPDF: true, data: bytes))
        XCTAssertEqual(typed.title, "讲义")
        XCTAssertEqual(typed.kind, .pdf)
        XCTAssertEqual(typed.data, bytes)
        XCTAssertEqual(typed.pdfSizes, [rect.size, rect.size])
        XCTAssertNil(try Documents.importedPDF(named: "讲义", ext: "", providerDeclaresPDF: false, data: bytes))
        XCTAssertNil(try Documents.importedPDF(named: "讲义.png", ext: "png", providerDeclaresPDF: true, data: bytes))
        for invalid in [Data("not a PDF".utf8), Data("%PDF-1.7\n%%EOF".utf8)] {
            XCTAssertThrowsError(try Documents.importedPDF(named: "讲义", ext: "", providerDeclaresPDF: true, data: invalid))
        }
    }

    @MainActor
    func testInvalidFileFailsWithoutSaving() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = BoardStore(url: folder.appending(path: "original.mwpk"))
        let original = BoardBlock(kind: .text, text: "unchanged")
        let points = (0...3).map { index in
            PKStrokePoint(location: CGPoint(x: 4096 + index, y: 4096), timeOffset: Double(index) / 60,
                          size: CGSize(width: 3, height: 3), opacity: 1, force: 1, azimuth: 0, altitude: 1)
        }
        let stroke = PKStroke(ink: PKInk(.pen, color: .red), path: PKStrokePath(controlPoints: points, creationDate: Date()))
        try store.save(Board(drawing: PKDrawing(strokes: [stroke]), blocks: [original]))
        let files = try store.journalFiles()
        let contents = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        let board = CanvasController(store: store)
        board.view.frame = CGRect(x: 0, y: 0, width: 740, height: 560)
        board.view.layoutIfNeeded()
        if !board.ready { board.restore() }
        XCTAssertTrue(board.ready)
        for ext in ["pdf", "xlsx", "png", "epub", "pptx", "docx", "unknown"] {
            let url = folder.appending(path: "test." + ext)
            let bytes = Data("bad".utf8)
            try bytes.write(to: url)
            do {
                let item = try await Documents.loadForPlacement(url)
                _ = board.placeStagedBlock(item.block, centerNew: true)
                XCTFail("Invalid " + ext + " file accepted")
            } catch let error as DocumentError {
                let expected: DocumentError = ext == "pdf" ? .pdf : (ext == "unknown" ? .unsupported : .invalid)
                XCTAssertEqual(error, expected, ext)
            } catch is Archive.ArchiveError {
                XCTAssertTrue(["xlsx", "epub", "pptx", "docx"].contains(ext), ext)
            }
            XCTAssertEqual(try Data(contentsOf: url), bytes)
            XCTAssertEqual(board.blocks, [original])
            XCTAssertEqual(try store.journalFiles(), files)
            XCTAssertFalse(board.undoManager?.canUndo == true)
            XCTAssertEqual(board.drawing.strokes.count, 1)
            try FileManager.default.removeItem(at: url)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), contents)
        }
        let pdf = folder.appending(path: "test.pdf")
        let bytes = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 200, height: 300))
            .pdfData { context in context.beginPage(); context.beginPage() }
        try bytes.write(to: pdf)
        let context = NotebookBackupTicket(book: UUID(), workspace: "guest", generation: 1)
        var selection = DeskFileImportSelection(context: context, canvas: "original")
        let picker = selection.id
        XCTAssertTrue(selection.receive(pdf, id: picker))
        let item = try await Documents.loadForPlacement(pdf)
        XCTAssertFalse(selection.receive(pdf, id: picker))
        XCTAssertFalse(selection.ownsDestination(context, canvas: "reopened"))
        XCTAssertTrue(selection.ownsDestination(context, canvas: "original"))
        XCTAssertEqual(Documents.pageCount(item.block), 2)
        XCTAssertTrue(board.placeStagedBlock(item.block, centerNew: true))
        XCTAssertEqual(board.blocks.map(\.id), [original.id, item.block.id])
        board.undo()
        board.save()
        let reopened = try store.load()
        XCTAssertEqual(reopened.blocks, [original])
        XCTAssertEqual(reopened.drawing.strokes.count, 1)
        XCTAssertEqual(reopened.drawing.strokes.first?.path.count, points.count)
        XCTAssertEqual(try Data(contentsOf: pdf), bytes)
    }
}

extension DocsTests {
    func testOfficeRelationshipOrderAndExplicitBreaks() throws {
        // Numeric filenames are out of order. slide3.xml is intentionally orphaned.
        let bytes = try XCTUnwrap(Data(base64Encoded: "UEsDBBQAAAAIAO8tjV2g0mX+TQAAAHwAAAAUAAAAcHB0L3ByZXNlbnRhdGlvbi54bWyzKShKLU7NK0ksyczPU6jIzckrtiqyVSotyrMqUrKzKc5J8UzxKS6BshQyU2yVjEzNlBSKrEDMIs8UIyV9VElzJElDkKQ+whB9ZNvsAFBLAwQUAAAACADvLY1djCCD1UIAAACHAAAAHwAAAHBwdC9fcmVscy9wcmVzZW50YXRpb24ueG1sLnJlbHOzCUrNSSzJzM8rzsgsKLazQeYqeKbYKhV5phgqKYQkFqWnltgqFedkpqQW64MpQ72K3Bwlfex6jLDrMYLp0Ue1FwBQSwMEFAAAAAgA7y2NXaLN3x0eAAAAIAAAABUAAABwcHQvc2xpZGVzL3NsaWRlMS54bWyzKc5JsbMpsLMpsQvOyUxJVTC00S+xs9EHiuiDpABQSwMEFAAAAAgA7y2NXdunogweAAAAIAAAABUAAABwcHQvc2xpZGVzL3NsaWRlMi54bWyzKc5JsbMpsLMpsQvOyUxJVTCy0S+xs9EHiuiDpABQSwMEFAAAAAgA7y2NXTN8WbUeAAAAIAAAABUAAABwcHQvc2xpZGVzL3NsaWRlMy54bWyzKc5JsbMpsLMpsQvOyUxJVTC20S+xs9EHiuiDpABQSwMEFAAAAAgA7y2NXcuqLqAwAAAAPQAAABEAAAB3b3JkL2RvY3VtZW50LnhtbLNJyU8uzU3NK7GzKbCzKbFztNEHMpOKFEoqC1JtlQoS01OV9EESTmAJfaAifbgWAFBLAQIUAxQAAAAIAO8tjV2g0mX+TQAAAHwAAAAUAAAAAAAAAAAAAACAAQAAAABwcHQvcHJlc2VudGF0aW9uLnhtbFBLAQIUAxQAAAAIAO8tjV2MIIPVQgAAAIcAAAAfAAAAAAAAAAAAAACAAX8AAABwcHQvX3JlbHMvcHJlc2VudGF0aW9uLnhtbC5yZWxzUEsBAhQDFAAAAAgA7y2NXaLN3x0eAAAAIAAAABUAAAAAAAAAAAAAAIAB/gAAAHBwdC9zbGlkZXMvc2xpZGUxLnhtbFBLAQIUAxQAAAAIAO8tjV3bp6IMHgAAACAAAAAVAAAAAAAAAAAAAACAAU8BAABwcHQvc2xpZGVzL3NsaWRlMi54bWxQSwECFAMUAAAACADvLY1dM3xZtR4AAAAgAAAAFQAAAAAAAAAAAAAAgAGgAQAAcHB0L3NsaWRlcy9zbGlkZTMueG1sUEsBAhQDFAAAAAgA7y2NXcuqLqAwAAAAPQAAABEAAAAAAAAAAAAAAIAB8QEAAHdvcmQvZG9jdW1lbnQueG1sUEsFBgAAAAAGAAYAlwEAAFACAAAAAA=="))
        let package = try DocumentPackage(bytes)
        XCTAssertEqual(try package.officeText(slides: true), ["Slide 2\n", "Slide 1\n"])
        XCTAssertEqual(try package.officeText(slides: false), ["A", "B\n"])
    }
}

extension DocsTests {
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

    func testBoardVideoUsesProtectedLocalMovieAndRejectsPlaylists() async throws {
        let bytes = Data([0,0,0,24]) + Data("ftypisom".utf8)
        let block = BoardBlock(kind: .video, title: "../external/movie", data: bytes, videoType: "video/quicktime")
        let file = try await Documents.videoFile(block)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertEqual(file.pathExtension, "mov")
        XCTAssertEqual(file.deletingLastPathComponent().standardizedFileURL.path, URL.temporaryDirectory.standardizedFileURL.path)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        var playlist = block
        playlist.data = Data("#EXTM3U\nhttps://invalid.test/movie".utf8)
        do {
            _ = try await Documents.videoFile(playlist)
            XCTFail("playlist accepted")
        } catch { XCTAssertTrue(error is DocumentError) }
    }
}

extension DocsTests {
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
}

extension DocsTests {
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
}

extension DocsTests {
    func testPDFPageStripMatchesWebWithMixedSizesGapsAndOddLastPage() {
        let sizes = [CGSize(width: 200, height: 300), CGSize(width: 400, height: 220),
                     CGSize(width: 250, height: 150), CGSize(width: 300, height: 350),
                     CGSize(width: 180, height: 260)]
        var item = BoardBlock(kind: .pdf, frame: CGRect(origin: CGPoint(x: -30, y: 40), size: sizes[0]),
                              page: 3, pdfSizes: sizes)
        var strip = PDFPageStrip(item)
        XCTAssertEqual(strip.pages.map { $0.rect.minY }, [40, 356, 592, 758, 1124])
        XCTAssertEqual(item.focusFrame, strip.pages[3].rect)
        XCTAssertNil(strip.hit(CGPoint(x: 10, y: 349)))
        item.mode = "double"
        item.updatePDFFrame()
        strip = PDFPageStrip(item)
        XCTAssertEqual(strip.pages.map { $0.rect.minY }, [40, 40, 356, 356, 722])
        XCTAssertEqual(strip.pages.map { $0.rect.minX }, [-30, 182, -30, 232, -30])
        XCTAssertEqual(strip.hit(CGPoint(x: 240, y: 700)), 3)
        XCTAssertNil(strip.hit(CGPoint(x: 224, y: 385)))
        XCTAssertEqual(item.focusFrame, CGRect(x: -30, y: 356, width: 562, height: 350))
        XCTAssertEqual(strip.row(at: 4), strip.pages[4].rect)
        item.mode = "flip"
        item.updatePDFFrame()
        strip = PDFPageStrip(item)
        XCTAssertEqual(strip.pages.map { $0.index }, [2, 3])
        XCTAssertEqual(strip.pages.map { $0.rect.minX }, [-30, 222])
        XCTAssertEqual(item.frame, item.focusFrame)
        item.page = 4
        item.updatePDFFrame()
        XCTAssertEqual(PDFPageStrip(item).pages.map { $0.index }, [4])
        XCTAssertEqual(item.frame.size, sizes[4])
    }

    func testKnownPDFPageAndSpreadMatchFullLayoutAfterDocumentChanges() {
        var item = BoardBlock(kind: .pdf, frame: CGRect(x: -70.5, y: 11.25, width: 90, height: 100))
        for count in [1, 2, 5, 32, 999, 1000] {
            item.pdfSizes = (0..<count).map { index in
                CGSize(width: CGFloat((index * 73) % 211) + 0.25,
                       height: CGFloat((index * 13 + count) % 299) + 0.75)
            }
            item.frame.origin.y += 7.5
            for mode in ["single", "double", "flip"] {
                item.mode = mode
                for index in Set([0, count / 2, max(0, count - 2), count - 1]) {
                    item.page = index
                    let full = PDFPageStrip(item)
                    let placement = PDFPageStrip.currentPlacement(in: item)
                    XCTAssertEqual(placement?.page, full.pages.first { $0.index == index }?.rect)
                    XCTAssertEqual(placement?.row, full.row(at: index))
                }
            }
        }
        item.page = -1
        XCTAssertNil(PDFPageStrip.currentPlacement(in: item))
        item.page = 1000
        XCTAssertNil(PDFPageStrip.currentPlacement(in: item))
        item.page = 0
        item.pdfSizes = nil
        XCTAssertEqual(item.focusFrame, item.frame)
    }

    func testPDFStripFarViewportDoesNotMountEveryPage() {
        let size = CGSize(width: 540, height: 720)
        let block = BoardBlock(kind: .pdf, frame: CGRect(origin: .zero, size: size),
                               page: 999, pdfSizes: Array(repeating: size, count: 1000))
        let layout = PDFPageStrip(block)
        XCTAssertTrue(block.valid)
        XCTAssertEqual(block.focusFrame.minY, 735264)
        XCTAssertEqual(layout.visible(in: block.focusFrame).map { $0.index }, [999])
        XCTAssertEqual(layout.hit(block.focusCenter), 999)
        XCTAssertTrue(layout.visible(in: CGRect(x: 600, y: 0, width: 80, height: 900)).isEmpty)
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
}

extension DocsTests {
    @MainActor
    func testFocusEditsOriginalCanvasAndSavesAllFilesAndHiddenInk() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let store = BoardStore(url: folder.appending(path: "focus.mwpk"))
        defer { try? FileManager.default.removeItem(at: folder) }
        let c = CanvasController(store: store)
        c.view.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        c.view.layoutIfNeeded()
        if !c.ready { c.restore() }
        let canvas = c.canvas
        let center = c.boardCenter
        let rect = CGRect(x: 0, y: 0, width: 240, height: 300)
        let bytes = UIGraphicsPDFRenderer(bounds: rect).pdfData { $0.beginPage() }
        var file = BoardBlock(kind: .pdf, title: "Page.pdf", frame: rect, data: bytes, pdfSizes: [rect.size])
        file.center(at: center)
        let other = BoardBlock(kind: .text, frame: file.frame.offsetBy(dx: 260, dy: 0), text: "Hidden")
        c.apply(file, centerNew: false)
        c.apply(other, centerNew: false)
        c.instrument = .pen
        func sample(_ x: CGFloat, _ y: CGFloat = 0) -> InkSample {
            InkSample(point: CGPoint(x: center.x + x, y: center.y + y), time: 0,
                      force: 0.5, altitude: .pi/2, azimuth: 0, roll: 0)
        }
        func dot(_ x: CGFloat) throws -> PKStroke {
            var model = InkModel(zoom: 1, size: 4, angle: 0, instrument: .pen)
            model.update([sample(x)], ending: true)
            return try XCTUnwrap(model.stroke(color: .black))
        }
        let hidden = try dot(260)
        c.replaceInk(PKDrawing(strokes: [try dot(0), hidden]))
        c.undoManager?.removeAllActions()
        let zoom = canvas.zoomScale
        let origin = canvas.contentOffset
        let all = c.blocks
        c.enterFocus(file)
        XCTAssertTrue(c.isFocused)
        XCTAssertTrue(c.canvas === canvas)
        XCTAssertEqual(canvas.zoomScale, zoom)
        XCTAssertEqual(canvas.contentOffset, origin)
        XCTAssertEqual(c.blocks.map(\.id), [file.id])
        XCTAssertNil(c.hit(other.focusCenter))
        XCTAssertEqual(c.drawing.strokes.count, 1)
        XCTAssertFalse(c.canUndo)
        XCTAssertFalse(c.mayReload)
        for tool in Instrument.allCases {
            c.instrument = tool
            XCTAssertTrue(c.isFocused)
            XCTAssertEqual(c.drawing.strokes.count, 1)
        }
        c.instrument = .eraser
        c.tools.byStroke = true
        XCTAssertTrue(c.canvas.tool is PKEraserTool)
        // Exercise the focus boundary with the drawing after a full erasure.
        c.replaceInk(PKDrawing())
        XCTAssertTrue(c.drawing.strokes.isEmpty)
        c.undo()
        XCTAssertEqual(c.drawing.strokes.count, 1)
        c.redo()
        XCTAssertTrue(c.drawing.strokes.isEmpty)
        c.instrument = .pen
        c.appendInk(try dot(60))
        c.save()
        let saved = try store.load()
        XCTAssertEqual(saved.blocks.map(\.id), all.map(\.id))
        XCTAssertEqual(saved.drawing.strokes.count, 2)
        XCTAssertEqual(saved.drawing.strokes.first?.renderBounds.midX ?? 0, hidden.renderBounds.midX, accuracy: 1)
        c.exitFocus()
        XCTAssertFalse(c.isFocused)
        XCTAssertEqual(c.hit(other.focusCenter)?.id, other.id)
        XCTAssertEqual(c.drawing.strokes.count, 2)
        XCTAssertEqual(c.drawing.strokes.last?.renderBounds.midX ?? 0, center.x + 60, accuracy: 2)
        c.undo()
        XCTAssertEqual(c.drawing.strokes.first?.renderBounds.midX ?? 0, center.x, accuracy: 2)
        XCTAssertEqual(c.blocks, all)
        c.redo()
        XCTAssertEqual(c.drawing.strokes.last?.renderBounds.midX ?? 0, center.x + 60, accuracy: 2)
        c.enterFocus(file)
        c.change(file.id, to: nil)
        XCTAssertFalse(c.isFocused)
        XCTAssertEqual(c.blocks, [other])
        c.undo()
        XCTAssertEqual(c.blocks, all)
    }

    @MainActor
    func testCanvasPDFNavigationOnlyHostsNearbyTilesAndCommitsReaderInkOnce() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = BoardStore(url: folder.appending(path: "Test.mwpk"))
        let canvas = CanvasController(store: store)
        canvas.view.frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        canvas.view.layoutIfNeeded()
        if !canvas.ready { canvas.restore() }
        let rect = CGRect(x: 0, y: 0, width: 410, height: 590)
        let bytes = UIGraphicsPDFRenderer(bounds: rect).pdfData { context in
            for _ in 0..<37 { context.beginPage() }
        }
        canvas.apply(BoardBlock(kind: .pdf, title: "Long.pdf", frame: rect, data: bytes,
                                pdfSizes: Array(repeating: rect.size, count: 37)))
        var item = try XCTUnwrap(canvas.activeBlock)
        item.page = 36
        canvas.apply(item, centerNew: false)
        XCTAssertEqual(canvas.hit(canvas.boardCenter)?.page, 36)
        let firstRow = try XCTUnwrap(canvas.readingHit(CGPoint(x: item.frame.midX, y: item.frame.midY)))
        XCTAssertEqual(firstRow.file.id, item.id)
        XCTAssertEqual(firstRow.file.page, 0) // Stored reading page is 36.
        XCTAssertEqual(firstRow.focusFrame, item.frame)
        XCTAssertEqual(canvas.readingHit(canvas.boardCenter)?.focusFrame, item.focusFrame)
        XCTAssertTrue(item.isVisible(in: canvas.visible))
        XCTAssertFalse(item.frame.intersects(canvas.visible))
        let views = canvas.view.subviews.flatMap { $0.subviews }.compactMap { $0 as? PDFPageTile }
        XCTAssertTrue((1...3).contains(views.count))
        let ink = PKInk(.pen, color: .blue)
        let center = canvas.boardCenter
        let points = (0..<4).map { i in
            PKStrokePoint(location: CGPoint(x: center.x + CGFloat(i) * 4, y: center.y), timeOffset: Double(i) / 60,
                          size: CGSize(width: 5, height: 5), opacity: 1, force: 1, azimuth: 0, altitude: 1)
        }
        let stroke = PKStroke(ink: ink, path: PKStrokePath(controlPoints: points, creationDate: Date()))
        canvas.replaceInk(PKDrawing(strokes: [stroke]))
        var reader = try canvas.beginReading(item)
        XCTAssertNotNil(reader.pageInk?[36])
        XCTAssertEqual(canvas.drawing.strokes.count, 1)
        reader.mode = "flip"
        reader.page = 2
        canvas.endReading(reader)
        XCTAssertTrue(canvas.drawing.strokes.isEmpty)
        var flip = try XCTUnwrap(canvas.activeBlock)
        XCTAssertNotNil(flip.pageInk?[36])
        XCTAssertNil(canvas.hit(flip.focusCenter))
        XCTAssertEqual(canvas.hit(flip.focusCenter, reading: true)?.page, 2)
        XCTAssertEqual(canvas.readingHit(flip.focusCenter)?.focusFrame, flip.focusFrame)
        flip.mode = "double"
        flip.page = 36
        canvas.apply(flip, centerNew: false)
        XCTAssertEqual(canvas.drawing.strokes.count, 1)
        XCTAssertNil(canvas.activeBlock?.pageInk)
        XCTAssertEqual(canvas.hit(canvas.boardCenter)?.page, 36)
        canvas.save()
        XCTAssertEqual(try store.load().drawing.strokes.count, 1)
    }
}

extension DocsTests {
    func testRotatedContinuousPDFIncludesLastWidePageInSpatialIndex() throws {
        var file = BoardBlock(kind: .pdf, frame: CGRect(x: -400, y: 0, width: 200, height: 280), rotation: .pi / 3)
        file.pdfSizes = [CGSize(width: 200, height: 280), CGSize(width: 900, height: 1500)]
        let last = try XCTUnwrap(PDFPageStrip(file).pages.last)
        let point = CGPoint(x: last.rect.maxX - 1, y: last.rect.maxY - 1).applying(file.worldToPDF.inverted())
        XCTAssertFalse(file.frame.contains(point))
        let window = CGRect(origin: point, size: CGSize(width: 1, height: 1))
        XCTAssertEqual(CanvasSpatialIndex([file.canvasBounds]).candidates(in: window), [0])
    }

    func testPDFTileRefinementsKeepTheNewestTierWithoutDroppingAnotherVisibleTile() throws {
        var first = PDFTileRefinementSlot<Int>()
        var second = PDFTileRefinementSlot<Int>()
        let low = try XCTUnwrap(first.offer(128))
        let other = try XCTUnwrap(second.offer(2048))
        for tier in [256, 512, 1024, 512] { XCTAssertNil(first.offer(tier)) }
        let last = try XCTUnwrap(first.finish(low.ticket))
        XCTAssertEqual(last.request, 512) // Latest, not first or highest.
        XCTAssertEqual(other.request, 2048)
        XCTAssertNil(first.finish(low.ticket)) // A duplicate completion is stale.
        XCTAssertNil(first.finish(last.ticket))
        XCTAssertNil(second.finish(other.ticket))
        XCTAssertNotNil(second.offer(128))
    }

    func testPDFTileRefinementResetDoesNotDrainReplacementGeneration() throws {
        var slot = PDFTileRefinementSlot<Int>()
        let old = try XCTUnwrap(slot.offer(128))
        XCTAssertNil(slot.offer(256))
        slot.clear() // Removed or superseded by a new source or ink.
        let current = try XCTUnwrap(slot.offer(128))
        XCTAssertNil(slot.offer(2048))
        XCTAssertNil(slot.finish(old.ticket))
        let last = try XCTUnwrap(slot.finish(current.ticket))
        XCTAssertEqual(last.request, 2048)
        XCTAssertNil(slot.finish(last.ticket))
        slot.clear()
        XCTAssertNotNil(slot.offer(512))
    }

    func testPDFRasterIdleBurstUsesOneWorkerAndKeepsTheLatestDeadline() throws {
        var idle = PDFRasterIdleWindow()
        let now = ContinuousClock.now
        let first = try XCTUnwrap(idle.touch(at: now))
        XCTAssertEqual(first.first, now + .seconds(20))
        for step in 1...100 {
            XCTAssertNil(idle.touch(at: now + .milliseconds(step)))
        }
        let deadline = now + .milliseconds(20_100)
        XCTAssertEqual(idle.wake(first.ticket, at: first.first), .wait(deadline))
        XCTAssertEqual(idle.wake(first.ticket, at: deadline), .release)
    }

    func testPDFRasterIdleTrimRejectsOldWakeEvenIfNewAccessHasTheSameTime() throws {
        var idle = PDFRasterIdleWindow()
        let now = ContinuousClock.now
        let old = try XCTUnwrap(idle.touch(at: now))
        idle.clear()
        XCTAssertEqual(idle.wake(old.ticket, at: old.first), .stale)
        let next = try XCTUnwrap(idle.touch(at: now))
        XCTAssertNotEqual(old.ticket, next.ticket)
        XCTAssertEqual(idle.wake(old.ticket, at: old.first), .stale)
        XCTAssertEqual(idle.wake(next.ticket, at: next.first), .release)
    }

    func testPDFPageRasterLRUIncludesInkScaleAndCost() throws {
        let small = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 32)).image { $0.fill(CGRect(x: 0, y: 0, width: 32, height: 32)) }
        let cg = try XCTUnwrap(small.cgImage)
        let cost = cg.height * cg.bytesPerRow
        var cache = PDFRasterCache(limit: cost * 2)
        cache.insert(small, page: 0, edge: 256, ink: nil)
        cache.insert(small, page: 1, edge: 256, ink: nil)
        XCTAssertNil(cache.image(page: 0, edge: 512, ink: nil))
        XCTAssertNil(cache.image(page: 0, edge: 256, ink: Data([1])))
        XCTAssertNotNil(cache.image(page: 0, edge: 256, ink: nil))
        cache.insert(small, page: 2, edge: 256, ink: nil)
        XCTAssertNil(cache.image(page: 1, edge: 256, ink: nil))
        XCTAssertNotNil(cache.image(page: 0, edge: 256, ink: nil))
        XCTAssertEqual(cache.cost, cost * 2)
        let doc = PDFRasterCache.Source(block: "a", bytes: Data([1]))
        let other = PDFRasterCache.Source(block: "b", bytes: Data([1]))
        cache.insert(small, page: 1, edge: 256, ink: nil, document: doc)
        XCTAssertNil(cache.image(page: 1, edge: 256, ink: nil, document: other))
        XCTAssertNotNil(cache.image(page: 1, edge: 256, ink: nil, document: doc))
    }

    @MainActor
    func testVisiblePDFLevelBorrowsOnlyTheBestMatchingRaster() throws {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8))
        let first = renderer.image { _ in }
        let second = renderer.image { _ in }
        let doc = PDFRasterCache.Source(block: "a", bytes: Data([1]))
        let revised = PDFRasterCache.Source(block: "a", bytes: Data([2]))
        let other = PDFRasterCache.Source(block: "b", bytes: Data([1]))
        let ink = Data([42])
        var cache = PDFRasterCache()
        cache.insert(second, page: 4, edge: 512, ink: ink, document: doc)
        cache.insert(first, page: 4, edge: 128, ink: ink, document: doc)
        let before = cache.cost
        let fallback = try XCTUnwrap(cache.visibleLevel(page: 4, edge: 2048, ink: ink, document: doc))
        XCTAssertEqual(fallback.edge, 512)
        XCTAssertTrue(fallback.image === second)
        XCTAssertTrue(cache.visibleLevel(page: 4, edge: 512, ink: ink, document: doc)?.image === second)
        XCTAssertTrue(cache.visibleLevel(page: 4, edge: 256, ink: ink, document: doc)?.image === first)
        XCTAssertNil(cache.visibleLevel(page: 4, edge: 64, ink: ink, document: doc))
        XCTAssertNil(cache.visibleLevel(page: 3, edge: 2048, ink: ink, document: doc))
        XCTAssertNil(cache.visibleLevel(page: 4, edge: 2048, ink: nil, document: doc))
        XCTAssertNil(cache.visibleLevel(page: 4, edge: 2048, ink: ink, document: revised))
        XCTAssertNil(cache.visibleLevel(page: 4, edge: 2048, ink: ink, document: other))
        XCTAssertNil(cache.image(page: 4, edge: 2048, ink: ink, document: doc))
        XCTAssertEqual(cache.cost, before)
    }

    @MainActor
    func testEditableBackupRestoresIndependentPagesAndPreservesTheOriginalPDF() throws {
        let pages = NotePages(sheets: [.init(), .init()])
        let data = retryHandout()
        let handout = BoardBlock(kind: .pdf, frame: CGRect(x: 20, y: 40, width: 200, height: 300),
                                 data: data, pdfSizes: [CGSize(width: 200, height: 300), CGSize(width: 200, height: 300)])
        let text = BoardBlock(kind: .text, frame: CGRect(x: 30, y: pages.frame(1).minY + 60,
                                                         width: 120, height: 70), text: "Original")
        let board = Board(blocks: [handout, text], pages: pages)
        let bytes = try BoardStore.encode(board)
        var copy = try BoardStore.decode(bytes)
        XCTAssertEqual(copy.pages?.sheets.count, 2)
        XCTAssertEqual(copy.blocks.first?.data, data)
        XCTAssertEqual(copy.blocks.last?.text, "Original")
        copy.blocks[1].text = "Edited copy"
        let edited = try BoardStore.decode(BoardStore.encode(copy))
        XCTAssertEqual(edited.blocks.last?.text, "Edited copy")
        XCTAssertEqual(try BoardStore.decode(bytes).blocks.last?.text, "Original")
        XCTAssertEqual(PDFDocument(data: NoteRenderer(board, pages: pages).pdf())?.pageCount, 2)
    }

    @MainActor
    func testPagedExportWritesSamePageGeometryAndSearchableTextDirectlyToFile() throws {
        let original = CGRect(x: 0, y: 0, width: 200, height: 300)
        let source = UIGraphicsPDFRenderer(bounds: original).pdfData { target in
            target.beginPage()
            ("Searchable text" as NSString).draw(at: CGPoint(x: 10, y: 10),
                                                 withAttributes: [.font: UIFont.systemFont(ofSize: 16)])
        }
        let pages = NotePages(sheets: [NotePages.Sheet(), NotePages.Sheet()])
        let file = BoardBlock(kind: .pdf, frame: original.offsetBy(dx: 40, dy: 50), data: source, pdfSizes: [original.size])
        let export = NoteRenderer(Board(blocks: [file], pages: pages), pages: pages)
        let direct = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: direct) }
        try export.writePDF(to: direct)
        let streamed = try XCTUnwrap(PDFDocument(url: direct))
        let buffered = try XCTUnwrap(PDFDocument(data: export.pdf()))
        XCTAssertEqual(streamed.pageCount, 2)
        XCTAssertEqual(streamed.pageCount, buffered.pageCount)
        for page in 0..<streamed.pageCount {
            XCTAssertEqual(streamed.page(at: page)?.bounds(for: .mediaBox), buffered.page(at: page)?.bounds(for: .mediaBox))
            XCTAssertEqual(streamed.page(at: page)?.string, buffered.page(at: page)?.string)
        }
        XCTAssertTrue(streamed.page(at: 0)?.string?.contains("Searchable text") == true)
    }

    @MainActor
    func testWholeNotebookPDFIncludesOnlyTheStoredInkOnItsAttachmentLeaf() throws {
        let natural = CGRect(x: 0, y: 0, width: 160, height: 200)
        let handout = UIGraphicsPDFRenderer(bounds: natural).pdfData { output in
            for text in ["LEFT", "RIGHT"] {
                output.beginPage()
                (text as NSString).draw(at: CGPoint(x: 10, y: 10),
                                        withAttributes: [.font: UIFont.systemFont(ofSize: 14)])
            }
        }
        let points = (0..<7).map { i in
            PKStrokePoint(location: CGPoint(x: 40 + 12 * i, y: 100), timeOffset: Double(i) / 60,
                          size: CGSize(width: 12, height: 12), opacity: 1, force: 1, azimuth: 0, altitude: 1)
        }
        let stroke = PKStroke(ink: PKInk(.pen, color: .red), path: PKStrokePath(controlPoints: points, creationDate: Date()))
        let leaf = CGSize(width: 240, height: 300)
        var file = BoardBlock(kind: .pdf, frame: CGRect(x: 80, y: 100, width: 492, height: 300),
                              data: handout, mode: "double", pdfSizes: [leaf, leaf])
        let pages = NotePages(sheets: [NotePages.Sheet(), NotePages.Sheet()])
        file.pageInk = [1: PKDrawing(strokes: [stroke]).dataRepresentation()]
        let export = NoteRenderer(Board(blocks: [file], pages: pages), pages: pages)
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try export.writePDF(to: url)
        let pdf = try XCTUnwrap(PDFDocument(url: url))
        XCTAssertEqual(pdf.pageCount, 2)
        let first = try XCTUnwrap(pdf.page(at: 0))
        XCTAssertTrue(first.string?.contains("LEFT") == true)
        XCTAssertTrue(first.string?.contains("RIGHT") == true)

        // Render the actual shared bytes to a fixed RGBA buffer. Count saturated red,
        // independent of PDF metadata, glyph antialiasing, and image display scale.
        func redCounts(_ page: PDFPage) throws -> (left: Int, right: Int) {
            let w = 384, h = 543
            let cg = try XCTUnwrap(page.thumbnail(of: CGSize(width: w, height: h), for: .mediaBox).cgImage)
            var rgba = [UInt8](repeating: 0, count: w * h * 4)
            try rgba.withUnsafeMutableBytes { bytes in
                let g = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                                bytesPerRow: 4 * w, space: CGColorSpaceCreateDeviceRGB(),
                                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
                g.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
            var left = 0, right = 0
            for p in 0..<(w * h) {
                let i = p * 4
                if rgba[i] > 180, rgba[i + 1] < 75, rgba[i + 2] < 75 {
                    if p % w < 163 { left += 1 } else { right += 1 }
                }
            }
            return (left, right)
        }

        let ink = try redCounts(first)
        XCTAssertEqual(ink.left, 0) // The facing leaf was never annotated.
        XCTAssertGreaterThan(ink.right, 10)
        let other = try redCounts(XCTUnwrap(pdf.page(at: 1)))
        XCTAssertEqual(other.left + other.right, 0) // No board-level duplicate on the next sheet.

        // A source PDF need not paint a background. The reference reader must
        // preserve white paper underneath an annotated leaf even on a dark sheet.
        let dark = NoteRenderer(Board(blocks: [file], paper: .dark, pages: pages), pages: pages)
        let reference = try XCTUnwrap(dark.referencePage(0).cgImage)
        let scale = CGFloat(reference.width) / NotePages.size.width
        func luminance(x: CGFloat, y: CGFloat) throws -> UInt8 {
            let region = CGRect(x: floor(x * scale), y: floor(y * scale), width: 1, height: 1)
            let sample = try XCTUnwrap(reference.cropping(to: region))
            var gray = [UInt8](repeating: 0, count: 1)
            try gray.withUnsafeMutableBytes { bytes in
                let ctx = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: 1, height: 1,
                                                  bitsPerComponent: 8, bytesPerRow: 1, space: CGColorSpaceCreateDeviceGray(),
                                                  bitmapInfo: CGImageAlphaInfo.none.rawValue))
                ctx.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            }
            return gray[0]
        }
        XCTAssertLessThan(try luminance(x: 30, y: 145), 100) // notebook paper
        XCTAssertGreaterThan(try luminance(x: 400, y: 145), 235) // inside marked right leaf

        file.pageInk = [1: Data([0])]
        let damaged = NoteRenderer(Board(blocks: [file], pages: pages), pages: pages)
        let badURL = url.deletingLastPathComponent().appending(path: UUID().uuidString + ".pdf")
        defer { try? FileManager.default.removeItem(at: badURL) }
        XCTAssertThrowsError(try damaged.writePDF(to: badURL))
    }

    @MainActor
    func testPDFTileSurvivesParserEvictionAndRejectsReplacedSource() async throws {
        let rect = CGRect(x: 0, y: 0, width: 128, height: 128)
        func leaf(_ id: String, _ color: UIColor) -> BoardBlock {
            let data = UIGraphicsPDFRenderer(bounds: rect).pdfData { target in
                target.beginPage()
                target.cgContext.setFillColor(color.cgColor)
                target.cgContext.fill(rect)
            }
            var file = BoardBlock(kind: .pdf, frame: rect, data: data, mode: "single")
            file.id = id
            return file
        }
        let worker = DocumentRasterizer()
        let first = leaf("first", .red)
        let initialImage = await worker.image(first, preferredEdge: 128)
        let initial = try XCTUnwrap(initialImage)
        _ = await worker.image(leaf("second", .green), preferredEdge: 128)
        _ = await worker.image(leaf("third", .yellow), preferredEdge: 128)
        let revisit = await worker.image(first, preferredEdge: 128)
        XCTAssertTrue(revisit === initial)
        let replacement = await worker.image(leaf("first", .blue), preferredEdge: 128)
        XCTAssertNotNil(replacement)
        XCTAssertFalse(replacement === initial)
        XCTAssertNotEqual(replacement?.pngData(), initial.pngData())
        await worker.releasePDF()
        let afterRelease = await worker.image(first, preferredEdge: 128)
        XCTAssertFalse(afterRelease === initial)
    }

}

extension DocsTests {
    func testClassroomOverviewDrawsEquationAttachment() throws {
        let formula = #"$$\frac{1}{2}$$"#
        let value = TutorTextRenderer(source: formula, size: 24, color: .black).attributedText()
        XCTAssertFalse(value.string.contains("$"))
        let attachment = try XCTUnwrap(value.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment)
        XCTAssertNotNil(attachment.image)
        let rect = CGRect(x: 0, y: 0, width: 300, height: 160)
        let page = UIGraphicsImageRenderer(size: rect.size)
        let blank = page.image { _ in }
        let equation = BoardBlock(kind: .text, frame: rect, text: formula, size: 24)
        let drawn = page.image { _ in ClassroomExport.drawText(equation, fallback: .black) }
        XCTAssertNotEqual(try XCTUnwrap(blank.pngData()), try XCTUnwrap(drawn.pngData()))
        XCTAssertEqual(equation.text, formula)
    }
}

extension DocsTests {
    func testClassroomTableDrawsLastRowAtBoardScale() {
        let frame = CGRect(x: 0, y: 0, width: 380, height: 180)
        var rows = Array(repeating: ["", ""], count: 20)
        rows[0] = ["Header"]
        let grid = BoardTableLayout(rows: rows, frame: frame)
        XCTAssertEqual(grid.columns, 2)
        XCTAssertEqual(grid.cell(19, 1).maxY, frame.maxY, accuracy: 0.01)
        XCTAssertLessThan(grid.fontSize, grid.height)
        func rendered(_ cells: [[String]]) -> Data? {
            let sheet = BoardBlock(kind: .sheet, frame: frame, rows: cells, size: 22)
            return UIGraphicsImageRenderer(size: frame.size).image { renderer in
                ClassroomExport.drawTable(sheet, in: renderer.cgContext)
            }.pngData()
        }
        let before = rendered(rows)
        rows[19][1] = "Final answer"
        XCTAssertNotEqual(before, rendered(rows))
    }
}

extension DocsTests {
    @MainActor
    func testNavigationDoesNotBecomeAnEditOrMoveInkBetweenPages() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let rect = CGRect(x: 0, y: 0, width: 360, height: 480)
        let bytes = UIGraphicsPDFRenderer(bounds: rect).pdfData { context in
            for _ in 0..<4 { context.beginPage() }
        }
        for kind in [BlockKind.epub, .word, .presentation, .pdf] {
            let canvas = CanvasController(store: BoardStore(url: folder.appending(path: kind.rawValue + ".mwpk")))
            canvas.view.frame = CGRect(x: 0, y: 0, width: 740, height: 560)
            canvas.view.layoutIfNeeded()
            if !canvas.ready { canvas.restore() }
            canvas.apply(BoardBlock(kind: kind, frame: rect, text: "one\u{c}two",
                                    data: kind == .pdf ? bytes : nil, mode: kind == .pdf ? "flip" : "single"))
            var first = try XCTUnwrap(canvas.activeBlock)
            let points = (0..<4).map { i in
                PKStrokePoint(location: CGPoint(x: first.frame.minX + 100 + CGFloat(i), y: first.frame.midY),
                              timeOffset: Double(i) / 60, size: CGSize(width: 3, height: 3),
                              opacity: 1, force: 1, azimuth: 0, altitude: 1)
            }
            canvas.appendInk(PKStroke(ink: PKInk(.pen, color: .black),
                                      path: PKStrokePath(controlPoints: points, creationDate: Date())))
            let next = kind == .pdf ? 2 : 1
            var reader = try canvas.beginReading(first)
            reader.page = next
            canvas.finishReading(reader)
            canvas.undo()
            XCTAssertEqual(canvas.activeBlock?.page, next)
            XCTAssertTrue(canvas.drawing.strokes.isEmpty)
            XCTAssertNotNil(canvas.activeBlock?.markupInk?[0])
            var edited = try canvas.beginReading(XCTUnwrap(canvas.activeBlock))
            edited.notes[next] = "note"
            canvas.finishReading(edited)
            canvas.undo()
            XCTAssertEqual(canvas.activeBlock?.page, next)
            XCTAssertNil(canvas.activeBlock?.notes[next])
            first = try XCTUnwrap(canvas.activeBlock)
            first.page = 0
            canvas.apply(first, centerNew: false)
            XCTAssertEqual(canvas.drawing.strokes.count, 1)
            canvas.save()
        }
    }
}

extension DocsTests {
    @MainActor
    func testCopyRestrictedPDFRemainsReadableButIsNotStagedForTutor() async throws {
        let bounds = CGRect(x: 0, y: 0, width: 240, height: 320)
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [
            kCGPDFContextOwnerPassword as String: "synthetic-test-owner",
            kCGPDFContextAllowsCopying as String: false
        ]
        func render(_ options: UIGraphicsPDFRendererFormat) -> Data {
            UIGraphicsPDFRenderer(bounds: bounds, format: options).pdfData { context in
                context.beginPage()
                ("laboratory handout" as NSString).draw(at: CGPoint(x: 16, y: 40),
                                                       withAttributes: [.font: UIFont.systemFont(ofSize: 14)])
            }
        }
        let data = render(format)
        let item = BoardBlock(kind: .pdf, frame: bounds, data: data, pdfSizes: [bounds.size])
        let pdf = try Documents.document(data)
        XCTAssertFalse(pdf.allowsCopying, "The synthetic PDF must exercise the author restriction")
        XCTAssertNotNil(Documents.preview(item, maxSize: bounds.size))
        XCTAssertThrowsError(try NotePages.splitPDF(item)) { error in
            XCTAssertEqual(error as? DocumentError, .pdfPageInsertion)
        }
        XCTAssertFalse(try BoardSearchIndex.entries(Board(blocks: [item])).contains { $0.text.contains("laboratory") })
        XCTAssertFalse(TutorSources.permitsCanvasCapture([item], in: bounds))
        XCTAssertTrue(TutorSources.permitsCanvasCapture([item], in: bounds.offsetBy(dx: 800, dy: 0)))
        XCTAssertThrowsError(try Tutor.previews(item, pages: [1]))

        // Inspect the same JSON that would be passed to the assistant, without making a request.
        var catalog = TutorCatalog([item], adaptive: true)
        do {
            try await catalog.inspectRequested(["ref": 1, "page": 1], current: [item], allowedVideo: nil)
            XCTFail("Restricted PDF extraction should be rejected before staging text or an image")
        } catch let error as DocumentError {
            XCTAssertEqual(error, .pdfExtraction)
        }
        let reads = try XCTUnwrap(catalog.json["reads"] as? [TutorJSON])
        XCTAssertTrue(reads.isEmpty)

        let allowed = BoardBlock(kind: .pdf, frame: bounds, data: render(UIGraphicsPDFRendererFormat()), pdfSizes: [bounds.size])
        XCTAssertTrue(TutorSources.permitsCanvasCapture([allowed], in: bounds))
        let detail = try TutorSources.pageDetail(allowed, page: 1)
        XCTAssertTrue(detail.text?.contains("laboratory") == true)
        XCTAssertFalse(detail.image.isEmpty)
    }

    @MainActor
    func testMultipageImportOnlyOffersPageInsertionWhenPermitted() async throws {
        let bounds = CGRect(x: 0, y: 0, width: 240, height: 320)
        func render(_ format: UIGraphicsPDFRendererFormat) -> Data {
            UIGraphicsPDFRenderer(bounds: bounds, format: format).pdfData { page in
                for number in 1...2 {
                    page.beginPage()
                    ("Synthetic page \(number)" as NSString).draw(
                        at: CGPoint(x: 20, y: 40), withAttributes: [.font: UIFont.systemFont(ofSize: 14)]
                    )
                }
            }
        }
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [
            kCGPDFContextOwnerPassword as String: "synthetic-page-insertion-owner",
            kCGPDFContextAllowsCopying as String: false
        ]
        let bytes = render(format)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Protected.pdf")
        try bytes.write(to: url)

        let restricted = try await Documents.loadForPlacement(url, ownedTemporaryCopy: true)
        let dropped = try DroppedAttachment.receive(url, as: .pdf).importCandidate(named: "Protected")
        XCTAssertFalse(dropped.allowsPDFPageInsertion)
        XCTAssertEqual(dropped.block.data, bytes)
        XCTAssertEqual(Documents.pageCount(restricted.block), 2)
        XCTAssertFalse(restricted.allowsPDFPageInsertion)
        XCTAssertEqual(restricted.block.data, bytes)
        XCTAssertEqual(try Documents.document(restricted.block.data).pageCount, 2)
        XCTAssertNotNil(Documents.preview(restricted.block, maxSize: bounds.size))
        XCTAssertThrowsError(try NotePages.splitPDF(restricted.block)) { error in
            XCTAssertEqual(error as? DocumentError, .pdfPageInsertion)
        }

        let allowed = try Documents.pdfForPlacement(named: "Open.pdf", data: render(UIGraphicsPDFRendererFormat()))
        XCTAssertTrue(allowed.allowsPDFPageInsertion)
        let pages = try NotePages.splitPDF(allowed.block)
        XCTAssertEqual(pages.count, 2)
        for (index, page) in pages.enumerated() {
            let pdf = try Documents.document(page.data)
            XCTAssertEqual(pdf.pageCount, 1)
            XCTAssertTrue(pdf.page(at: 0)?.string?.contains("Synthetic page \(index + 1)") == true)
        }
    }

    @MainActor
    func testAssemblyRestrictedPDFStillPermitsCopyingAndPreservesOriginal() throws {
        // Synthetic two-page PDF, generated with an empty user password and
        // PDF assembly denied (AES-128); the independent copy flag remains set.
        // No PDF library or external file is needed to create it at test time.
        let bytes = try XCTUnwrap(Data(base64Encoded: """
        JVBERi0xLjcKJcK1wrYKCjEgMCBvYmoKPDwvVHlwZS9DYXRhbG9nL1BhZ2VzIDIgMCBSPj4KZW5kb2JqCgoyIDAgb2Jq
        Cjw8L1R5cGUvUGFnZXMvQ291bnQgMi9LaWRzWzQgMCBSIDcgMCBSXT4+CmVuZG9iagoKMyAwIG9iago8PC9Gb250PDwv
        aGVsdiA1IDAgUj4+Pj4KZW5kb2JqCgo0IDAgb2JqCjw8L1R5cGUvUGFnZS9NZWRpYUJveFswIDAgMTAwIDE1MF0vUm90
        YXRlIDAvUmVzb3VyY2VzIDMgMCBSL1BhcmVudCAyIDAgUi9Db250ZW50c1s2IDAgUl0+PgplbmRvYmoKCjUgMCBvYmoK
        PDwvVHlwZS9Gb250L1N1YnR5cGUvVHlwZTEvQmFzZUZvbnQvSGVsdmV0aWNhL0VuY29kaW5nL1dpbkFuc2lFbmNvZGlu
        Zz4+CmVuZG9iagoKNiAwIG9iago8PC9MZW5ndGggOTYvRmlsdGVyL0ZsYXRlRGVjb2RlPj4Kc3RyZWFtCsOIjsyP9VSs
        k6zWidouzWLI2SCn7AxVdaCwX013d3wU3I32q3ljWFMSuV19RHerTNhkVR+x7J11atFXuZHfdJVK58eijPBc5B1Dszud
        Jt0v1vYYZfra659p4QKU1Zxy/AplbmRzdHJlYW0KZW5kb2JqCgo3IDAgb2JqCjw8L1R5cGUvUGFnZS9NZWRpYUJveFsw
        IDAgMTAwIDE1MF0vUm90YXRlIDAvUmVzb3VyY2VzIDMgMCBSL1BhcmVudCAyIDAgUi9Db250ZW50c1s4IDAgUl0+Pgpl
        bmRvYmoKCjggMCBvYmoKPDwvTGVuZ3RoIDk2L0ZpbHRlci9GbGF0ZURlY29kZT4+CnN0cmVhbQojy3YBaGIuigxEpTOg
        N8IS0RqNJ7SotDpSzcuGa3OzUFEIYMNAjCgk8W9QdJ+LleUDRDMOPNkmBYMs8U+Gz0Ry33zZOmFYqRzPqREGlaAO/cMp
        C4CoLLMbwgMb9ODTw/0KZW5kc3RyZWFtCmVuZG9iagoKeHJlZgowIDkKMDAwMDAwMDAwMCA2NTUzNSBmIAowMDAwMDAw
        MDE2IDAwMDAwIG4gCjAwMDAwMDAwNjIgMDAwMDAgbiAKMDAwMDAwMDEyMCAwMDAwMCBuIAowMDAwMDAwMTYxIDAwMDAw
        IG4gCjAwMDAwMDAyNjggMDAwMDAgbiAKMDAwMDAwMDM1NyAwMDAwMCBuIAowMDAwMDAwNTIxIDAwMDAwIG4gCjAwMDAw
        MDA2MjggMDAwMDAgbiAKCnRyYWlsZXIKPDwvU2l6ZSA5L1Jvb3QgMSAwIFIvSURbPDc2Mjg1MjM5NThDMzlBMzFDMzk2
        QzM4MjFDQzI5MEMzPjw4QkU5MTBCRERBQTFGMUE1NDJFNUEyN0NFQjExNTM0Nj5dL0VuY3J5cHQ8PC9GaWx0ZXIvU3Rh
        bmRhcmQvUiA0L1YgNC9MZW5ndGggMTI4L1AgLTEwMjgvRW5jcnlwdE1ldGFkYXRhIHRydWUvU3RtRi9TdGRDRi9TdHJG
        L1N0ZENGL0NGPDwvU3RkQ0Y8PC9BdXRoRXZlbnQvRG9jT3Blbi9DRk0vQUVTVjIvTGVuZ3RoIDE2Pj4+Pi9PPDQ4RjIx
        OTdBMkVBMUZFQzgzMTlCNTg2QTZENkIyMUMwOEU2ODY1RDc3MTBCQzA3QTQ4QUJEQTMxRUY4MUVDQUM+L1U8MkY3MjM3
        NzhERkVDMDg4NjM2MTNEMjk3RTkwQTRBNjMyOEJGNEU1RTRFNzU4QTQxNjQwMDRFNTZGRkZBMDEwOD4+Pj4+CnN0YXJ0
        eHJlZgo3OTIKJSVFT0YK
        """, options: .ignoreUnknownCharacters))
        let choice = try Documents.pdfForPlacement(named: "Assembly restricted.pdf", data: bytes)
        let document = try Documents.extractionPDF(choice.block.data)
        recordNativePDFPermissions(document, label: "copy allowed, assembly denied")
        XCTAssertTrue(document.isEncrypted)
        XCTAssertTrue(document.allowsCopying)
        XCTAssertEqual(document.pageCount, 2)
        XCTAssertTrue(document.page(at: 0)?.string?.contains("Page 1") == true)
        XCTAssertTrue(document.page(at: 1)?.string?.contains("Page 2") == true)
        XCTAssertEqual(choice.pdfPageInsertion, .keepEncryptedOriginal)
        XCTAssertFalse(choice.allowsPDFPageInsertion)
        XCTAssertEqual(choice.block.data, bytes)
        XCTAssertNotNil(Documents.preview(choice.block, maxSize: CGSize(width: 100, height: 150)))

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = BoardStore(url: folder.appendingPathComponent("retained-original.mwpk"))
        try store.save(Board(blocks: [choice.block]))
        let restored = try XCTUnwrap(store.load().blocks.first)
        XCTAssertEqual(restored.id, choice.block.id)
        let restoredBytes = try XCTUnwrap(restored.data)
        XCTAssertEqual(restoredBytes, bytes)
        let restoredPDF = try Documents.extractionPDF(restoredBytes)
        XCTAssertEqual(restoredPDF.pageCount, 2)
        XCTAssertTrue(restoredPDF.allowsCopying)
        XCTAssertFalse(try Documents.pdfForPlacement(named: restored.title, data: restoredBytes).allowsPDFPageInsertion)

        XCTAssertThrowsError(try NotePages.splitPDF(choice.block)) { error in
            XCTAssertEqual(error as? DocumentError, .pdfPageInsertion)
        }
    }

    @MainActor
    func testReadableEncryptedPDFKeepsOriginalAndLockedPDFIsRejected() throws {
        // Companion AES-128 fixture: copying and assembly are both allowed in the
        // original. Neither Apple permission API distinguishes it from the
        // assembly-restricted fixture. The app retains both encrypted originals.
        let bytes = try XCTUnwrap(Data(base64Encoded: """
        JVBERi0xLjcKJcK1wrYKCjEgMCBvYmoKPDwvVHlwZS9DYXRhbG9nL1BhZ2VzIDIgMCBSPj4KZW5kb2JqCgoyIDAgb2Jq
        Cjw8L1R5cGUvUGFnZXMvQ291bnQgMi9LaWRzWzQgMCBSIDcgMCBSXT4+CmVuZG9iagoKMyAwIG9iago8PC9Gb250PDwv
        aGVsdiA1IDAgUj4+Pj4KZW5kb2JqCgo0IDAgb2JqCjw8L1R5cGUvUGFnZS9NZWRpYUJveFswIDAgMTAwIDE1MF0vUm90
        YXRlIDAvUmVzb3VyY2VzIDMgMCBSL1BhcmVudCAyIDAgUi9Db250ZW50c1s2IDAgUl0+PgplbmRvYmoKCjUgMCBvYmoK
        PDwvVHlwZS9Gb250L1N1YnR5cGUvVHlwZTEvQmFzZUZvbnQvSGVsdmV0aWNhL0VuY29kaW5nL1dpbkFuc2lFbmNvZGlu
        Zz4+CmVuZG9iagoKNiAwIG9iago8PC9MZW5ndGggOTYvRmlsdGVyL0ZsYXRlRGVjb2RlPj4Kc3RyZWFtCnpznS+2kFM/
        KvfFTOEprFXanT4CeEVqqXMWbCjkSroUP3XWaKQeDg4nvPCW1aWyx4jOUN+RwZZAGBKtxhFzQ825fOO0Gy9/3t9kestd
        Cn+wD4EZEfmDbNVFUeQZ11gowgplbmRzdHJlYW0KZW5kb2JqCgo3IDAgb2JqCjw8L1R5cGUvUGFnZS9NZWRpYUJveFsw
        IDAgMTAwIDE1MF0vUm90YXRlIDAvUmVzb3VyY2VzIDMgMCBSL1BhcmVudCAyIDAgUi9Db250ZW50c1s4IDAgUl0+Pgpl
        bmRvYmoKCjggMCBvYmoKPDwvTGVuZ3RoIDk2L0ZpbHRlci9GbGF0ZURlY29kZT4+CnN0cmVhbQqadkUkT73t3WNPVLZn
        8mHFguWkt2RN4UndJS9M2zZgtwkFu8GcCM1XweI/dbbpytzCa4HMkyDhwPl4CyIIbGfBlZ8dMkhQiYqzl+jmtkTOVvhH
        crobNV3qCsOnKHPjF7sKZW5kc3RyZWFtCmVuZG9iagoKeHJlZgowIDkKMDAwMDAwMDAwMCA2NTUzNSBmIAowMDAwMDAw
        MDE2IDAwMDAwIG4gCjAwMDAwMDAwNjIgMDAwMDAgbiAKMDAwMDAwMDEyMCAwMDAwMCBuIAowMDAwMDAwMTYxIDAwMDAw
        IG4gCjAwMDAwMDAyNjggMDAwMDAgbiAKMDAwMDAwMDM1NyAwMDAwMCBuIAowMDAwMDAwNTIxIDAwMDAwIG4gCjAwMDAw
        MDA2MjggMDAwMDAgbiAKCnRyYWlsZXIKPDwvU2l6ZSA5L1Jvb3QgMSAwIFIvSURbPEMyQURDMjkzQzNBMTFDQzNCRkMz
        QjVDMkIwQzNBOUMzPihcMjAyXDAyNF9gQXwweFwwMzFwXDMyMVwxNzcyTHJ5KV0vRW5jcnlwdDw8L0ZpbHRlci9TdGFu
        ZGFyZC9SIDQvViA0L0xlbmd0aCAxMjgvUCAtNC9FbmNyeXB0TWV0YWRhdGEgdHJ1ZS9TdG1GL1N0ZENGL1N0ckYvU3Rk
        Q0YvQ0Y8PC9TdGRDRjw8L0F1dGhFdmVudC9Eb2NPcGVuL0NGTS9BRVNWMi9MZW5ndGggMTY+Pj4+L088NDhGMjE5N0Ey
        RUExRkVDODMxOUI1ODZBNkQ2QjIxQzA4RTY4NjVENzcxMEJDMDdBNDhBQkRBMzFFRjgxRUNBQz4vVTw2REIwN0YwNzU2
        MTRENzk0NDhGRUY4NDgyMDQ1NzgwMDI4QkY0RTVFNEU3NThBNDE2NDAwNEU1NkZGRkEwMTA4Pj4+Pj4Kc3RhcnR4cmVm
        Cjc5MgolJUVPRgo=
        """, options: .ignoreUnknownCharacters))
        let document = try Documents.extractionPDF(bytes)
        recordNativePDFPermissions(document, label: "copy and assembly allowed")
        XCTAssertTrue(document.isEncrypted)
        XCTAssertTrue(document.allowsCopying)
        let choice = try Documents.pdfForPlacement(named: "Assembly allowed.pdf", data: bytes)
        XCTAssertEqual(choice.pdfPageInsertion, .keepEncryptedOriginal)
        XCTAssertFalse(choice.allowsPDFPageInsertion)
        XCTAssertEqual(choice.block.data, bytes)
        XCTAssertEqual(document.pageCount, 2)
        for index in 0..<document.pageCount {
            XCTAssertTrue(document.page(at: index)?.string?.contains("Page \(index + 1)") == true)
        }
        XCTAssertNotNil(Documents.preview(choice.block, maxSize: CGSize(width: 100, height: 150)))
        XCTAssertThrowsError(try NotePages.splitPDF(choice.block)) { error in
            XCTAssertEqual(error as? DocumentError, .pdfPageInsertion)
        }

        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [
            kCGPDFContextUserPassword as String: "synthetic-open-password",
            kCGPDFContextOwnerPassword as String: "synthetic-owner-password"
        ]
        let bounds = CGRect(x: 0, y: 0, width: 100, height: 150)
        let locked = UIGraphicsPDFRenderer(bounds: bounds, format: format).pdfData {
            $0.beginPage()
            $0.beginPage()
        }
        let lockedDocument = try XCTUnwrap(PDFDocument(data: locked))
        recordNativePDFPermissions(lockedDocument, label: "locked")
        XCTAssertTrue(lockedDocument.isLocked)
        XCTAssertThrowsError(try Documents.pdfForPlacement(named: "Locked.pdf", data: locked)) { error in
            XCTAssertEqual(error as? DocumentError, .pdf)
        }
    }

    private func recordNativePDFPermissions(_ document: PDFDocument, label: String) {
        let quartz = document.documentRef
        let permissionBits = quartz.map { String($0.accessPermissions.rawValue) } ?? "unavailable"
        print("PDF permission fixture [\(label)] encrypted=\(document.isEncrypted), locked=\(document.isLocked), "
              + "grant=\(document.permissionsStatus.rawValue), toolkitCopy=\(document.allowsCopying), "
              + "toolkitAssembly=\(document.allowsDocumentAssembly), coreBits=\(permissionBits)")
    }

    @MainActor
    func testMixedPDFWithEmbeddedFooterStillNeedsRecognition() throws {
        let bounds = CGRect(x: 0, y: 0, width: 280, height: 400)
        let text: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 14)]
        let scanned = UIGraphicsImageRenderer(size: CGSize(width: 200, height: 80)).image { _ in
            ("embedded raster text" as NSString).draw(at: CGPoint(x: 8, y: 30), withAttributes: text)
        }
        let bytes = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            context.beginPage()
            scanned.draw(at: CGPoint(x: 30, y: 100))
            ("Page 1" as NSString).draw(at: CGPoint(x: 30, y: 370), withAttributes: text)
            context.beginPage()
            for y in stride(from: 24, through: 340, by: 21) {
                ("These are embedded document words" as NSString).draw(at: CGPoint(x: 20, y: y), withAttributes: text)
            }
            context.beginPage()
            scanned.draw(at: CGPoint(x: 30, y: 100))
        }
        let pdf = try Documents.extractionPDF(bytes)
        let mixed = try XCTUnwrap(pdf.page(at: 0))
        XCTAssertTrue(mixed.string?.contains("Page 1") == true)
        XCTAssertFalse(mixed.string?.contains("embedded raster text") == true)
        XCTAssertTrue(Documents.needsPDFPageOCR(mixed))
        XCTAssertFalse(Documents.needsPDFPageOCR(try XCTUnwrap(pdf.page(at: 1))))
        XCTAssertTrue(Documents.needsPDFPageOCR(try XCTUnwrap(pdf.page(at: 2))))
    }

    @MainActor
    func testMixedPDFOverlaysCheckBothAnchorsOnlyWhenTheirRulesDiffer() throws {
        let rect = CGRect(x: 0, y: 0, width: 200, height: 160)
        let data = UIGraphicsPDFRenderer(bounds: rect).pdfData { $0.beginPage() }
        let path = PKStrokePath(controlPoints: (0..<11).map { i in
            PKStrokePoint(location: CGPoint(x: 20 + CGFloat(i) * 14, y: 64), timeOffset: Double(i) / 60,
                          size: CGSize(width: 4, height: 4), opacity: 1, force: 1, azimuth: 0, altitude: 1)
        }, creationDate: Date())
        let stroke = PKStroke(ink: PKInk(.pen, color: .blue), path: path)
        let drawing = PKDrawing(strokes: [stroke])
        let start = try XCTUnwrap(stroke.path.first).location
        let center = CGPoint(x: stroke.renderBounds.midX, y: stroke.renderBounds.midY)
        XCTAssertGreaterThan(abs(start.x - center.x), 30)
        for lowerUsesStart in [false, true] {
            var lower = BoardBlock(kind: .pdf, frame: rect, data: data, mode: "single",
                                   pdfSizes: lowerUsesStart ? [rect.size] : nil)
            let alternate = lowerUsesStart ? center : start
            let cover = CGRect(x: alternate.x - 8, y: alternate.y - 8, width: 16, height: 16)
            let upper = BoardBlock(kind: .pdf, frame: cover, data: data, mode: "single",
                                   pdfSizes: lowerUsesStart ? nil : [cover.size])
            var miss = upper
            miss.frame = cover.offsetBy(dx: 500, dy: 0)
            XCTAssertEqual(Documents.focusInk(lower, in: drawing, above: [miss]), IndexSet(integer: 0))
            var remaining = drawing
            XCTAssertTrue(Documents.focusInk(lower, in: remaining, above: [miss, upper]).isEmpty)
            XCTAssertFalse(try Documents.collectPageInk(&lower, drawing: &remaining, above: [miss, upper]))
            XCTAssertEqual(remaining.strokes.map(\.renderBounds), [stroke.renderBounds])
            XCTAssertEqual(try Documents.annotatedPDF(lower, drawing: drawing, above: [miss, upper]), data)
        }
    }

    @MainActor
    func testOverlappingPDFCannotExportOrCollectAnotherDocumentsInk() throws {
        let bounds = CGRect(x: 0, y: 0, width: 200, height: 300)
        let data = UIGraphicsPDFRenderer(bounds: bounds).pdfData { context in
            context.beginPage()
            ("Searchable" as NSString).draw(at: CGPoint(x: 20, y: 20),
                                           withAttributes: [.font: UIFont.systemFont(ofSize: 16)])
        }
        var lower = BoardBlock(kind: .pdf, frame: bounds, data: data, mode: "single", pdfSizes: [bounds.size])
        let upper = BoardBlock(kind: .pdf, frame: bounds.offsetBy(dx: 60, dy: 0), data: data,
                               mode: "single", pdfSizes: [bounds.size])
        let points = (0..<8).map { i in
            PKStrokePoint(location: CGPoint(x: 100 + CGFloat(i) * 2, y: 90), timeOffset: Double(i) / 60,
                          size: CGSize(width: 4, height: 4), opacity: 1, force: 1, azimuth: 0, altitude: 1)
        }
        let stroke = PKStroke(ink: PKInk(.pen, color: .blue), path: PKStrokePath(controlPoints: points, creationDate: Date()))
        var world = PKDrawing(strokes: [stroke])
        let anchor = try XCTUnwrap(Documents.questionPDFAnchor(world, in: [lower, upper]))
        XCTAssertEqual(anchor.block, upper.id)
        XCTAssertEqual(anchor.page, 0)
        let mapped = try XCTUnwrap(Documents.annotationBounds(anchor.bounds, page: anchor.page, in: upper))
        XCTAssertEqual(mapped.midX, world.bounds.midX, accuracy: 1)
        XCTAssertEqual(mapped.midY, world.bounds.midY, accuracy: 1)
        let above = Documents.blocksAbove(lower.id, in: [lower, upper])
        XCTAssertTrue(Documents.focusInk(lower, in: world, above: above).isEmpty)
        XCTAssertFalse(try Documents.collectPageInk(&lower, drawing: &world, above: above))
        XCTAssertEqual(world.strokes.map(\.renderBounds), [stroke.renderBounds])
        XCTAssertEqual(try Documents.annotatedPDF(lower, drawing: world, above: above), data)
        let exported = try Documents.document(Documents.annotatedPDF(upper, drawing: world))
        XCTAssertEqual(exported.page(at: 0)?.annotations.count, 1)
        XCTAssertTrue(exported.string?.contains("Searchable") == true)
    }
}

extension DocsTests {
    func testMarkupDraftIsWorkspaceDocumentPageAndRevisionScoped() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = DocumentMarkupDrafts(directory: directory)
        let bytes = Data([1, 2, 3])
        let key = DocumentMarkupDrafts.key(scope: "first", document: "doc", page: 2, source: bytes)
        let another = DocumentMarkupDrafts.key(scope: "second", document: "doc", page: 2, source: bytes)
        let otherPage = DocumentMarkupDrafts.key(scope: "first", document: "doc", page: 3, source: bytes)
        let replaced = DocumentMarkupDrafts.key(scope: "first", document: "doc", page: 2, source: Data([1, 2]))
        let revision = DocumentMarkupDrafts.digest(nil)
        let different = DocumentMarkupDrafts.digest(bytes)
        let draft = DocumentMarkupDrafts.Payload(base: revision, ink: bytes)
        try await store.write(draft, key: key)
        let reopened = DocumentMarkupDrafts(directory: directory)
        let restored = try await reopened.read(key, base: revision)
        XCTAssertEqual(restored, draft)
        for differentKey in [another, otherPage, replaced] {
            let unrelated = try await reopened.read(differentKey, base: revision)
            XCTAssertNil(unrelated)
        }
        let stale = try await reopened.read(key, base: different)
        XCTAssertNil(stale)
        // Erasing all ink still has a draft; it is not the same as no draft.
        let empty = DocumentMarkupDrafts.Payload(base: revision, ink: nil)
        try await reopened.write(empty, key: key)
        let erased = try await reopened.read(key, base: revision)
        XCTAssertEqual(erased, empty)
        try await reopened.remove(key, base: revision)
        let discarded = try await reopened.read(key, base: revision)
        XCTAssertNil(discarded)

        let consumed = DocumentMarkupDrafts.Payload(base: revision, ink: bytes, commitID: UUID())
        let replacement = DocumentMarkupDrafts.Payload(base: revision, ink: bytes, commitID: UUID())
        try await reopened.write(replacement, key: key)
        try await reopened.remove(key, matching: consumed)
        let preserved = try await reopened.read(key, base: revision)
        XCTAssertEqual(preserved, replacement, "A successful older write must not remove another draft, even with identical ink")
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

    @MainActor
    func testRestoredTutorFormulasWithFontAlreadyRegistered() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("chat.plist")
        let answer = #"A $x_1^2$ and $$\frac{a}{b}$$"#
        let turn = TutorTurn(question: "Q", answer: answer, sources: [], output: nil)
        try TutorArchive.store([TutorThread(turns: [turn])], url: url)

        // Registration can also fail if another component already loaded this
        // font. Never unregister a font the test did not register itself.
        let file = try XCTUnwrap(TutorTextRenderer.mathFontURL(in: .main))
        let provider = try XCTUnwrap(CGDataProvider(filename: file.path))
        let font = try XCTUnwrap(CGFont(provider))
        let registered = CTFontManagerRegisterGraphicsFont(font, nil)
        defer { if registered { CTFontManagerUnregisterGraphicsFont(font, nil) } }
        for _ in 0..<2 {
            TutorTextRenderer.clearFormulaImages()
            let saved = try XCTUnwrap(TutorArchive.load(url).first?.turns.first?.answer)
            XCTAssertEqual(saved, answer)
            let value = TutorTextRenderer(source: saved, size: 17, color: .black).attributedText()
            var count = 0
            value.enumerateAttribute(.attachment, in: NSRange(location: 0, length: value.length)) { item, _, _ in
                if let attachment = item as? NSTextAttachment {
                    XCTAssertNotNil(attachment.image)
                    count += 1
                }
            }
            XCTAssertEqual(count, 2)
        }
    }

    func testUnavailableTutorMathPreservesLiteralSource() throws {
        let raw = #"\[\rule{2pt}{3pt} + x_1 + y_2\]"#
        let value = TutorTextRenderer(source: raw, size: 17, color: .black).attributedText()
        XCTAssertEqual(value.string, raw)
        // Xcode embeds SwiftMath resources in the .xctest bundle too.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".bundle")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let info = ["CFBundleIdentifier": "bar.miles.tests.empty", "CFBundlePackageType": "BNDL"]
        try PropertyListEncoder().encode(info).write(to: folder.appendingPathComponent("Info.plist"))
        let empty = try XCTUnwrap(Bundle(url: folder))
        XCTAssertNil(TutorTextRenderer.mathFontURL(in: empty))
    }
}

extension DocsTests {
    @MainActor
    func testDroppedHandoutOwnsBytesAndIgnoresProviderExtension() throws {
        let source = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".mwpk")
        defer { try? FileManager.default.removeItem(at: source) }
        let pdf = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 60, height: 90))
            .pdfData { $0.beginPage() }
        try pdf.write(to: source, options: .withoutOverwriting)
        let received = try DroppedAttachment.receive(source, as: .pdf)
        XCTAssertThrowsError(try DroppedAttachment.receive(source, as: .image))
        try FileManager.default.removeItem(at: source)
        let block = received.block(named: "../Lesson.mwpk")
        XCTAssertEqual(block.kind, .pdf)
        XCTAssertEqual(block.title, "Lesson.pdf")
        XCTAssertEqual(block.data, pdf)
        XCTAssertEqual(block.pdfSizes?.count, 1)
    }

    @MainActor
    func testInspectedImageSourceMatchesFreshFirstFrameThumbnail() throws {
        // A 3×2 TIFF rotated by its orientation tag, and a transparent two-frame GIF.
        let fixtures = [
            "SUkqAAgAAAALAAABBAABAAAAAwAAAAEBBAABAAAAAgAAAAIBAwADAAAAkgAAAAMBAwABAAAAAQAAAAYBAwABAAAAAgAAABEBBAABAAAAmAAAABIBAwABAAAABgAAABUBAwABAAAAAwAAABYBBAABAAAAAgAAABcBBAABAAAAEgAAABwBAwABAAAAAQAAAAAAAAAIAAgACAD/AAAA/wAAAP/IAQAFCg8CAwQ=",
            "R0lGODlhAwACAIEAAP8AAAD/AAAAAAAAACH5BAkUAAIALAAAAAADAAIAAAgIAAEEEDAQQEAAIfkECRQAAgAsAAAAAAMAAgCB/wAAAP8AAAAAAAAACAgAAwgAMDBAQAA7"
        ]
        for fixture in fixtures {
            let data = try XCTUnwrap(Data(base64Encoded: fixture))
            let source = try XCTUnwrap(Documents.imageSource(for: data))
            XCTAssertNotNil(CGImageSourceGetType(source))
            let metadataOptions = [kCGImageSourceShouldCache: false] as CFDictionary
            XCTAssertNotNil(CGImageSourceCopyPropertiesAtIndex(source, 0, metadataOptions))
            // The old import used a fresh source after inspecting the type/properties.
            let independent = try XCTUnwrap(CGImageSourceCreateWithData(
                data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary))
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 1800,
                kCGImageSourceShouldCacheImmediately: true
            ]
            let expected = try XCTUnwrap(CGImageSourceCreateThumbnailAtIndex(independent, 0, options as CFDictionary))
            let actual = try XCTUnwrap(Documents.thumbnail(from: source, maxPixel: 1800))
            XCTAssertEqual(try XCTUnwrap(actual.pngData()), try XCTUnwrap(UIImage(cgImage: expected).pngData()))

            let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: url) }
            try data.write(to: url, options: .withoutOverwriting)
            let imported = try DroppedAttachment.receive(url, as: .image)
            XCTAssertEqual(imported.data, data)
            guard case let .image(size, _) = imported.contents else { return XCTFail("Expected image attachment") }
            XCTAssertEqual(size, UIImage(cgImage: expected).size)
        }
    }

    func testDroppedAttachmentRejectsLinksArchivesAndLargeFiles() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "not-a-pdf.pdf")
        try Data([0x50, 0x4b, 3, 4]).write(to: file)
        let link = root.appending(path: "alias")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        XCTAssertThrowsError(try DroppedAttachment.receive(link, as: .pdf))
        XCTAssertThrowsError(try DroppedAttachment.receive(file, as: .pdf))
        XCTAssertThrowsError(try DroppedAttachment.receive(root, as: .image))
        let writer = try FileHandle(forWritingTo: file)
        try writer.truncate(atOffset: UInt64(Documents.maxBytes) + 1)
        try writer.close()
        XCTAssertThrowsError(try DroppedAttachment.receive(file, as: .image)) { error in
            XCTAssertEqual(error as? DocumentError, .large)
        }
    }
}

#if DEBUG
extension DocsTests {
    /// A one-time rejection for this test notebook only; production is never
    /// given a fault toggle, and the owner's notes are not used.
    private final class ReaderCheckpointRejection: @unchecked Sendable {
        private let lock = NSLock()
        private var reject = false

        func arm() { lock.withLock { reject = true } }

        func check(_ point: BoardStore.WritePoint) throws {
            guard case .checkpoint = point else { return }
            let first = lock.withLock {
                let first = reject
                reject = false
                return first
            }
            if first { throw CocoaError(.fileWriteOutOfSpace) }
        }
    }

    @MainActor
    func testReaderMarkupKeepsDraftUntilExactNotebookCheckpointAndExportsThatPage() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "Reader.mwpk")
        var store = BoardStore(url: url, bookID: UUID())
        let rect = CGRect(x: 0, y: 0, width: 260, height: 330)
        let original = UIGraphicsPDFRenderer(bounds: rect).pdfData { context in
            for title in ["PAGE ONE", "PAGE TWO"] {
                context.beginPage()
                (title as NSString).draw(at: CGPoint(x: 15, y: 30), withAttributes: [.font: UIFont.systemFont(ofSize: 18)])
            }
        }
        let file = BoardBlock(kind: .pdf, title: "Handout.pdf", frame: rect.offsetBy(dx: 3900, dy: 3900),
                              data: original, pdfSizes: [rect.size, rect.size])
        func mark(_ color: UIColor, at point: CGPoint, width: CGFloat) -> PKStroke {
            let points = (0..<4).map {
                PKStrokePoint(location: CGPoint(x: point.x + CGFloat($0) * width / 3, y: point.y),
                              timeOffset: Double($0) / 60, size: CGSize(width: 4, height: 4),
                              opacity: 1, force: 1, azimuth: 0, altitude: 1)
            }
            return PKStroke(ink: PKInk(.pen, color: color),
                            path: PKStrokePath(controlPoints: points, creationDate: Date(timeIntervalSince1970: Double(point.y))))
        }

        var secondPage = file
        secondPage.page = 1
        let firstRect = try XCTUnwrap(PDFPageStrip.currentPlacement(in: file)).page
        let secondRect = try XCTUnwrap(PDFPageStrip.currentPlacement(in: secondPage)).page
        let oldFirst = mark(.blue, at: CGPoint(x: firstRect.minX + 40, y: firstRect.minY + 70), width: 25)
        let oldSecond = mark(.green, at: CGPoint(x: secondRect.minX + 40, y: secondRect.minY + 70), width: 55)
        var initial = Board(drawing: PKDrawing(strokes: [oldFirst, oldSecond]))
        initial.blocks = [file]
        try store.save(initial, sharePDF: false)
        let before = try store.journalFiles()
        let stop = ReaderCheckpointRejection()
        store.beforeWrite = { point in try stop.check(point) }
        let canvas = CanvasController(store: store)
        canvas.view.frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        canvas.view.layoutIfNeeded()
        if !canvas.ready { canvas.restore() }
        let live = try XCTUnwrap(canvas.blocks.first)
        let originalUndo = canvas.canUndo
        let revision = canvas.savedContentRevision
        var displayed = try canvas.beginReading(live)
        displayed.page = 1
        let target = displayed

        let ink = PKDrawing(strokes: [mark(.red, at: CGPoint(x: 116, y: 205), width: 32)]).dataRepresentation()
        let unchangedOutput = try Documents.document(Documents.annotatedPDF(displayed, drawing: PKDrawing()))
        func markBounds(_ document: PDFDocument, page: Int) throws -> CGRect {
            let leaf = try XCTUnwrap(document.page(at: page))
            XCTAssertFalse(leaf.annotations.isEmpty)
            return leaf.annotations.reduce(CGRect.null) { $0.union($1.bounds) }
        }
        func sameBounds(_ actual: CGRect, _ expected: CGRect, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertEqual(actual.minX, expected.minX, accuracy: 1, file: file, line: line)
            XCTAssertEqual(actual.minY, expected.minY, accuracy: 1, file: file, line: line)
            XCTAssertEqual(actual.width, expected.width, accuracy: 1, file: file, line: line)
            XCTAssertEqual(actual.height, expected.height, accuracy: 1, file: file, line: line)
        }
        let unchangedFirst = try markBounds(unchangedOutput, page: 0)
        let oldSecondBounds = try markBounds(unchangedOutput, page: 1)
        let draftFolder = folder.appending(path: "Drafts", directoryHint: .isDirectory)
        let drafts = DocumentMarkupDrafts(directory: draftFolder)
        let base = DocumentMarkupDrafts.digest(target.markupInk?[1])
        let key = DocumentMarkupDrafts.key(scope: "synthetic-notebook", document: file.id, page: 1, source: original)

        do {
            try await ReaderMarkupSave.perform(ink, key: key, base: base, drafts: drafts) {
                stop.arm()
                displayed = try ReaderMarkupSave.confirm(ink, target: target, displayed: displayed, commit: canvas.commitReaderMarkup)
            }
            XCTFail("A rejected notebook checkpoint must not confirm the reader's new version")
        } catch ReaderMarkupSave.Failure.notebook(let error) {
            guard case .some(.write(.space)) = error as? ReaderMarkupCommitError else { throw error }
            // The draft must already be durable when this exact checkpoint fails.
        } catch { throw error }

        let recovered = try await DocumentMarkupDrafts(directory: draftFolder).read(key, base: base)
        XCTAssertEqual(recovered?.ink, ink)
        XCTAssertEqual(try store.journalFiles(), before)
        XCTAssertEqual(canvas.savedContentRevision, revision)
        XCTAssertEqual(canvas.blocks, [live])
        XCTAssertEqual(canvas.canUndo, originalUndo)
        XCTAssertEqual(displayed, target)
        let stillOld = try Documents.document(Documents.annotatedPDF(displayed, drawing: PKDrawing()))
        sameBounds(try markBounds(stillOld, page: 0), unchangedFirst)
        sameBounds(try markBounds(stillOld, page: 1), oldSecondBounds)

        var otherPage = displayed
        otherPage.page = 0
        XCTAssertThrowsError(try ReaderMarkupSave.confirm(ink, target: target, displayed: otherPage,
                                                          commit: canvas.commitReaderMarkup))
        XCTAssertEqual(try store.journalFiles(), before)

        try await ReaderMarkupSave.perform(ink, key: key, base: base, drafts: drafts) {
            displayed = try ReaderMarkupSave.confirm(ink, target: target, displayed: displayed, commit: canvas.commitReaderMarkup)
        }
        let after = try store.journalFiles()
        XCTAssertNotEqual(after, before)
        XCTAssertEqual(canvas.durableChanges.last?.commit.after, after)
        XCTAssertGreaterThan(canvas.savedContentRevision, revision)
        XCTAssertEqual(displayed.markupInk?[1], ink)
        XCTAssertTrue(canvas.canUndo)

        // This reopen needs neither a later reader dismissal nor a page jump.
        let reopened = try BoardStore(url: url, bookID: store.bookID).load()
        let reloaded = try XCTUnwrap(reopened.blocks.first)
        XCTAssertEqual(reloaded.id, file.id)
        XCTAssertEqual(reloaded.page, 1)
        XCTAssertEqual(reloaded.data, original)
        XCTAssertEqual(reopened.center.y, secondRect.midY, accuracy: 1)
        let readerOutput = try Documents.document(Documents.annotatedPDF(displayed, drawing: PKDrawing()))
        let reopenedOutput = try Documents.document(Documents.annotatedPDF(reloaded, drawing: reopened.drawing))
        let newSecondBounds = try markBounds(readerOutput, page: 1)
        XCTAssertNotEqual(oldSecondBounds, newSecondBounds)
        for output in [readerOutput, reopenedOutput] {
            XCTAssertEqual(output.pageCount, 2)
            let first = try XCTUnwrap(output.page(at: 0))
            let second = try XCTUnwrap(output.page(at: 1))
            XCTAssertTrue(first.string?.contains("PAGE ONE") == true)
            XCTAssertTrue(second.string?.contains("PAGE TWO") == true)
            sameBounds(try markBounds(output, page: 0), unchangedFirst)
            sameBounds(try markBounds(output, page: 1), newSecondBounds)
        }

        canvas.finishReading(displayed)
        canvas.undo()
        canvas.save()
        let undone = try store.load()
        let undoneFile = try XCTUnwrap(undone.blocks.first)
        XCTAssertEqual(undoneFile.page, 1)
        let undoneOutput = try Documents.document(Documents.annotatedPDF(undoneFile, drawing: undone.drawing))
        sameBounds(try markBounds(undoneOutput, page: 0), unchangedFirst)
        sameBounds(try markBounds(undoneOutput, page: 1), oldSecondBounds)
        let stale = try await DocumentMarkupDrafts(directory: draftFolder).read(key, base: base)
        XCTAssertNil(stale, "Undo must not revive a draft already consumed by a successful Save")

        let current = try XCTUnwrap(canvas.blocks.first)
        var outdatedReader = try canvas.beginReading(current)
        outdatedReader.notes[1] = "Only in the old reader"
        let newOriginal = UIGraphicsPDFRenderer(bounds: rect).pdfData { context in
            context.beginPage()
            context.beginPage()
        }
        var replacedInSameNotebook = current
        replacedInSameNotebook.data = newOriginal
        canvas.change(current.id, to: replacedInSameNotebook)
        XCTAssertThrowsError(try canvas.commitReaderMarkup(from: outdatedReader, ink: ink))
        canvas.finishReading(outdatedReader)
        canvas.save()
        let final = try XCTUnwrap(store.load().blocks.first)
        XCTAssertEqual(final.id, current.id)
        XCTAssertEqual(final.data, newOriginal, "Closing the obsolete reader must not restore the earlier PDF")
        XCTAssertNil(final.notes[1])
    }
}
#endif

extension DocsTests {
    func testBusyExternalEditableBackupFeedbackRequiresACurrentLocalBackup() throws {
        let backup = URL(fileURLWithPath: "/synthetic/lesson.MWPK")
        let otherFile = URL(fileURLWithPath: "/synthetic/lesson.pdf")
        let remote = try XCTUnwrap(URL(string: "https://files.example.invalid/lesson.mwpk"))
        XCTAssertEqual(ExternalEditableBackupAdmission.evaluate(backup, ownsDestination: true, busy: true), .notifyBusy)
        XCTAssertEqual(ExternalEditableBackupAdmission.evaluate(backup, ownsDestination: false, busy: true), .ignore)
        XCTAssertEqual(ExternalEditableBackupAdmission.evaluate(backup, ownsDestination: false, busy: false), .ignore)
        XCTAssertEqual(ExternalEditableBackupAdmission.evaluate(remote, ownsDestination: true, busy: true), .ignore)
        XCTAssertEqual(ExternalEditableBackupAdmission.evaluate(otherFile, ownsDestination: true, busy: true), .ignore)
        // Only a subsequent external selection after the task ends is admitted.
        XCTAssertEqual(ExternalEditableBackupAdmission.evaluate(backup, ownsDestination: true, busy: false), .accept)
        XCTAssertEqual(ExternalEditableBackupAdmission.evaluate(otherFile, ownsDestination: true, busy: false), .accept)
    }

    func testBusyExternalBackupNoticePreservesAPriorSaveErrorWithoutRepeatingIt() {
        let firstError = "synthetic pending save error"
        let notice = "synthetic busy backup notice"
        XCTAssertEqual(ExternalEditableBackupAdmission.appendingNotice(notice, to: nil), notice)
        let combined = ExternalEditableBackupAdmission.appendingNotice(notice, to: firstError)
        XCTAssertEqual(combined, firstError + "\n\n" + notice)
        XCTAssertEqual(ExternalEditableBackupAdmission.appendingNotice(notice, to: combined), combined)
        XCTAssertEqual(ExternalEditableBackupAdmission.appendingNotice(notice, to: notice), notice)
    }
}

extension DocsTests {
    @MainActor
    func testWholeNotebookPDFPreparationCanCancelAndRetryWithoutChangingTheSource() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: root) }
        let pages = NotePages(sheets: [.init(), .init(), .init()])
        let natural = CGRect(x: 0, y: 0, width: 200, height: 280)

        func attachment(_ label: String, on index: Int) -> BoardBlock {
            let bytes = UIGraphicsPDFRenderer(bounds: natural).pdfData { output in
                output.beginPage()
                (label as NSString).draw(at: CGPoint(x: 10, y: 15), withAttributes: [.font: UIFont.systemFont(ofSize: 16)])
            }
            return BoardBlock(kind: .pdf, frame: natural.offsetBy(dx: 120, dy: pages.frame(index).minY + 100),
                              data: bytes, pdfSizes: [natural.size])
        }

        func redStroke(y: CGFloat) -> PKStroke {
            let points = (0..<7).map { (i: Int) in
                PKStrokePoint(location: CGPoint(x: CGFloat(38 + 12 * i), y: y), timeOffset: Double(i) / 60,
                              size: CGSize(width: 12, height: 12), opacity: 1, force: 1, azimuth: 0, altitude: 1)
            }
            return PKStroke(ink: PKInk(.pen, color: .red), path: PKStrokePath(controlPoints: points, creationDate: Date()))
        }

        let first = attachment("FIRST HANDOUT", on: 0)
        var last = attachment("LAST HANDOUT", on: 2)
        last.pageInk = [0: PKDrawing(strokes: [redStroke(y: 135)]).dataRepresentation()]
        var scene = Board(blocks: [first, last], paper: .plain, pages: pages)
        let original = BoardStore(url: root.appending(path: "original.mwpk"))
        _ = try original.save(scene)
        let before = try Data(contentsOf: original.url)
        let cancelled = UUID()
        var cancelCounts = [Int]()
        do {
            _ = try await NotebookPDFExport.prepareNotebook(scene, pages: pages, job: cancelled, title: "Synthetic notes",
                                                            parent: root, check: {
                if cancelCounts.last == 1 { throw CancellationError() }
            }, completed: { cancelCounts.append($0) })
            XCTFail("A cancelled preparation must not return a PDF.")
        } catch is CancellationError {
            XCTAssertEqual(cancelCounts, [1])
        }
        XCTAssertFalse(manager.fileExists(atPath: root.appending(path: cancelled.uuidString).path))
        XCTAssertEqual(try Data(contentsOf: original.url), before)

        // Retry after a genuine drawing change, using a different job and the
        // existing PDF backend as the geometry/text/ink reference.
        scene.drawing = PKDrawing(strokes: [redStroke(y: 580)])
        var counts = [Int]()
        let output = try await NotebookPDFExport.prepareNotebook(scene, pages: pages, job: UUID(), title: "Synthetic notes",
                                                                  parent: root, check: {}, completed: { counts.append($0) })
        XCTAssertEqual(counts, [1, 2, 3])
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: output.directory.path), [output.url.lastPathComponent])
        let actual = try XCTUnwrap(PDFDocument(url: output.url))
        let previous = try XCTUnwrap(PDFDocument(data: NoteRenderer(scene, pages: pages).pdf()))
        XCTAssertEqual(actual.pageCount, 3)
        XCTAssertEqual(previous.pageCount, 3)

        func redPixels(_ page: PDFPage) throws -> (count: Int, center: CGPoint) {
            let width = 192, height = 272
            let image = try XCTUnwrap(page.thumbnail(of: CGSize(width: width, height: height), for: .mediaBox).cgImage)
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            try bytes.withUnsafeMutableBytes { buffer in
                let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: width, height: height,
                                                       bitsPerComponent: 8, bytesPerRow: width * 4,
                                                       space: CGColorSpaceCreateDeviceRGB(),
                                                       bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                                                                   CGBitmapInfo.byteOrder32Big.rawValue))
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
            let offsets = stride(from: 0, to: bytes.count, by: 4).filter {
                bytes[$0] > 180 && bytes[$0 + 1] < 75 && bytes[$0 + 2] < 75
            }.map { $0 / 4 }
            guard !offsets.isEmpty else { return (0, .zero) }
            let columns = offsets.reduce(0) { $0 + $1 % width }
            let rows = offsets.reduce(0) { $0 + $1 / width }
            return (offsets.count, CGPoint(x: CGFloat(columns) / CGFloat(offsets.count),
                                           y: CGFloat(rows) / CGFloat(offsets.count)))
        }

        for index in 0..<3 {
            let current = try XCTUnwrap(actual.page(at: index))
            let baseline = try XCTUnwrap(previous.page(at: index))
            let box = current.bounds(for: .mediaBox), oldBox = baseline.bounds(for: .mediaBox)
            XCTAssertEqual(box.origin, oldBox.origin)
            XCTAssertEqual(box.width, oldBox.width, accuracy: 0.01)
            XCTAssertEqual(box.height, oldBox.height, accuracy: 0.01)
            XCTAssertEqual(current.string, baseline.string)
            let ink = try redPixels(current), referenceInk = try redPixels(baseline)
            if index == 1 { XCTAssertEqual(ink.count, 0) }
            else {
                XCTAssertGreaterThan(ink.count, 5)
                XCTAssertEqual(ink.center.x, referenceInk.center.x, accuracy: 2)
                XCTAssertEqual(ink.center.y, referenceInk.center.y, accuracy: 2)
            }
            XCTAssertEqual(Double(ink.count), Double(referenceInk.count),
                           accuracy: max(3, Double(referenceInk.count) * 0.12))
        }
        XCTAssertTrue(actual.page(at: 0)?.string?.contains("FIRST HANDOUT") == true)
        XCTAssertTrue(actual.page(at: 2)?.string?.contains("LAST HANDOUT") == true)
        XCTAssertEqual(try Data(contentsOf: original.url), before)
    }
}

extension DocsTests {
    func testDeskShareDismissalIsSessionScopedAndOnlyRemovesItsOwnedTemporaryDirectory() throws {
        let fm = FileManager.default
        let workspace = fm.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try fm.createDirectory(at: workspace, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: workspace) }
        let allowed = workspace.appending(path: "outgoing", directoryHint: .isDirectory)
        let elsewhere = workspace.appending(path: "elsewhere", directoryHint: .isDirectory)
        try fm.createDirectory(at: allowed, withIntermediateDirectories: false)
        try fm.createDirectory(at: elsewhere, withIntermediateDirectories: false)
        let sample = Data("synthetic file".utf8)
        func file(in parent: URL, name: String) throws -> (URL, URL) {
            let dir = parent.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            try fm.createDirectory(at: dir, withIntermediateDirectories: false)
            let url = dir.appending(path: name)
            try sample.write(to: url)
            return (dir, url)
        }

        // Completion clears the old Excel state even when its directory is
        // outside the explicit app-owned root, without deleting that folder.
        let (foreignDirectory, workbook) = try file(in: elsewhere, name: "sample.xlsx")
        let excel = DeskShareSession(url: workbook, ownedDirectory: foreignDirectory)
        var active: DeskShareSession? = excel
        XCTAssertTrue(DeskShareSession.finish(excel, active: &active, nativeCompleted: true, temporaryRoot: allowed))
        XCTAssertNil(active)
        XCTAssertEqual(try Data(contentsOf: workbook), sample)

        let (pendingDirectory, pendingURL) = try file(in: allowed, name: "pending.pdf")
        let pending = DeskShareSession(url: pendingURL, ownedDirectory: pendingDirectory)
        active = pending
        XCTAssertTrue(DeskShareSession.finish(pending, active: &active, nativeCompleted: false, temporaryRoot: allowed))
        XCTAssertNil(active)
        XCTAssertEqual(try Data(contentsOf: pendingURL), sample, "SwiftUI removal does not establish that an OS activity is done.")

        let (pdfDirectory, pdfURL) = try file(in: allowed, name: "same-title.pdf")
        let pdf = DeskShareSession(url: pdfURL, ownedDirectory: pdfDirectory)
        active = pdf
        XCTAssertFalse(DeskShareSession.finish(excel, active: &active, nativeCompleted: true, temporaryRoot: allowed))
        XCTAssertEqual(active?.id, pdf.id)
        XCTAssertEqual(try Data(contentsOf: pdfURL), sample)
        XCTAssertFalse(DeskShareSession.finish(pending, active: &active, nativeCompleted: true, temporaryRoot: allowed))
        XCTAssertFalse(fm.fileExists(atPath: pendingDirectory.path))
        XCTAssertEqual(active?.id, pdf.id)
        XCTAssertEqual(try Data(contentsOf: pdfURL), sample)
        // An old token cannot clear or unlink a newer session, even if it
        // carries the same path. Real producers reserve distinct UUID folders.
        let oldAtSamePath = DeskShareSession(url: pdfURL, ownedDirectory: pdfDirectory)
        XCTAssertFalse(DeskShareSession.finish(oldAtSamePath, active: &active, nativeCompleted: true, temporaryRoot: allowed))
        XCTAssertFalse(DeskShareSession.finish(oldAtSamePath, active: &active, nativeCompleted: false, temporaryRoot: allowed))
        XCTAssertEqual(active?.id, pdf.id)
        XCTAssertEqual(try Data(contentsOf: pdfURL), sample)
        XCTAssertTrue(DeskShareSession.finish(pdf, active: &active, nativeCompleted: true, temporaryRoot: allowed))
        XCTAssertNil(active)
        XCTAssertFalse(fm.fileExists(atPath: pdfDirectory.path))

        let (nextPDFDirectory, nextPDF) = try file(in: allowed, name: "same-title.pdf")
        let next = DeskShareSession(url: nextPDF, ownedDirectory: nextPDFDirectory)
        active = next
        XCTAssertFalse(DeskShareSession.finish(pdf, active: &active, nativeCompleted: true, temporaryRoot: allowed))
        XCTAssertEqual(active?.id, next.id)
        XCTAssertEqual(try Data(contentsOf: nextPDF), sample)
        XCTAssertTrue(DeskShareSession.finish(next, active: &active, nativeCompleted: true, temporaryRoot: allowed))
        XCTAssertFalse(fm.fileExists(atPath: nextPDFDirectory.path))

        // No matching file parent, even though both directories sit directly
        // under the allowed root. Neither unrelated sibling can be removed.
        let (backupDirectory, backup) = try file(in: allowed, name: "backup.mwpk")
        let (untouchedDirectory, untouched) = try file(in: allowed, name: "untouched.mwpk")
        let mismatched = DeskShareSession(url: backup, ownedDirectory: untouchedDirectory)
        active = mismatched
        XCTAssertTrue(DeskShareSession.finish(mismatched, active: &active, nativeCompleted: true, temporaryRoot: allowed))
        XCTAssertNil(active)
        XCTAssertEqual(try Data(contentsOf: backup), sample)
        XCTAssertEqual(try Data(contentsOf: untouched), sample)
        let ownedBackup = DeskShareSession(url: backup, ownedDirectory: backupDirectory)
        active = ownedBackup
        XCTAssertTrue(DeskShareSession.finish(ownedBackup, active: &active, nativeCompleted: true, temporaryRoot: allowed))
        XCTAssertNil(active)
        XCTAssertFalse(fm.fileExists(atPath: backupDirectory.path))
        XCTAssertEqual(try Data(contentsOf: untouched), sample)
    }
}

extension DocsTests {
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

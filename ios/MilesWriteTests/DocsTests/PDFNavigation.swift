import PDFKit
import PencilKit
import XCTest
import UniformTypeIdentifiers
@testable import MilesWrite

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

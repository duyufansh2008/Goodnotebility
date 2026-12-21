import PDFKit
import PencilKit
import UIKit
import XCTest
@testable import MilesWrite

extension PencilTests {
    @MainActor
    private func write(_ c: CanvasController, at point: CGPoint, delayNotification: Bool = false) throws {
        let pen = try XCTUnwrap(c.canvas.tool as? PKInkingTool)
        c.canvasViewDidBeginUsingTool(c.canvas)
        let local = CGPoint(x: point.x + c.inkOrigin.x, y: point.y + c.inkOrigin.y)
        var next = c.canvas.drawing
        next.strokes.append(mark(local, PKInk(pen.inkType, color: pen.color)))
        if delayNotification { c.canvasViewDidEndUsingTool(c.canvas) }
        c.canvas.drawing = next
        if !delayNotification {
            c.canvasViewDrawingDidChange(c.canvas)
            c.canvasViewDidEndUsingTool(c.canvas)
        }
    }

    @MainActor
    func testSaveDetectsSameCountEditBeforeDrawingChangeCallback() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let c = makeBoard(url)
        c.replaceInk(PKDrawing(strokes: [mark(CGPoint(x: 32, y: 68), PKInk(.pen, color: .black))]))
        c.save()
        c.canvasViewDidBeginUsingTool(c.canvas)
        XCTAssertFalse(c.mayReload)
        var moved = c.canvas.drawing
        let t = CGAffineTransform(translationX: 256, y: -150)
        let transform = moved.strokes[0].transform.concatenating(t)
        moved.strokes[0].transform = transform
        c.canvas.drawing = moved
        c.canvasViewDidEndUsingTool(c.canvas)
        c.save()
        let disk = try BoardStore(url: url).load()
        XCTAssertEqual(disk.drawing.strokes.count, 1)
        XCTAssertEqual(disk.drawing.bounds.midX, 290.5, accuracy: 4)
        XCTAssertEqual(disk.drawing.bounds.midY, -82, accuracy: 4)
    }

    @MainActor
    func testOriginIncludesDistantInkAndObjectsWhenOpeningAtHome() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let point = CGPoint(x: -90_000, y: 120)
        let stroke = mark(point, PKInk(.pen, color: .black))
        var note = BoardBlock(kind: .text, frame: CGRect(x: 0, y: -85_000, width: 240, height: 120))
        note.text = "North"
        let board = Board(drawing: PKDrawing(strokes: [stroke]), zoom: 0.125, blocks: [note])
        try BoardStore(url: url).save(board)
        let c = makeBoard(url)
        XCTAssertTrue(c.ready)
        XCTAssertGreaterThan(c.canvas.drawing.bounds.minX, 0)
        XCTAssertGreaterThan(c.inkOrigin.y + note.canvasBounds.minY, 0)
        for target in [point, note.frame.origin, board.center] {
            c.go(to: target, animated: false)
            XCTAssertEqual(c.boardCenter.x, target.x, accuracy: 4)
            XCTAssertEqual(c.boardCenter.y, target.y, accuracy: 4)
        }
        XCTAssertLessThan(c.drawing.bounds.minX, -89_990)
    }

    @MainActor
    func testAllBrushesStayNativeAtMinimumZoomAndAcrossRulerAutosave() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = BoardStore(url: url)
        var board = Board()
        board.zoom = 0.125
        try store.save(board)
        let c = makeBoard(url)
        XCTAssertEqual(c.zoomPercent, 13)
        XCTAssertLessThan(c.visible.minX, 0)
        XCTAssertGreaterThan(c.canvas.bounds.minX, 0)
        XCTAssertGreaterThan(c.canvas.contentSize.width, c.canvas.bounds.maxX)
        let types: [(String, PKInkingTool.InkType)] = [("毛笔", .fountainPen), ("单线", .monoline), ("铅笔", .pencil)]
        for (style, type) in types {
            c.tools.style = style
            XCTAssertEqual((c.canvas.tool as? PKInkingTool)?.inkType, type)
            if #available(iOS 18.0, *) { XCTAssertTrue(c.canvas.isDrawingEnabled) }
            else { XCTAssertTrue(c.canvas.drawingGestureRecognizer.isEnabled) }
        }
        c.save()
        c.canvas.isRulerActive = true
        c.configureTool()
        try write(c, at: CGPoint(x: -512, y: 50))
        XCTAssertFalse(c.mayReload)
        await Task.yield()
        c.canvas.isRulerActive = false
        c.configureTool()
        try write(c, at: CGPoint(x: 20, y: 100), delayNotification: true)
        for _ in 0..<120 {
            if c.status == .saved && !c.inkBusy { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(c.status, .saved)
        let disk = try store.load()
        XCTAssertEqual(disk.drawing.strokes.count, 2)
        XCTAssertLessThan(disk.drawing.bounds.minX, -500)
        XCTAssertGreaterThan(disk.drawing.bounds.maxX, 20)
        c.instrument = .marker
        XCTAssertEqual((c.canvas.tool as? PKInkingTool)?.inkType, .marker)
        try write(c, at: c.boardCenter, delayNotification: true)
        c.save()
        XCTAssertEqual(try store.load().drawing.strokes.count, 3)
        let reopened = makeBoard(url)
        for zoom: CGFloat in [1, 0.25, 0.125, 2, 1] {
            reopened.setZoom(zoom)
            XCTAssertEqual(reopened.canvas.drawing.strokes.count, 3)
            XCTAssertLessThan(reopened.drawing.bounds.minX, -500)
            XCTAssertEqual(reopened.boardCenter.x, board.center.x, accuracy: 4)
        }
    }

    @MainActor
    func testRepeatedShortStrokesAndDarkPaperRoundTrip() async throws {
        let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let c = CanvasController(store: BoardStore(url: path))
        c.view.frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        c.view.layoutIfNeeded()
        if !c.ready { c.restore() }
        c.paper = .dark
        XCTAssertTrue(c.darkPaper)
        XCTAssertTrue(Paper.dots.isDark(in: UITraitCollection(userInterfaceStyle: .dark)))
        XCTAssertFalse(Paper.warm.isDark(in: UITraitCollection(userInterfaceStyle: .dark)))
        XCTAssertEqual(c.cursor.color.inkHex, "#FFFFFF")
        for zoom: CGFloat in [0.22, 0.27] {
            c.setZoom(zoom)
            for i in 0..<12 {
                try write(c, at: c.boardCenter, delayNotification: i.isMultiple(of: 2))
                c.canvasViewDrawingDidChange(c.canvas)
            }
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertEqual(c.drawing.strokes.count, 24)
        c.instrument = .lasso
        XCTAssertEqual(c.canvas.drawing.strokes.first?.ink.color.inkHex, "#FFFFFF")
        let saved = try PKDrawing(data: c.drawing.dataRepresentation())
        XCTAssertEqual(saved.strokes.first?.ink.color.inkHex, "#000000")
        let exported = Paper.displayDrawing(saved, dark: true)
        XCTAssertEqual(exported.strokes.first?.ink.color.inkHex, "#FFFFFF")
        XCTAssertEqual(Paper.displayDrawing(saved, dark: false).strokes.first?.ink.color.inkHex, "#000000")
        c.paper = .plain
        XCTAssertEqual(c.canvas.drawing.strokes.first?.ink.color.inkHex, "#000000")
        let blue = UIColor(inkHex: "#265EBB")
        XCTAssertEqual(Paper.displayInk(blue, dark: true), blue)
        XCTAssertEqual(Paper.displayInk(.white, dark: true), .white)
    }

    @MainActor
    func testAutomaticPaperRecolorsCommittedInkWithoutChangingTheArchive() async throws {
        let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let c = CanvasController(store: BoardStore(url: path))
        c.view.frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        c.view.layoutIfNeeded()
        c.paper = .dots
        let paper = try XCTUnwrap(c.view.subviews.compactMap { $0 as? PaperView }.first)
        @MainActor func switchPaper(_ style: UIUserInterfaceStyle) {
            paper.overrideUserInterfaceStyle = style
            paper.layoutIfNeeded()
            c.synchronizeAppearance()
        }
        switchPaper(.dark)
        XCTAssertTrue(c.darkPaper)
        try write(c, at: c.boardCenter)
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(c.drawing.strokes.first?.ink.color.inkHex, "#000000")
        XCTAssertEqual(c.canvas.drawing.strokes.first?.ink.color.inkHex, "#FFFFFF")
        switchPaper(.light)
        XCTAssertEqual(c.canvas.drawing.strokes.first?.ink.color.inkHex, "#000000")
        c.instrument = .lasso
        for style in [UIUserInterfaceStyle.dark, .light, .dark, .light] {
            switchPaper(style)
            XCTAssertEqual(c.canvas.drawing.strokes.first?.ink.color.inkHex, style == .dark ? "#FFFFFF" : "#000000")
            let saved = try PKDrawing(data: c.drawing.dataRepresentation())
            XCTAssertEqual(saved.strokes.first?.ink.color.inkHex, "#000000")
        }
        c.meter.stop()
    }

    @MainActor
    func testOnlyBlackIsAdaptedAndEqualDatesDoNotMixOriginalColors() throws {
        let point = PKStrokePoint(location: CGPoint(x: 12, y: 12), timeOffset: 0,
                                  size: CGSize(width: 4, height: 4), opacity: 1, force: 1, azimuth: 0, altitude: 1)
        let path = PKStrokePath(controlPoints: [point], creationDate: Date())
        let colors: [UIColor] = [.black, .white, UIColor(inkHex: "#265EBB")]
        let strokes = colors.enumerated().map { index, color in
            PKStroke(ink: PKInk(.pen, color: color), path: path, mask: nil, randomSeed: UInt32(index + 1))
        }
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let c = CanvasController(store: BoardStore(url: url))
        c.view.frame = CGRect(x: 0, y: 0, width: 600, height: 400)
        c.view.layoutIfNeeded()
        c.paper = .dark
        c.replaceInk(PKDrawing(strokes: strokes))
        XCTAssertEqual(c.canvas.drawing.strokes.map { $0.ink.color.inkHex }, ["#FFFFFF", "#FFFFFF", "#265EBB"])
        let source = ["#000000", "#FFFFFF", "#265EBB"]
        XCTAssertEqual(c.drawing.strokes.map { $0.ink.color.inkHex }, source)
        c.paper = .plain
        XCTAssertEqual(c.canvas.drawing.strokes.map { $0.ink.color.inkHex }, source)
    }

    @MainActor
    func testDarkPaperDoesNotOverwriteEqualDateAndSeedColors() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let c = makeBoard(url)
        c.paper = .dark
        let date = Date()
        let black = mark(CGPoint(x: 30, y: 60), PKInk(.pen, color: .black), date: date)
        let red = mark(CGPoint(x: 80, y: 60), PKInk(.pen, color: .red), date: date)
        let white = mark(CGPoint(x: 30, y: 60), PKInk(.pen, color: .white), date: date)
        let secondBlack = mark(CGPoint(x: 140, y: 60), PKInk(.pen, color: .black), date: date)
        c.replaceInk(PKDrawing(strokes: [black, red, white, secondBlack]))
        var live = c.canvas.drawing.strokes
        XCTAssertEqual(live.map { $0.ink.color.inkHex }, ["#000000", "#FF0000", "#FFFFFF", "#FFFFFF"])
        live[3].mask = UIBezierPath(rect: CGRect(x: 137, y: 57, width: 7, height: 6))
        c.canvas.drawing = PKDrawing(strokes: live)
        c.canvasViewDrawingDidChange(c.canvas)
        let expected = ["#000000", "#FF0000", "#FFFFFF", "#000000"]
        XCTAssertEqual(c.drawing.strokes.map { $0.ink.color.inkHex }, expected)
        c.paper = .plain
        c.save()
        let reopened = try BoardStore(url: url).load()
        XCTAssertEqual(reopened.drawing.strokes.map { $0.ink.color.inkHex }, expected)
        XCTAssertNotNil(reopened.drawing.strokes.last?.mask)
    }
}

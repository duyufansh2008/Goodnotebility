import Combine
import Observation
import os
import PDFKit
import PencilKit
import UIKit
import XCTest
@testable import MilesWrite

final class PencilTests: XCTestCase {
    @MainActor
    func makeBoard(_ url: URL) -> CanvasController {
        let c = CanvasController(store: BoardStore(url: url))
        c.view.frame = CGRect(x: 0, y: 0, width: 1366, height: 1024)
        c.view.layoutIfNeeded()
        if !c.ready { c.restore() }
        return c
    }

    func mark(_ point: CGPoint, _ ink: PKInk, date: Date = Date(), seed: UInt32 = 7) -> PKStroke {
        let controls = [point, CGPoint(x: point.x + 5, y: point.y)].enumerated().map { i, p in
            PKStrokePoint(location: p, timeOffset: Double(i) * 0.01, size: CGSize(width: 4, height: 4),
                          opacity: 1, force: 0.7, azimuth: 0, altitude: 1)
        }
        return PKStroke(ink: ink, path: PKStrokePath(controlPoints: controls, creationDate: date),
                        transform: .identity, mask: nil, randomSeed: seed)
    }

    @MainActor
    func lassoRectangle(_ c: CanvasController, _ rect: CGRect) {
        c.selectInk([CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                     CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)].map {
            InkSample(point: $0, time: 0, force: 0.5, altitude: 1, azimuth: 0, roll: 0)
        })
    }

    func testCorrectionIdentityTracksPartialErasureButNotPageTranslation() {
        var stroke = mark(CGPoint(x: 20, y: 20), PKInk(.pen, color: .black))
        let original = InkCorrections.key(nil, [stroke])
        stroke.mask = UIBezierPath(rect: CGRect(x: 18, y: 18, width: 5, height: 6))
        let erased = InkCorrections.key(nil, [stroke])
        XCTAssertNotEqual(original, erased)
        stroke.transform = CGAffineTransform(translationX: 0, y: 1104)
        XCTAssertEqual(erased, InkCorrections.key(nil, [stroke]))
        stroke.mask = UIBezierPath(rect: CGRect(x: 18, y: 18, width: 4, height: 6))
        XCTAssertNotEqual(erased, InkCorrections.key(nil, [stroke]))
    }

    func testRealSamplesOnlyAcceptMatchingPendingCorrections() {
        let first = InkSample(point: .zero, time: 1, force: 0.2, altitude: 1, azimuth: 0, roll: 0)
        let corrected = InkSample(point: .zero, time: 1, force: 0.7, altitude: 0.9, azimuth: 2, roll: 1.4)
        var trace = StrokeTrace()
        trace.append(first, estimate: 40)
        trace.revise(corrected, estimate: 41, final: true)
        XCTAssertEqual(trace.samples, [first])
        XCTAssertNil(trace.dirtyIndex)
        trace.revise(corrected, estimate: 40, final: true)
        trace.revise(first, estimate: 40, final: true)
        XCTAssertEqual(trace.samples, [corrected])
    }
}

extension PencilTests {
    @MainActor
    func testQuickActionsPressureAndRealCanvasBinding() throws {
        for curve in PencilPressure.allCases {
            XCTAssertEqual(curve.convert(0), 0)
            XCTAssertEqual(curve.convert(1), 1)
        }
        XCTAssertGreaterThan(PencilPressure.soft.convert(0.3), PencilPressure.firm.convert(0.3))
        XCTAssertEqual(PencilChoice.system.resolved(.switchEraser, squeeze: false), .eraser)
        let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let c = CanvasController(store: BoardStore(url: path))
        c.view.frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        c.view.layoutIfNeeded()
        if !c.ready { c.restore() }
        c.squeezeChoice = .quick
        c.cursor.onAction?(.switchPrevious, CGPoint(x: 120, y: 120), true)
        XCTAssertNotNil(c.pencilMenu)
        var ink = InkModel(zoom: 1, size: 3, angle: 0, instrument: .pen)
        let point = c.boardCenter
        ink.update([InkSample(point: point, time: 0, force: 0.5, altitude: 1, azimuth: 0, roll: 0)])
        let stroke = try XCTUnwrap(ink.stroke(color: .black))
        c.appendInk(stroke)
        XCTAssertEqual(c.drawing.strokes.count, 1)
        XCTAssertEqual(c.canvas.drawing.strokes.count, 1)
        c.undo()
        XCTAssertTrue(c.drawing.strokes.isEmpty)
        c.redo()
        c.instrument = .eraser
        XCTAssertEqual(c.canvas.drawing.strokes.count, 1)
        XCTAssertEqual(c.drawing.strokes.count, 1)
        c.instrument = .pen
        c.save()
        let decoded = try BoardStore(url: path).load()
        let reopened = try XCTUnwrap(decoded.drawing.strokes.first)
        XCTAssertTrue(reopened.hasMilesFootprint, "seed=\(reopened.randomSeed) mask=\(reopened.mask != nil) pen=\(reopened.ink.inkType.rawValue) live=\(stroke.hasMilesFootprint) beforeSave=\(c.drawing.strokes.first?.hasMilesFootprint == true)")
        XCTAssertEqual(c.drawing.strokes.count, 1)
    }
}

extension PencilTests {
    func testDeviceReportKeepsOnlyAppRelativeFrames() throws {
        let frame = #"{"callStacks":[{"threadAttributed":true,"callStackRootFrames":[{"binaryName":"UIKitCore","address":1234,"subFrames":[{"binaryName":"MilesWrite","offsetIntoBinaryTextSegment":42,"address":9999}]}]}]}"#
        let result = DiagnosticHistory.appFrames(Data(frame.utf8))
        XCTAssertNil(result.0)
        XCTAssertEqual(result.1, [42])
    }
}

extension PencilTests {
    @MainActor
    func testNativePenCanSummonWithoutChangingInkOrLeavingHover() throws {
        let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let c = CanvasController(store: BoardStore(url: path))
        c.view.frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        c.view.layoutIfNeeded()
        if !c.ready { c.restore() }
        let standalone = PKCanvasView()
        let cursor = PencilCursor()
        cursor.attach(to: standalone)
        let tip = try XCTUnwrap(standalone.layer.sublayers?.last as? CAShapeLayer)
        tip.path = UIBezierPath(ovalIn: CGRect(x: 10, y: 20, width: 4, height: 4)).cgPath
        tip.shadowPath = tip.path
        cursor.inContact = true
        XCTAssertNil(tip.path)
        XCTAssertNil(tip.shadowPath)
        for style in ["单线", "毛笔"] {
            c.tools.style = style
            XCTAssertTrue(c.observesNativeKnot)
            c.trace.onContactChanged?(true)
            XCTAssertTrue(c.cursor.inContact)
            c.trace.onContactChanged?(false)
            XCTAssertFalse(c.cursor.inContact)
            c.askGesture = false
            XCTAssertFalse(c.observesNativeKnot)
            c.askGesture = true
        }
        for zoom: CGFloat in [0.36, 0.62, 1, 2] {
            c.setZoom(zoom)
            let center = CGPoint(x: 8400, y: 9600)
            c.go(to: center, animated: false)
            XCTAssertGreaterThan(c.canvas.contentSize.width, c.canvas.bounds.maxX)
            XCTAssertGreaterThan(c.canvas.contentSize.height, c.canvas.bounds.maxY)
            XCTAssertEqual(c.boardCenter.x, center.x, accuracy: 2)
            XCTAssertEqual(c.boardCenter.y, center.y, accuracy: 2)
            var samples = [InkSample]()
            for i in 0...48 {
                let t = CGFloat(i) * .pi / 12
                let point = CGPoint(x: center.x + cos(t) * 12 / zoom, y: center.y + sin(t) * 12 / zoom)
                samples.append(InkSample(point: point, time: Double(i) / 120, force: 0.5, altitude: 1, azimuth: 0, roll: 0))
            }
            let knot = try XCTUnwrap(InkModel.inkKnot(in: samples, zoom: zoom))
            XCTAssertEqual(knot.center.x, center.x, accuracy: 0.01)
            XCTAssertEqual(knot.center.y, center.y, accuracy: 0.01)
            XCTAssertNil(InkModel.inkKnot(in: Array(samples.prefix(5)), zoom: zoom))
        }
        c.instrument = .eraser
        XCTAssertFalse(c.observesNativeKnot)
        XCTAssertTrue(c.drawing.strokes.isEmpty)
        c.meter.stop()
    }

    @MainActor
    func testNativeDrawingTools() throws {
        let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let c = CanvasController(store: BoardStore(url: path))
        c.view.frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        c.view.layoutIfNeeded()
        if !c.ready { c.restore() }
        for style in ["铅笔", "钢笔", "单线", "毛笔", "蜡笔", "芦苇笔", "水彩"] {
            c.tools.style = style
            XCTAssertTrue(c.canvas.tool is PKInkingTool)
        }
        c.instrument = .marker
        XCTAssertEqual((c.canvas.tool as? PKInkingTool)?.inkType, .marker)
        c.instrument = .eraser
        XCTAssertTrue(c.canvas.tool is PKEraserTool)
    }

    @MainActor
    func testIdleMonitorStopsAndReactivates() async throws {
        let meter = FrameMonitor()
        meter.observePower()
        defer { meter.stop() }
        meter.tick(lowPower: false)
        XCTAssertTrue(meter.driving)
        let deadline = ContinuousClock.now + .seconds(3)
        while meter.driving && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(meter.driving)
        XCTAssertEqual(meter.fps, 0)
        meter.setActive(false)
        meter.tick(lowPower: false)
        XCTAssertFalse(meter.driving)
        meter.setActive(true)
        meter.tick(lowPower: false)
        XCTAssertTrue(meter.driving)
    }
}

extension PencilTests {
    @MainActor
    func testContinuePageUsesItsSourcePaperPreservesContentAndRestoresOriginalIDs() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        var board = Board.notebook()
        var pages = try XCTUnwrap(board.pages)
        pages.sheets[0].pattern = .lines
        pages.sheets.append(.init(pattern: .grid))
        board.pages = pages
        board.blocks = [BoardBlock(kind: .text, frame: CGRect(x: 40, y: NotePages.pitch + 60, width: 110, height: 50), text: "B")]
        try BoardStore(url: url).save(board)
        let c = makeBoard(url)
        let original = c.scene
        c.undoManager?.removeAllActions()
        XCTAssertTrue(c.applyPageListAction(.insertAfter(pages.sheets[0].id)))
        let next = try XCTUnwrap(c.pages)
        XCTAssertEqual(next.sheets.map(\.pattern), [.lines, .lines, .grid])
        XCTAssertEqual(next.sheets[0].id, pages.sheets[0].id)
        XCTAssertEqual(next.sheets[2].id, pages.sheets[1].id)
        XCTAssertNotEqual(next.sheets[1].id, pages.sheets[0].id)
        XCTAssertEqual(c.blocks.first?.id, original.blocks.first?.id)
        XCTAssertEqual(next.index(try XCTUnwrap(c.blocks.first).frame.midY), 2)
        c.undo()
        XCTAssertEqual(c.pages, original.pages)
        XCTAssertEqual(c.blocks, original.blocks)
        c.redo()
        XCTAssertEqual(c.pages, next)
        XCTAssertTrue(c.showPage(next.sheets.count, explicit: true)) // virtual trailing writing surface
        XCTAssertEqual(c.currentPage, next.sheets.count)
        XCTAssertTrue(c.applyPageListAction(.insertAfter(nil)))
        XCTAssertEqual(c.pages?.sheets.last?.pattern, .grid)
        c.setPattern(.blank)
        XCTAssertEqual(c.pages?.sheets.last?.pattern, .blank)
    }

    @MainActor
    func testTallSplitWindowKeepsTheChosenMiddleAndReservePageWithoutChangingZoom() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        var board = Board.notebook()
        var pages = try XCTUnwrap(board.pages)
        pages.sheets += [.init(pattern: .grid), .init(pattern: .lines), .init(pattern: .dots)]
        board.pages = pages
        try BoardStore(url: url).save(board)
        let c = makeBoard(url)
        c.view.frame = CGRect(x: 0, y: 0, width: 320, height: 1180)
        c.view.setNeedsLayout()
        c.view.layoutIfNeeded()
        let fit = NotePages.fit(c.canvas.bounds.size)
        c.setZoom(fit)
        XCTAssertEqual(c.canvas.zoomScale, fit, accuracy: 0.001)
        for index in [1, 0, pages.sheets.count] {
            XCTAssertTrue(c.showPage(index, explicit: true))
            XCTAssertEqual(c.currentPage, index)
            XCTAssertTrue(c.visible.intersects(pages.frame(index)))
            c.view.setNeedsLayout()
            c.view.layoutIfNeeded()
            XCTAssertEqual(c.currentPage, index)
            XCTAssertEqual(c.canvas.zoomScale, fit, accuracy: 0.001)
        }
        XCTAssertTrue(c.applyPageListAction(.insertAfter(nil)))
        XCTAssertEqual(c.pages?.sheets.last?.pattern, .dots)
        XCTAssertEqual(c.currentPage, pages.sheets.count)
        // Scrolling, rather than selecting another row, returns to viewport-based ownership.
        c.canvas.setContentOffset(CGPoint(x: c.canvas.contentOffset.x, y: 100), animated: false)
        c.scrollViewDidScroll(c.canvas)
        let live = try XCTUnwrap(c.pages)
        XCTAssertEqual(c.currentPage, live.index(c.visible.midY))
    }

    @MainActor
    func testNativeSameCountEditPromotesReserveBeforePDFOrPageReorder() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try BoardStore(url: url).save(.notebook())
        let c = makeBoard(url)
        let ink = PKInk(.pen, color: .black)
        c.replaceInk(PKDrawing(strokes: [mark(CGPoint(x: 60, y: 90), ink)]))
        XCTAssertEqual(c.pages?.sheets.count, 1)
        c.canvas.drawing = c.canvas.drawing.transformed(using: CGAffineTransform(translationX: 0, y: NotePages.pitch))
        c.canvasViewDrawingDidChange(c.canvas)
        let pages = try XCTUnwrap(c.pages)
        XCTAssertEqual(pages.sheets.count, 2)
        XCTAssertEqual(try Documents.document(NoteRenderer(c.scene, pages: pages).pdf()).pageCount, 2)
        let moved = try XCTUnwrap(pages.reordered(c.scene, into: Array(pages.sheets.reversed())))
        XCTAssertEqual(moved.drawing.strokes.count, 1)
        XCTAssertEqual(moved.drawing.bounds.midY, 90, accuracy: 1)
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

extension PencilTests {
    @MainActor
    func testAssistMovementRetimesOriginalHoldAndPressureCanShortenIt() {
        let assist = InkAssist()
        let start = ProcessInfo.processInfo.systemUptime
        var holds = 0
        let timer = assist.schedule(.hold, at: start + 60) { _ in holds += 1 }
        let initial = timer.fireDate
        for move in 1...120 {
            XCTAssertTrue(assist.retimePendingHold(to: start + 60 + Double(move)))
        }
        XCTAssertEqual(timer.fireDate.timeIntervalSince(initial), 120, accuracy: 0.05)
        // A heavier press uses 0.50s rather than 0.72s. The new absolute
        // deadline may move backwards; use the same timer for that too.
        XCTAssertTrue(assist.retimePendingHold(to: start + 59.78))
        XCTAssertEqual(timer.fireDate.timeIntervalSince(initial), -0.22, accuracy: 0.05)
        timer.fire()
        timer.fire()
        XCTAssertEqual(holds, 1)
        XCTAssertFalse(assist.retimePendingHold(to: start + 61))
    }

    @MainActor
    func testAssistMovementAfterCueAndLiftNeverFireOldConfirmation() {
        let assist = InkAssist()
        let deadline = ProcessInfo.processInfo.systemUptime + 60
        var confirmation: Timer?
        var confirmations = 0
        let first = assist.schedule(.hold, at: deadline) { live in
            confirmation = live.schedule(.confirmation, at: deadline) { _ in confirmations += 1 }
        }
        first.fire()
        XCTAssertEqual(confirmation?.isValid, true)
        XCTAssertFalse(assist.retimePendingHold(to: deadline))
        let moved = assist.schedule(.hold, at: deadline) { _ in XCTFail("Lift cancelled this hold") }
        XCTAssertEqual(confirmation?.isValid, false)
        confirmation?.fire()
        assist.cancel()
        XCTAssertFalse(moved.isValid)
        moved.fire()
        XCTAssertEqual(confirmations, 0)
        XCTAssertFalse(assist.retimePendingHold(to: deadline))
    }
}

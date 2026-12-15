import PencilKit
import UIKit
import XCTest
import Metal
@testable import MilesWrite

final class PencilTests: XCTestCase {
    func testMetalGeometryMatchesTiltedContactsAndSupportBridge() throws {
        XCTAssertEqual(MemoryLayout<MetalInkPrimitive>.stride, 64)
        let a = InkSample(point: CGPoint(x: 17, y: 23), time: 0, force: 0.23, altitude: 1.3, azimuth: 0.4, roll: 0.5)
        let b = InkSample(point: CGPoint(x: 20, y: 27), time: 0.005, force: 0.95, altitude: 0.2, azimuth: 1.6, roll: 0.9)
        for instrument in [Instrument.pen, .marker] {
            var model = InkModel(zoom: 2, size: 10, angle: 0.37, instrument: instrument)
            model.update([a, b])
            let first = try XCTUnwrap(MetalInkPrimitive(model, index: 0))
            XCTAssertEqual(first.pose.z, 0)
            let next = try XCTUnwrap(MetalInkPrimitive(model, index: 1))
            let nib = model.nib(b)
            XCTAssertEqual(next.centerRadii, SIMD4<Float>(20, 27, Float(nib.rx), Float(nib.ry)))
            XCTAssertEqual(next.pose, SIMD4<Float>(Float(cos(nib.angle)), Float(sin(nib.angle)), 1, 0))
            let p = model.nib(a).support(nx: -0.8, ny: 0.6)
            let q = nib.support(nx: -0.8, ny: 0.6)
            XCTAssertEqual(next.ab, SIMD4<Float>(Float(17+p.x), Float(23+p.y), Float(17-p.x), Float(23-p.y)))
            XCTAssertEqual(next.cd, SIMD4<Float>(Float(20-q.x), Float(27-q.y), Float(20+q.x), Float(27+q.y)))
            XCTAssertNil(MetalInkPrimitive(model, index: 2))
        }
    }

    func testMetalMarkerUnionAndViewportWhenMetalIsAvailable() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("No Metal device") }
        let resources = try XCTUnwrap(MetalInkResources(device))
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 64, height: 64, mipmapped: false)
        desc.usage = [.renderTarget]
        desc.storageMode = .shared
        let target = try XCTUnwrap(device.makeTexture(descriptor: desc))
        var model = InkModel(zoom: 2, size: 8, angle: 0, instrument: .marker)
        let samples = [12, 36, 12].enumerated().map { index, x in
            InkSample(point: CGPoint(x: x, y: 26), time: Double(index) * 0.01,
                      force: 1, altitude: .pi / 2, azimuth: 0, roll: 0)
        }
        model.update(samples)
        let buffer = resources.buffers[0].contents().assumingMemoryBound(to: MetalInkPrimitive.self)
        for i in model.points.indices { buffer[i] = try XCTUnwrap(MetalInkPrimitive(model, index: i)) }
        let command = try XCTUnwrap(resources.queue.makeCommandBuffer())
        let view = CGRect(x: 16, y: 20, width: 64, height: 64)
        XCTAssertTrue(resources.encode(command, slot: 0, texture: target, view: view, scale: 1,
                                       model: model, color: SIMD4<Float>(1, 0, 0, 1)))
        command.commit()
        command.waitUntilCompleted()
        XCTAssertEqual(command.status, .completed)
        var pixels = [UInt8](repeating: 0, count: 64 * 64 * 4)
        pixels.withUnsafeMutableBytes {
            target.getBytes($0.baseAddress!, bytesPerRow: 256, from: MTLRegionMake2D(0, 0, 64, 64), mipmapLevel: 0)
        }
        // Both passes overlap at the middle. Check BGRA premultiplication and the clear area.
        for x in [8, 32, 56] {
            let i = (32 * 64 + x) * 4
            XCTAssertEqual(pixels[i], 0)
            XCTAssertEqual(pixels[i + 1], 0)
            XCTAssertEqual(Int(pixels[i + 2]), 117, accuracy: 1)
            XCTAssertEqual(Int(pixels[i + 3]), 117, accuracy: 1)
        }
        XCTAssertEqual(pixels[3], 0)
    }

    func testRealSamplesKeepCorrectionsButExcludePredictions() {
        let first = InkSample(point: .zero, time: 1, force: 0.2, altitude: 1, azimuth: 0, roll: 0)
        let corrected = InkSample(point: .zero, time: 1, force: 0.7, altitude: 0.9, azimuth: 2, roll: 1.4)
        let ghost = InkSample(point: CGPoint(x: 5, y: 5), time: 2, force: 0.8, altitude: 1, azimuth: 0, roll: 0)
        var trace = StrokeTrace()
        trace.append(first, estimate: 40)
        trace.predict([ghost])
        trace.revise(first, estimate: 41, final: true)
        trace.revise(corrected, estimate: 40, final: true)
        trace.revise(first, estimate: 40, final: true)
        trace.finish()
        XCTAssertEqual(trace.samples, [corrected])
        XCTAssertTrue(trace.preview.isEmpty)
    }
}

extension PencilTests {
    func testGridRejectsOffscreenInkAtOneHundredThousandStrokes() {
        var grid = InkGrid()
        for n in 0..<100_000 {
            grid.insert(CGRect(x: (n % 500) * 64 - 16000, y: (n / 500) * 64 - 6400, width: 50, height: 50))
        }
        let rect = CGRect(x: -384, y: -384, width: 768, height: 768)
        let visible = grid.visible(rect)
        XCTAssertEqual(visible.count, 144)
        XCTAssertEqual(visible.sorted(), visible)
        grid.insert(CGRect(x: -1e6, y: -1e6, width: 2e6, height: 2e6))
        XCTAssertEqual(grid.visible(rect).last, 100000)
        grid.pop()
        XCTAssertEqual(grid.visible(rect), visible)
    }

    @MainActor
    func testEraserUsesVisibleInkDuringSwitchDragCancelUndoAndReload() throws {
        let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let c = CanvasController(store: BoardStore(url: path))
        c.view.frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        c.view.layoutIfNeeded()
        if !c.ready { c.restore() }
        c.canvas.zoomScale = 2
        let center = c.boardCenter
        func sample(_ x: CGFloat, _ y: CGFloat, _ t: Double = 0) -> InkSample {
            InkSample(point: CGPoint(x: center.x + x, y: center.y + y), time: t,
                      force: 0.5, altitude: .pi/2, azimuth: 0, roll: 0)
        }
        var ink = InkModel(zoom: 2, size: 4, angle: 0, instrument: .pen)
        ink.update((-40...40).map { sample(CGFloat($0), 0, Double($0 + 40) / 120) }, ending: true)
        c.replaceInk(PKDrawing(strokes: [try XCTUnwrap(ink.stroke(color: .black))]))
        c.undoManager?.removeAllActions()
        c.instrument = .eraser
        XCTAssertTrue(c.canvas.drawing.strokes.isEmpty)
        XCTAssertTrue(try XCTUnwrap(c.drawing.strokes.first?.mask).contains(center))
        var trace = StrokeTrace()
        trace.append(sample(0, -24))
        trace.predict([sample(-32, 0)])
        c.trace.onUpdate?(trace)
        c.trace.onUpdate?(StrokeTrace())
        XCTAssertTrue(try XCTUnwrap(c.drawing.strokes.first?.mask).contains(center))
        c.trace.onUpdate?(trace)
        trace.append(sample(0, 24, 0.1))
        c.trace.onEnd?(trace, false)
        let cut = try XCTUnwrap(c.drawing.strokes.first?.mask)
        XCTAssertFalse(cut.contains(center))
        let corrected = InkArrangement(c.drawing, groups: [:]).arranged(.geometry, factor: 1)
        let correctedMask = try XCTUnwrap(corrected.strokes.first?.mask)
        XCTAssertFalse(correctedMask.contains(center))
        XCTAssertTrue(correctedMask.contains(sample(-32, 0).point))
        XCTAssertTrue(cut.contains(sample(-32, 0).point))
        XCTAssertTrue(cut.contains(sample(32, 0).point))
        c.undo()
        XCTAssertTrue(try XCTUnwrap(c.drawing.strokes.first?.mask).contains(center))
        c.redo()
        c.save()
        let saved = try BoardStore(url: path).load()
        XCTAssertFalse(try XCTUnwrap(saved.drawing.strokes.first?.mask).contains(center))
        c.tools.byStroke = true
        var tap = StrokeTrace()
        tap.append(sample(32, 0))
        c.trace.onUpdate?(tap)
        c.trace.onEnd?(tap, false)
        XCTAssertTrue(c.drawing.strokes.isEmpty)
        c.undo()
        XCTAssertEqual(c.drawing.strokes.count, 1)
    }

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
        c.liveInk.preferMetal = true
        XCTAssertEqual(c.liveInk.metalAttached, MTLCreateSystemDefaultDevice() != nil)
        c.squeezeChoice = .quick
        c.cursor.onAction?(.switchPrevious, CGPoint(x: 120, y: 120), true)
        XCTAssertNotNil(c.pencilMenu)
        var ink = InkModel(zoom: 1, size: 3, angle: 0, instrument: .pen)
        let point = c.boardCenter
        ink.update([InkSample(point: point, time: 0, force: 0.5, altitude: 1, azimuth: 0, roll: 0)])
        let stroke = try XCTUnwrap(ink.stroke(color: .black))
        c.appendInk(stroke)
        XCTAssertEqual(c.drawing.strokes.count, 1)
        XCTAssertTrue(c.canvas.drawing.strokes.isEmpty)
        c.undo()
        XCTAssertTrue(c.drawing.strokes.isEmpty)
        c.redo()
        c.instrument = .eraser
        XCTAssertTrue(c.canvas.drawing.strokes.isEmpty, "Do not hand visible ink to another renderer on tool switch")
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
    func testPackedSpatialIndexMatchesLinearScanIncludingOversizedBounds() {
        var boxes = [CGRect]()
        for n in 0..<10_000 {
            boxes.append(CGRect(x: (n % 100) * 75 - 4000, y: (n / 100) * 54 - 2000,
                                width: n % 149 + 1, height: n % 107 + 1))
        }
        boxes.append(CGRect(x: -1e6, y: -1e6, width: 2e6, height: 2e6))
        let index = CanvasSpatialIndex(boxes)
        for query in [CGRect(x: -1200, y: 86, width: 768, height: 1060),
                      CGRect(x: -38, y: -54, width: 1, height: 1),
                      CGRect(x: 95000, y: 9200, width: 5000, height: 5000),
                      CGRect(x: -1e5, y: -1e5, width: 2e5, height: 2e5)] {
            XCTAssertEqual(index.candidates(in: query), boxes.indices.filter { boxes[$0].intersects(query) })
        }
        XCTAssertTrue(CanvasSpatialIndex([]).candidates(in: .zero).isEmpty)
    }
}

extension PencilTests {
    @MainActor
    func testPinchKeepsLastTwoTouchViewportOnLift() {
        let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let c = CanvasController(store: BoardStore(url: path))
        c.view.frame = CGRect(x: 0, y: 0, width: 1024, height: 768)
        c.view.layoutIfNeeded()
        if !c.ready { c.restore() }
        c.go(to: CGPoint(x: -1350, y: 370), animated: false)
        for scale: CGFloat in [1.8, 0.45, 14, 0.01, 8] {
            let focus = CGPoint(x: 223, y: 164)
            let end = CGPoint(x: 301, y: 211)
            let before = c.canvas.contentOffset
            let world = CGPoint(x: (before.x + focus.x) / c.canvas.zoomScale,
                                y: (before.y + focus.y) / c.canvas.zoomScale)
            c.beginBoardZoom(at: focus)
            c.updateBoardZoom(scale: scale, at: end, touches: 2)
            let offset = c.canvas.contentOffset
            let zoom = c.canvas.zoomScale
            XCTAssertEqual(world.x * zoom - offset.x, end.x, accuracy: 1)
            XCTAssertEqual(world.y * zoom - offset.y, end.y, accuracy: 1)
            c.updateBoardZoom(scale: .nan, at: focus, touches: 2)
            c.updateBoardZoom(scale: 0.1, at: .zero, touches: 1)
            c.endBoardZoom()
            XCTAssertEqual(c.canvas.contentOffset, offset)
            XCTAssertEqual(c.canvas.zoomScale, zoom)
            XCTAssertTrue(c.canvas.panGestureRecognizer.isEnabled)
            c.view.layoutIfNeeded()
            XCTAssertEqual(c.canvas.contentOffset, offset)
        }
    }

    @MainActor
    func testUndoDuringEraserPreviewAndTileBudget() throws {
        let tiles = InkTiles()
        let sample = InkSample(point: CGPoint(x: 100, y: 100), time: 1, force: 0.5,
                               altitude: .pi / 2, azimuth: 0, roll: 0)
        var model = InkModel(zoom: 1, size: 4, angle: 0, instrument: .pen)
        model.update([sample], ending: true)
        let stroke = try XCTUnwrap(model.stroke(color: .black))
        tiles.push(stroke)
        var trace = StrokeTrace()
        trace.append(sample)
        tiles.erase(trace, width: 10, whole: true)
        XCTAssertNotNil(tiles.erasedStrokes())
        XCTAssertNotNil(tiles.pop())
        tiles.cancelErase()
        tiles.push(stroke)
        XCTAssertNil(tiles.erasedStrokes())
        let viewport = CGSize(width: 1366 * 2.2, height: 1024 * 2.2)
        let pixels = InkTiles.tilePixels(for: viewport, side: 384, scale: 2, pressure: true)
        let maxCount = (ceil(viewport.width / 384) + 3) * (ceil(viewport.height / 384) + 3)
        XCTAssertLessThanOrEqual(pixels * pixels * 4 * maxCount, 24 * 1024 * 1024)
    }

    @MainActor
    func testDiagramIsOneSelectableBlockAndSplitsAfterRotation() throws {
        let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let c = CanvasController(store: BoardStore(url: path))
        c.view.frame = CGRect(x: 0, y: 0, width: 1024, height: 768)
        c.view.layoutIfNeeded()
        if !c.ready { c.restore() }
        let diagram = try TutorDiagram.template(["layout": "geometry", "shape": "triangle", "label": "ABC"])
        let spec = try JSONSerialization.jsonObject(with: JSONEncoder().encode(diagram))
        let output = try Tutor.output(["kind": "diagram", "title": "ABC", "place": true, "diagram": spec], previous: nil)
        let turn = TutorTurn(question: "", answer: "", sources: [], output: output, diagram: diagram)
        c.addLesson(try turn.boardItem(), beside: nil)
        XCTAssertEqual(c.blocks.count, 1)
        XCTAssertEqual(c.hit(c.boardCenter)?.id, c.selected)
        var item = try XCTUnwrap(c.activeBlock)
        let center = c.boardCenter
        item.frame.size = CGSize(width: 320, height: 200)
        item.center(at: center)
        item.rotation = .pi / 2
        c.apply(item)
        let decoded = try PropertyListDecoder().decode(BoardBlock.self, from: PropertyListEncoder().encode(item))
        XCTAssertEqual(decoded.diagram, diagram)
        for chunked in [false, true] {
            let data = try WebBoard.export(c.scene, visible: c.visible, forceVersion5: chunked)
            let restored = try WebBoard.read(data, viewport: c.canvas.bounds.size)
            let synced = try XCTUnwrap(restored.blocks.first)
            XCTAssertEqual(synced.diagram, diagram)
            XCTAssertEqual(synced.rotation, item.rotation, accuracy: 0.0001)
            XCTAssertEqual(synced.data, item.data)
        }
        XCTAssertEqual(c.hit(CGPoint(x: center.x, y: center.y + 140))?.id, item.id)
        XCTAssertNil(c.hit(CGPoint(x: center.x + 140, y: center.y)))
        c.undoManager?.removeAllActions()
        try c.splitDiagram(item)
        XCTAssertEqual(c.drawing.strokes.count, 1)
        XCTAssertEqual(c.blocks.first?.text, "ABC")
        XCTAssertEqual(c.blocks.first?.size, 7.5)
        XCTAssertEqual(c.blocks.first?.rotation, item.rotation)
        c.undo()
        XCTAssertEqual(c.blocks, [item])
        XCTAssertTrue(c.drawing.strokes.isEmpty)
        item.frame.size = CGSize(width: 128, height: 80)
        item.center(at: center)
        c.apply(item)
        try c.splitDiagram(item)
        let caption = try XCTUnwrap(c.blocks.first)
        XCTAssertGreaterThan(caption.frame.height, 12 + caption.size)
        let inset = CGPoint(x: 6 - caption.frame.width / 2, y: 6 - caption.frame.height / 2)
            .applying(CGAffineTransform(rotationAngle: caption.rotation))
        let label = try XCTUnwrap(diagram.labels.first)
        XCTAssertEqual(caption.frame.midX + inset.x, center.x - (label.y - 10 - 200) * 0.2, accuracy: 0.01)
        XCTAssertEqual(caption.frame.midY + inset.y, center.y + (label.x - 320) * 0.2, accuracy: 0.01)
    }

    func testDeviceReportKeepsOnlyAppRelativeFrames() throws {
        let frame = #"{"callStacks":[{"threadAttributed":true,"callStackRootFrames":[{"binaryName":"UIKitCore","address":1234,"subFrames":[{"binaryName":"MilesWrite","offsetIntoBinaryTextSegment":42,"address":9999}]}]}]}"#
        let result = DiagnosticHistory.appFrames(Data(frame.utf8))
        XCTAssertNil(result.0)
        XCTAssertEqual(result.1, [42])
    }
}

extension PencilTests {
    @MainActor
    func testOverviewKeepsEachBrushVisibleAfterLiftAndReopen() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = BoardStore(url: url)
        let frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        func openBoard() -> CanvasController {
            let board = CanvasController(store: store)
            board.view.frame = frame
            board.view.layoutIfNeeded()
            if !board.ready { board.restore() }
            return board
        }
        func pixels(_ board: CanvasController) -> Data? {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 2
            return UIGraphicsImageRenderer(size: frame.size, format: format).image { context in
                board.inkSurface.layer.render(in: context.cgContext)
            }.pngData()
        }
        let board = openBoard()
        board.liveInk.preferMetal = true
        board.tools.style = "单线"
        XCTAssertFalse(board.trace.ownsContact)
        let focus = CGPoint(x: frame.midX, y: frame.midY)
        board.beginBoardZoom(at: focus)
        board.updateBoardZoom(scale: 0.125, at: focus, touches: 2)
        XCTAssertFalse(board.trace.ownsContact)
        board.endBoardZoom()
        XCTAssertTrue(board.trace.ownsContact)
        XCTAssertEqual(board.zoomPercent, 13)
        // Start at viewport origin and cross a 3072-unit tile boundary.
        board.go(to: CGPoint(x: 2560, y: 1920), animated: false)
        board.tools.pen = 0.6
        let empty = try XCTUnwrap(pixels(board))
        let brushes: [(String, Instrument)] = [("毛笔", .pen), ("单线", .pen), ("铅笔", .pen), ("铅笔", .marker)]
        for (i, brush) in brushes.enumerated() {
            board.tools.style = brush.0
            board.instrument = brush.1
            XCTAssertTrue(board.trace.ownsContact)
            if #available(iOS 18.0, *) { XCTAssertFalse(board.canvas.isDrawingEnabled) }
            let before = try XCTUnwrap(pixels(board))
            var packet = StrokeTrace()
            for j in 0...16 {
                let point = CGPoint(x: 2944 + 16 * j, y: 1200 + 400 * i + (j.isMultiple(of: 2) ? 12 : 0))
                packet.append(InkSample(point: point, time: Double(j) / 120,
                                        force: 0.1, altitude: .pi / 2, azimuth: 0, roll: 0))
            }
            board.trace.onUpdate?(packet)
            XCTAssertTrue(board.liveInk.isActive)
            board.trace.onEnd?(packet, false)
            XCTAssertFalse(board.liveInk.isActive)
            XCTAssertEqual(board.drawing.strokes.count, i + 1)
            XCTAssertNotEqual(try XCTUnwrap(pixels(board)), before)
            let stroke = try XCTUnwrap(board.drawing.strokes.last)
            XCTAssertTrue(stroke.hasMilesFootprint)
            if brush.0 == "单线" {
                XCTAssertEqual(stroke.path[0].size.width, 0.6, accuracy: 0.02)
            }
        }
        board.instrument = .pen
        board.tools.style = "单线"
        board.save()
        let restored = openBoard()
        XCTAssertTrue(restored.trace.ownsContact)
        XCTAssertEqual(restored.drawing.strokes.count, 4)
        XCTAssertNotEqual(try XCTUnwrap(pixels(restored)), empty)
        restored.setZoom(1)
        XCTAssertFalse(restored.trace.ownsContact)
        XCTAssertEqual(restored.canvas.drawing.strokes.count, 4)
        restored.setZoom(0.13)
        XCTAssertTrue(restored.trace.ownsContact)
        XCTAssertEqual(restored.drawing.strokes.count, 4)
        XCTAssertEqual(restored.tools.pen, 0.6, accuracy: 0.001)
        board.meter.stop()
        restored.meter.stop()
    }

    @MainActor
    func testFirstContactBeforeMetalAndAfterRestoringViewport() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = BoardStore(url: url)
        var board = Board()
        board.zoom = 0.22
        _ = try store.save(board)
        let c = CanvasController(store: store)
        c.liveInk.preferMetal = true
        c.view.frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        c.view.layoutIfNeeded()
        XCTAssertTrue(c.ready)
        XCTAssertTrue(c.trace.view === c.view && c.trace.boardCanvas === c.canvas)
        XCTAssertTrue(c.trace.ownsContact)
        XCTAssertFalse(c.inkSurface.isUserInteractionEnabled)
        XCTAssertEqual(c.inkSurface.bounds, c.canvas.bounds)
        XCTAssertEqual(c.meter.fps, 0)
        for finger in [false, true] {
            c.setFingerDrawing(finger)
            XCTAssertEqual(c.trace.includeFinger, finger)
            XCTAssertEqual(c.canvas.panGestureRecognizer.minimumNumberOfTouches, finger ? 2 : 1)
            var packet = StrokeTrace()
            packet.append(InkSample(point: c.boardCenter, time: 0, force: 1, altitude: 1, azimuth: 0, roll: 0))
            c.trace.onUpdate?(packet)
            XCTAssertTrue(c.liveInk.isActive)
            let layers = c.inkSurface.layer.sublayers ?? []
            let live = layers.flatMap { $0.sublayers ?? [] }.compactMap { $0 as? CAShapeLayer }
            XCTAssertTrue(live.contains { $0.path?.contains(c.boardCenter) == true && !$0.isHidden })
            c.trace.onEnd?(packet, false)
            XCTAssertFalse(c.liveInk.isActive)
            c.setZoom(0.27)
            XCTAssertEqual(c.inkSurface.bounds, c.canvas.bounds)
        }
        XCTAssertEqual(c.drawing.strokes.count, 2)
        c.meter.stop()
    }

    @MainActor
    func testRepeatedShortStrokesAndDarkPaperRoundTrip() throws {
        let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let c = CanvasController(store: BoardStore(url: path))
        c.view.frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        c.view.layoutIfNeeded()
        if !c.ready { c.restore() }
        c.liveInk.preferMetal = true
        c.paper = .dark
        XCTAssertTrue(c.darkPaper)
        XCTAssertTrue(Paper.dots.isDark(in: UITraitCollection(userInterfaceStyle: .dark)))
        XCTAssertFalse(Paper.warm.isDark(in: UITraitCollection(userInterfaceStyle: .dark)))
        XCTAssertEqual(c.cursor.color.inkHex, "#FFFFFF")
        for zoom: CGFloat in [0.22, 0.27] {
            c.setZoom(zoom)
            for i in 0..<12 {
                var trace = StrokeTrace()
                let sample = InkSample(point: c.boardCenter, time: Double(i), force: 0.5, altitude: 1, azimuth: 0, roll: 0)
                trace.append(sample)
                if i % 2 == 0 { c.trace.onUpdate?(trace) }
                c.trace.onEnd?(trace, false)
            }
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
}

extension PencilTests {
    @MainActor
    func testAutomaticPaperRecolorsLiveAndCommittedInkWithoutChangingTheArchive() throws {
        let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let c = CanvasController(store: BoardStore(url: path))
        c.view.frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        c.view.layoutIfNeeded()
        c.paper = .dots
        c.liveInk.preferMetal = false
        let paper = try XCTUnwrap(c.view.subviews.compactMap { $0 as? PaperView }.first)
        @MainActor func switchPaper(_ style: UIUserInterfaceStyle) {
            paper.overrideUserInterfaceStyle = style
            paper.layoutIfNeeded()
            c.synchronizeAppearance()
        }
        switchPaper(.dark)
        XCTAssertTrue(c.darkPaper)
        var trace = StrokeTrace()
        trace.append(InkSample(point: c.boardCenter, time: 1, force: 0.5, altitude: 1, azimuth: 0, roll: 0))
        c.trace.onUpdate?(trace)
        let shapes = (c.inkSurface.layer.sublayers ?? []).flatMap { $0.sublayers ?? [] }.compactMap { $0 as? CAShapeLayer }
        let tip = try XCTUnwrap(shapes.first { $0.path?.contains(c.boardCenter) == true && !$0.isHidden })
        XCTAssertEqual(UIColor(cgColor: try XCTUnwrap(tip.fillColor)).inkHex, "#FFFFFF")
        switchPaper(.light)
        XCTAssertTrue(c.liveInk.isActive)
        XCTAssertEqual(UIColor(cgColor: try XCTUnwrap(tip.fillColor)).inkHex, "#000000")
        switchPaper(.dark)
        c.trace.onEnd?(trace, false)
        XCTAssertEqual(c.drawing.strokes.first?.ink.color.inkHex, "#000000")
        let tileGroup = try XCTUnwrap(c.inkSurface.layer.sublayers?.first)
        let oldTile = try XCTUnwrap(tileGroup.sublayers?.first)
        switchPaper(.light)
        XCTAssertNil(oldTile.superlayer)
        XCTAssertFalse(tileGroup.sublayers?.isEmpty ?? true)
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
}

extension PencilTests {
    @MainActor
    func testLocalMetalRegionAndCrossingStroke() throws {
        let bounds = CGRect(x: 3012, y: 1076, width: 1366, height: 1024)
        let point = CGPoint(x: bounds.midX, y: bounds.midY)
        let region = MetalInk.region(in: bounds, around: point, pad: true)
        XCTAssertEqual(region.size, CGSize(width: 512, height: 512))
        XCTAssertTrue(bounds.contains(region))
        XCTAssertEqual(MetalInk.region(in: bounds, around: point, pad: false), bounds)
        XCTAssertEqual(MetalInk.region(in: bounds, around: bounds.origin, pad: true).origin, bounds.origin)
        var ink = InkModel(zoom: 2, size: 24, angle: 0, instrument: .marker)
        ink.update([point.x, region.maxX - 1, region.maxX + 20].enumerated().map { i, x in
            InkSample(point: CGPoint(x: x / 2, y: point.y / 2), time: Double(i), force: 1,
                      altitude: 1, azimuth: 0, roll: 0)
        })
        for i in 0...2 {
            let primitive = try XCTUnwrap(MetalInkPrimitive(ink, index: i))
            XCTAssertEqual(MetalInk.contains(primitive, zoom: 2, frame: region, viewport: bounds), i == 0)
        }
    }

    @MainActor
    func testTileAppendPaintsOnlyNewInkAndMatchesRebuild() throws {
        let canvas = PKCanvasView(frame: CGRect(x: 0, y: 0, width: 300, height: 300))
        let surface = UIView(frame: canvas.bounds)
        let tiles = InkTiles()
        tiles.attach(surface)
        func pixels() -> Data? {
            UIGraphicsImageRenderer(size: surface.bounds.size).image { context in
                surface.layer.render(in: context.cgContext)
            }.pngData()
        }
        for i in 0..<16 {
            let sample = InkSample(point: CGPoint(x: 100 + i * 4, y: 100), time: 1, force: 0.5,
                                   altitude: 1, azimuth: 0, roll: 0)
            var model = InkModel(zoom: 1, size: 15, angle: 0, instrument: i.isMultiple(of: 2) ? .marker : .pen)
            model.update([sample], ending: true)
            tiles.push(try XCTUnwrap(model.stroke(color: i.isMultiple(of: 2) ? .yellow : .black)))
            tiles.position(canvas)
            XCTAssertEqual(tiles.lastPaintCount, 1)
        }
        let appended = try XCTUnwrap(pixels())
        tiles.darkPaper = true
        tiles.position(canvas)
        XCTAssertEqual(tiles.lastPaintCount, 16)
        XCTAssertNotEqual(pixels(), appended)
        tiles.darkPaper = false
        tiles.position(canvas)
        XCTAssertEqual(pixels(), appended)
        _ = tiles.pop()
        tiles.position(canvas)
        XCTAssertEqual(tiles.lastPaintCount, 15)
        XCTAssertNotEqual(pixels(), appended)
    }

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
            XCTAssertFalse(c.trace.ownsContact)
            XCTAssertFalse(c.trace.needsPredictions)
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
    func testIdleMonitorAndNativeToolPredictionPolicy() async throws {
        let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let c = CanvasController(store: BoardStore(url: path))
        c.view.frame = CGRect(x: 0, y: 0, width: 640, height: 480)
        c.view.layoutIfNeeded()
        if !c.ready { c.restore() }
        for style in ["铅笔", "钢笔", "单线", "毛笔", "蜡笔", "芦苇笔", "水彩"] {
            c.tools.style = style
            XCTAssertEqual(c.trace.needsPredictions, style == "铅笔")
        }
        c.instrument = .marker
        XCTAssertTrue(c.trace.needsPredictions)
        c.instrument = .eraser
        XCTAssertFalse(c.trace.needsPredictions)
        c.meter.tick(lowPower: false)
        XCTAssertTrue(c.meter.driving)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertFalse(c.meter.driving)
        XCTAssertEqual(c.meter.fps, 0)
        c.meter.setActive(false)
        c.meter.tick(lowPower: false)
        XCTAssertFalse(c.meter.driving)
    }
}

extension PencilTests {
    @MainActor func testEditableMathGraphSurvivesBothBoardFormatsAndPDF() throws {
        let graph = MathGraph.market
        let frame = CGRect(x: 220, y: 230, width: 540, height: 360)
        let item = try graph.block(BoardBlock(kind: .image, frame: frame))
        XCTAssertTrue(item.valid)
        XCTAssertNotNil(item.data.flatMap { UIImage(data: $0) })
        let scene = Board(blocks: [item])
        let copy = try BoardStore.decode(BoardStore.encode(scene))
        XCTAssertEqual(copy.blocks.first?.mathGraph, graph)
        for chunked in [false, true] {
            let file = try WebBoard.export(copy, visible: .zero, forceVersion5: chunked)
            let decoded = try WebBoard.read(file, viewport: frame.size)
            XCTAssertEqual(decoded.blocks.first?.mathGraph, graph)
        }
        let pdf = GraphDrawing(graph: graph, size: frame.size).pdf()
        XCTAssertTrue(pdf.starts(with: Data("%PDF".utf8)))
        let newer = try GraphArchive(raw: Data(#"{"version":2,"future":true}"#.utf8))
        XCTAssertNil(newer.graph)
        XCTAssertThrowsError(try GraphArchive(raw: Data(#"{"version":1}"#.utf8)))
    }
}

extension PencilTests {
    @MainActor
    func testFormulaBitmapEraserAndPenReuseTheOriginalPad() throws {
        let pad = PKCanvasView()
        let point = PKStrokePoint(location: CGPoint(x: 20, y: 20), timeOffset: 0,
                                  size: CGSize(width: 3, height: 3), opacity: 1, force: 1, azimuth: 0, altitude: 1)
        let path = PKStrokePath(controlPoints: [point], creationDate: Date())
        pad.drawing = PKDrawing(strokes: [PKStroke(ink: PKInk(.pen, color: .black), path: path)])
        GraphFormulaPad.selectTool(on: pad, erasing: true)
        let eraser = try XCTUnwrap(pad.tool as? PKEraserTool)
        // PKCanvasView may bridge a width-configured bitmap tool back as
        // fixedWidthBitmap. Both erase locally, unlike the vector tool.
        XCTAssertTrue(eraser.eraserType == .fixedWidthBitmap || eraser.eraserType == .bitmap)
        XCTAssertEqual(eraser.width, PKEraserTool(.bitmap, width: 16).width, accuracy: 0.01)
        GraphFormulaPad.selectTool(on: pad, erasing: false)
        let pen = try XCTUnwrap(pad.tool as? PKInkingTool)
        XCTAssertEqual(pen.inkType, .pen)
        XCTAssertEqual(pen.width, 3.5)
        XCTAssertEqual(pad.drawing.strokes.count, 1)
    }

    @MainActor
    func testPlacedGraphUsesFullBackingThroughEveryZoomFrame() throws {
        let size = CGSize(width: 3200, height: 3430)
        var source = MathGraph()
        source.layers = [GraphLayer(kind: .formula, text: "x^2+y^2=9")]
        let block = try source.block(BoardBlock(kind: .image, frame: CGRect(origin: .zero, size: size)))
        let stored = try XCTUnwrap(block.mathGraph)
        let surface = BoardGraphImage.Surface(frame: block.frame)
        surface.display(stored, frameSize: size, dark: false)
        let original = try XCTUnwrap(surface.image)
        let backing = try XCTUnwrap(original.cgImage)
        XCTAssertEqual(max(backing.width, backing.height), 1400)
        let host = UIView()
        host.addSubview(surface)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        for zoom: CGFloat in [0.145, 0.15, 0.226, 0.3, 0.145] {
            host.bounds = CGRect(x: 0, y: 0, width: size.width * zoom, height: size.height * zoom)
            surface.center = CGPoint(x: host.bounds.midX, y: host.bounds.midY)
            surface.transform = CGAffineTransform(scaleX: zoom, y: zoom)
            surface.display(stored, frameSize: size, dark: false)
            XCTAssertTrue(surface.image === original)
            host.layoutIfNeeded()
            // Draw the first frame immediately. All four corners must be painted.
            let frame = UIGraphicsImageRenderer(size: host.bounds.size, format: format).image {
                host.layer.render(in: $0.cgContext)
            }
            let raster = try XCTUnwrap(frame.cgImage)
            for x in [12, raster.width - 13] {
                for y in [12, raster.height - 13] {
                    let pixel = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                        bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                    let corner = try XCTUnwrap(raster.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
                    pixel.draw(corner, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                    XCTAssertEqual(pixel.data?.load(fromByteOffset: 3, as: UInt8.self), 255)
                }
            }
        }
        surface.display(stored, frameSize: size, dark: true)
        XCTAssertFalse(surface.image === original)
        XCTAssertEqual(stored, source)
    }

    @MainActor
    func testLassoSketchModesPreserveSeparateTransformedInkAndEditableCircle() throws {
        let points = (0...96).map { i -> PKStrokePoint in
            let t = Double(i) * .pi / 48
            return PKStrokePoint(location: CGPoint(x: 200 + 80 * cos(t), y: 230 + 80 * sin(t)),
                timeOffset: Double(i) / 100, size: CGSize(width: 3, height: 3),
                opacity: 1, force: 1, azimuth: 0, altitude: 1)
        }
        let path = PKStrokePath(controlPoints: points, creationDate: Date())
        let first = PKStroke(ink: PKInk(.pen, color: .black), path: path)
        let second = PKStroke(ink: PKInk(.pen, color: .blue), path: path,
                              transform: CGAffineTransform(translationX: 190, y: 0), mask: nil)
        let ink = PKDrawing(strokes: [first, second])
        let graph = try XCTUnwrap(GraphSketch.selection(ink))
        let proposal = try GraphSketch.preview(graph, only: nil, count: nil)
        XCTAssertEqual(proposal.fits.map(\.shape), [.circle, .circle])
        XCTAssertLessThan(try XCTUnwrap(proposal.fits.first?.center).x, 0)
        XCTAssertGreaterThan(try XCTUnwrap(proposal.fits.last?.center).x, 0)
        let sampled = try GraphSketch.preview(graph, only: graph.layers[0].id, count: 24)
        XCTAssertEqual(sampled.fits.first?.layer.points.count, 24)
        XCTAssertEqual(sampled.graph.layers[1], graph.layers[1])
        XCTAssertEqual(ink.strokes.count, 2)
        let block = try proposal.graph.block(BoardBlock(kind: .image))
        XCTAssertEqual(try XCTUnwrap(block.mathGraph), proposal.graph)
    }

    func testGraphTutorKeepsEntireCurvesAndRespectsImplicitDomains() throws {
        var source = MathGraph()
        for count in [30, 128] {
            let points = (0..<count).map { GraphPoint(Double($0) / 5, Double($0)) }
            source.layers = [GraphLayer(kind: .spline, points: points)]
            let copy = try GraphProposal.read(GraphTutor.context(source), base: source).0
            XCTAssertEqual(copy.layers, source.layers)
        }
        XCTAssertLessThan(GraphTutor.instructions.utf16.count, 1490)
        let half = GraphLayer(kind: .formula, text: "x^2+y^2=9", lower: 0, upper: 3)
        let circle = try XCTUnwrap(GraphFunction(half, source))
        let view = GraphViewport(source, CGSize(width: 640, height: 480))
        XCTAssertFalse(circle.hitsContour(GraphPoint(-3, 0), in: view))
        XCTAssertTrue(circle.hitsContour(GraphPoint(3, 0), in: view))
    }

    func testGraphTutorProposalsRequireAnExplicitRequestAndValidPoints() throws {
        XCTAssertTrue(GraphTutor.requestsGraph("帮我把手绘的线拉直", continuing: false))
        XCTAssertTrue(GraphTutor.requestsGraph("按草稿画一个椭圆", continuing: false))
        XCTAssertTrue(GraphTutor.requestsGraph("draw a circle", continuing: false))
        XCTAssertFalse(GraphTutor.requestsGraph("不要画圆，解释一下", continuing: false))
        XCTAssertTrue(GraphTutor.requestsGraph("画供需曲线", continuing: false))
        XCTAssertTrue(GraphTutor.requestsGraph("plot y=x²", continuing: false))
        XCTAssertTrue(GraphTutor.requestsGraph("右移两个单位", continuing: true))
        XCTAssertFalse(GraphTutor.requestsGraph("不要画图，只解释函数", continuing: false))
        XCTAssertFalse(GraphTutor.requestsGraph("求函数的定义域", continuing: false))
        XCTAssertFalse(GraphTutor.requestsGraph("解释画布里的供需曲线", continuing: false))
        XCTAssertFalse(GraphTutor.requestsGraph("Don't plot y=2x, just explain it", continuing: false))
        var privateGraph = MathGraph()
        privateGraph.layers = [GraphLayer(kind: .formula, text: "y=k*x", hidden: true)]
        privateGraph.reconcile()
        XCTAssertFalse(GraphTutor.context(privateGraph).contains("k"))
        var geometry = MathGraph()
        geometry.layers = [GraphTriangle.make(geometry)]
        let copy = try GraphProposal.read(GraphTutor.context(geometry), base: MathGraph()).0
        XCTAssertEqual(GraphTriangle(copy.layers[0])?.area, 6)
        var market = MathGraph.market
        market.unitTax = 1.2
        let taxed = try GraphProposal.read(GraphTutor.context(market), base: MathGraph()).0
        XCTAssertEqual(taxed.unitTax, 1.2)
        let sample = #"{"axes":["Q","P"],"series":[{"name":"需求","equation":"P=10-Q"},{"name":"供给","equation":"P=Q"}]}"#
        let (draft, _) = try GraphProposal.read(sample, base: MathGraph())
        XCTAssertTrue(draft.valid && draft.guides)
        XCTAssertThrowsError(try GraphProposal.read(#"{"series":[{"kind":"line","points":[[1,0]]}]}"#, base: draft))
    }
}

extension PencilTests {
    @MainActor func testPinchDefersOnlyOneTierAndSettles() {
        XCTAssertEqual(InkTiles.tier(1.4, previous: 1, moving: true), 1)
        XCTAssertEqual(InkTiles.tier(1.4, previous: 1, moving: false), 2)
        XCTAssertEqual(InkTiles.tier(3, previous: 1, moving: true), 4)
        let tiles = InkTiles()
        tiles.trim()
        XCTAssertTrue(tiles.underPressure)
    }
}

extension PencilTests {
    func testOfflineGraphManualFallbackAndAmbiguity() async throws {
        let g = try await OfflineGraph.preview("y=x²\ny=2x",base:MathGraph())
        XCTAssertTrue(g.layers.allSatisfy { $0.color == GraphLayer.black })
        let colored = try await OfflineGraph.preview("y=9", base: g, color: 2)
        XCTAssertEqual(colored.layers.map(\.color), [GraphLayer.black, GraphLayer.black, 2])
        XCTAssertEqual(g.layers.count,2)
        do {
            _ = try await OfflineGraph.preview("画一条过原点的直线",base:MathGraph())
            XCTFail("Missing slope should require clarification")
        } catch let failure as GraphError {
            XCTAssertEqual(failure.reason, "请补充直线的斜率或另一个点。")
        }
        XCTAssertFalse(MetalInkResources.batch(3,enabled:true))
        XCTAssertFalse(MetalInkResources.batch(64,enabled:false))
        XCTAssertTrue(MetalInkResources.batch(64,enabled:true))
    }
}

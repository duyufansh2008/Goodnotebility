import PDFKit
import PencilKit
import UIKit
import XCTest
@testable import MilesWrite

extension PencilTests {
    @MainActor
    func testGraphCanBeSelectedEditedUndoneRedoneAndReopened() throws {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString).appending(path: "graph.mwpk")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let creator = makeBoard(url)
        let item = try MathGraph.market.block(BoardBlock(kind: .image, frame: .init(x: 0, y: 0, width: 560, height: 320)))
        creator.apply(item)
        creator.save()
        XCTAssertEqual(creator.status, .saved)
        // An insertion and an edit in the same run loop form one UndoManager group.
        // Select the saved object in a new editing session with its own undo stack.
        let editor = makeBoard(url)
        let placed = try XCTUnwrap(editor.blocks.first)
        XCTAssertEqual(placed.id, item.id)
        editor.selected = placed.id
        var graph = try XCTUnwrap(placed.mathGraph)
        let previous = graph.width
        graph.width = previous * 1.25
        editor.apply(try graph.block(placed), centerNew: false)
        XCTAssertEqual(editor.blocks.first?.mathGraph?.width, graph.width)
        editor.undo()
        XCTAssertEqual(editor.blocks.first?.mathGraph?.width, previous)
        editor.redo()
        editor.save()
        let reopened = makeBoard(url)
        XCTAssertEqual(reopened.blocks.map(\.id), [placed.id])
        XCTAssertEqual(reopened.blocks.first?.frame, placed.frame)
        XCTAssertEqual(reopened.blocks.first?.mathGraph, graph)
    }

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
    func testSystemSketchPreservesCoordinatesAndColor() throws {
        let view = GraphViewport(MathGraph(), CGSize(width: 400, height: 300))
        var stroke = mark(CGPoint(x: 14, y: 17), PKInk(.monoline, color: .black))
        stroke.transform = CGAffineTransform(translationX: 36, y: 10)
        let item = try XCTUnwrap(view.sketch(stroke, color: 2))
        XCTAssertEqual(item.points, [view.math(CGPoint(x: 50, y: 27)), view.math(CGPoint(x: 55, y: 27))])
        XCTAssertEqual(item.color, 2)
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

    func testImplicitHyperbolaKeepsOrderedBoundariesWithAndWithoutFill() throws {
        let graph = MathGraph()
        let view = GraphViewport(graph, CGSize(width: 160, height: 128))
        func paths(_ equation: String) throws -> (lines: [[GraphPoint]], fills: [[GraphPoint]]) {
            let curve = try XCTUnwrap(GraphFunction(GraphLayer(kind: .formula, text: equation), graph))
            var lines = [[GraphPoint]](), fills = [[GraphPoint]]()
            curve.contours(view) { points, shaded in
                if shaded { fills.append(points) } else { lines.append(points) }
            }
            return (lines, fills)
        }
        let line = try paths("x*y=1")
        let shaded = try paths("x*y<=1")
        XCTAssertFalse(line.lines.isEmpty)
        XCTAssertTrue(line.fills.isEmpty)
        XCTAssertEqual(line.lines, shaded.lines)
        XCTAssertTrue(line.lines.allSatisfy { $0.count == 2 })
        XCTAssertFalse(shaded.fills.isEmpty)
        XCTAssertTrue(shaded.fills.allSatisfy { (3...4).contains($0.count) })
        let pole = try paths("1/(x+y)=0")
        XCTAssertTrue(pole.lines.isEmpty)
        XCTAssertTrue(pole.fills.isEmpty)
    }

    func testGraphTutorKeepsEntireCurvesAndRespectsImplicitDomains() throws {
        var source = MathGraph()
        for count in [30, 128] {
            let points = (0..<count).map { GraphPoint(Double($0) / 5, Double($0)) }
            source.layers = [GraphLayer(kind: .spline, points: points)]
            let copy = try GraphProposal.read(GraphTutor.context(source), base: source).0
            XCTAssertEqual(copy.layers, source.layers)
        }
        for language in ["zh-Hans", "zh-Hant", "en"] {
            let graphPrompt = try TutorPrompts.text("native.graph", language: language)
            XCTAssertLessThan(graphPrompt.utf16.count, 1490, "Graph prompt in \(language)")
        }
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
    }
}

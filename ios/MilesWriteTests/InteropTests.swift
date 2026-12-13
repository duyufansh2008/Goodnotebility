import XCTest
import PencilKit
@testable import MilesWrite

final class InteropTests: XCTestCase {
    @MainActor
    func testTransferConservesPositionsTextSheetsAndInk() throws {
        let ink = [CGPoint(x: 101, y: 202), CGPoint(x: 120, y: 210), CGPoint(x: 132, y: 201)]
        let controls = ink.enumerated().map { i, p in
            PKStrokePoint(location: p, timeOffset: Double(i) / 120, size: CGSize(width: 3, height: 3),
                          opacity: 1, force: 0.6, azimuth: 1, altitude: .pi / 2)
        }
        let stroke = PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: controls, creationDate: Date()))
        let blocks = [BoardBlock(kind: .text, title: "文字", text: "几何 $x$"),
                      BoardBlock(kind: .sheet, title: "数据", rows: [["A", "2"], ["B", "3"]])]
        let start = Board(drawing: PKDrawing(strokes: [stroke]), zoom: 2, blocks: blocks)
        let frame = CGRect(x: -100, y: 55, width: 300, height: 200)
        let data = try WebBoard.export(start, visible: frame)
        // A synthetic cross-platform fixture only. No user documents leave this process.
        let fixture = URL.documentsDirectory.appending(path: "interop-fixture.mileswrite")
        try data.write(to: fixture, options: .atomic)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let view = try XCTUnwrap(json["view"] as? [String: Any])
        XCTAssertEqual(view["selectedPdf"] as? String, "", "Web readView requires the key even when there is no PDF")
        let copy = try WebBoard.read(data, viewport: CGSize(width: 600, height: 400))
        XCTAssertEqual(copy.drawing.strokes.count, 1)
        XCTAssertEqual(copy.blocks.first?.text, "几何 $x$")
        XCTAssertEqual(copy.blocks.last?.rows, blocks[1].rows)
        XCTAssertEqual(copy.zoom, 2)
        XCTAssertEqual(copy.center, CGPoint(x: 50, y: 155))
        XCTAssertEqual(try WebBoard.export(start, visible: frame), data)
        let local = try BoardStore.decode(BoardStore.encode(copy))
        XCTAssertEqual(local.blocks, copy.blocks)
        XCTAssertEqual(local.drawing.strokes.count, 1)
    }

    func testVersion5ReadAndRejectBrokenChunks() throws {
        let chunk = Data(##"[{"id":"a","tool":"text","x":-13,"y":200,"text":"hello","width":210,"size":18,"color":"#101012"}]"##.utf8)
        let header = try JSONSerialization.data(withJSONObject: ["sizes": [chunk.count]])
        let prefix = Data(("MilesWrite/5\n" + String(format: "%08d", header.count)).utf8)
        let data = prefix + header + chunk
        XCTAssertEqual(try WebBoard.read(data, viewport: .zero).blocks.first?.text, "hello")
        XCTAssertThrowsError(try WebBoard.read(data.dropLast(), viewport: .zero))
        XCTAssertThrowsError(try WebBoard.read(data + chunk, viewport: .zero))
    }

    func testShapeRecognition() {
        let samples = (0...15).map { i in
            InkSample(point: CGPoint(x: i * 9, y: i % 2), time: Double(i) / 120,
                      force: 0.5, altitude: 1, azimuth: 0, roll: 0)
        }
        var model = InkModel(zoom: 1, settings: ToolSettings(), instrument: .pen)
        model.update(samples)
        XCTAssertEqual(model.fittedShape()?.vertices.count, 2)
        XCTAssertNil(model.inkKnot())
    }

    @MainActor
    func testToolStateSurvivesWebRoundTrip() throws {
        var board = Board()
        board.tools.lastTool = "text"
        board.tools.textSize = 36
        board.tools.textColor = "#265ebb"
        board.tools.selectedPDF = "pages_2"
        board.tools.penColor = "#282828"
        let file = try WebBoard.export(board, visible: .zero)
        let saved = try WebBoard.read(file, viewport: .zero)
        XCTAssertEqual(saved.tools.selectedPDF, "pages_2")
        XCTAssertEqual(saved.tools.penColor, "#282828")
        XCTAssertEqual(saved.tools.lastTool, "text")
        XCTAssertEqual(saved.tools.textSize, 36)
        XCTAssertEqual(saved.tools.textColor, "#265ebb")
        board.tools.selectedPDF = "invalid/file"
        XCTAssertThrowsError(try WebBoard.export(board, visible: .zero))
    }
}

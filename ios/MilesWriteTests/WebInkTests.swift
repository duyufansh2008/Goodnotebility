import PencilKit
import XCTest
@testable import MilesWrite

final class WebInkTests: XCTestCase {
    typealias Object = [String: Any]

    private func sample(_ x: Int, _ y: Int) -> Object {
        ["x": x, "y": y, "p": 0.6, "alt": 1.5, "az": 0.3, "roll": 0, "t": x + y]
    }

    private func mark(_ id: String, eraser: Bool = false) -> Object {
        let points = eraser ? [sample(50, 10), sample(50, 90)] : [sample(0, 50), sample(100, 50)]
        return ["id": id, "tool": eraser ? "eraser" : "pencil", "size": eraser ? 30 : 4,
                "angle": 0, "points": points]
    }

    private func load(_ items: [Object]) throws -> Board {
        let root: Object = ["format": "miles-write", "version": 4, "strokes": items]
        return try WebBoard.read(JSONSerialization.data(withJSONObject: root), viewport: .zero)
    }

    @MainActor
    func testEarlierInkIsCutAndLaterInkSurvives() throws {
        let board = try load([mark("03"), mark("02", eraser: true), mark("01")])
        XCTAssertEqual(board.drawing.strokes.count, 2)
        let first = try XCTUnwrap(board.drawing.strokes.first)
        let mask = try XCTUnwrap(first.mask)
        XCTAssertTrue(mask.contains(CGPoint(x: 10, y: 50)))
        XCTAssertFalse(mask.contains(CGPoint(x: 50, y: 50)))
        XCTAssertNil(board.drawing.strokes.last?.mask)
        let onlyCut = try load([mark("01"), mark("02", eraser: true)])
        let data = try WebBoard.export(onlyCut, visible: .zero)
        let copy = try WebBoard.read(data, viewport: .zero)
        XCTAssertEqual(copy.drawing.strokes.count, 2)
        for stroke in copy.drawing.strokes {
            let xs = stroke.path.map { $0.location.x }
            XCTAssertTrue(xs.allSatisfy { $0 < 42 } || xs.allSatisfy { $0 > 58 })
        }
        XCTAssertEqual(try WebBoard.export(onlyCut, visible: .zero), data)
    }

    func testMovedStrokeRetainsOnlyBakedAndLaterCuts() throws {
        var moved = mark("01")
        moved["afterEraser"] = "02"
        let baked: Object = ["size": 10, "points": [sample(20, 50)]]
        moved["erasures"] = [baked]
        let board = try load([mark("02", eraser: true), moved])
        let mask = try XCTUnwrap(board.drawing.strokes.first?.mask)
        XCTAssertFalse(mask.contains(CGPoint(x: 20, y: 50)))
        XCTAssertTrue(mask.contains(CGPoint(x: 50, y: 50)))
        var orphan = moved
        orphan["book"] = ["id": "missing", "x": 0, "y": 0, "scale": 1, "rotation": 0, "page": 1] as Object
        XCTAssertThrowsError(try load([orphan]))
    }

    func testHeldShapeUsesFittedGeometry() throws {
        var rect = mark("A")
        rect["shape"] = ["kind": "rectangle", "x": 100, "y": 100,
                         "rx": 20, "ry": 30, "angle": 0] as Object
        let stroke = try XCTUnwrap(load([rect]).drawing.strokes.first)
        XCTAssertEqual(stroke.path.first?.location, CGPoint(x: 80, y: 70))
        XCTAssertTrue(stroke.path.contains { $0.location == CGPoint(x: 120, y: 130) })
    }
}

extension WebInkTests {
    @MainActor
    func testPageInkUsesLocalCoordinatesAndRejectsInvalidReferences() throws {
        let rect = CGRect(x: 0, y: 0, width: 320, height: 480)
        let pdf = UIGraphicsPDFRenderer(bounds: rect).pdfData { context in
            context.beginPage()
            context.beginPage()
        }
        let block = BoardBlock(id: "paper", kind: .pdf, title: "paper.pdf", frame: rect, data: pdf)
        let data = try WebBoard.export(Board(blocks: [block]), visible: rect)
        let file = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? Object)
        let items = try XCTUnwrap(file["strokes"] as? [Object])
        var ink = mark("01")
        var anchor: Object = ["id": "paper", "page": 2, "x": -20, "y": 10, "rotation": 0, "scale": 1]
        ink["book"] = anchor
        let board = try load(items + [ink, mark("02", eraser: true)])
        XCTAssertTrue(board.drawing.strokes.isEmpty)
        XCTAssertNil(board.blocks.first?.pageInk?[0])
        let strokes = try PKDrawing(data: XCTUnwrap(board.blocks.first?.pageInk?[1])).strokes
        let annotation = try XCTUnwrap(strokes.first)
        XCTAssertNil(annotation.mask)
        let first = try XCTUnwrap(annotation.path.first).location.applying(annotation.transform)
        XCTAssertEqual(first.x, 10, accuracy: 0.01)
        XCTAssertEqual(first.y, 20, accuracy: 0.01)
        let copy = try WebBoard.read(WebBoard.export(board, visible: rect), viewport: rect.size)
        XCTAssertNotNil(copy.blocks.first?.pageInk?[1])
        anchor["page"] = 3
        ink["book"] = anchor
        XCTAssertThrowsError(try load(items + [ink]))
    }
}

extension WebInkTests {
    @MainActor
    func testSnapshotCollectsLiveInkOnFrontmostPDFOnly() throws {
        let rect = CGRect(x: 0, y: 0, width: 320, height: 480)
        let data = UIGraphicsPDFRenderer(bounds: rect).pdfData { renderer in
            renderer.beginPage()
            renderer.beginPage()
        }
        let back = BoardBlock(id: "back", kind: .pdf, frame: rect, data: data)
        let front = BoardBlock(id: "front", kind: .pdf, frame: rect, data: data, page: 1)
        var original = try load([mark("line")])
        original.blocks = [back, front]
        let file = try WebBoard.export(original, visible: rect, forceVersion5: true)
        XCTAssertEqual(original.drawing.strokes.count, 1)
        XCTAssertNil(original.blocks[1].pageInk)
        let snapshot = try WebBoard.read(file, viewport: rect.size)
        XCTAssertTrue(snapshot.drawing.strokes.isEmpty)
        XCTAssertNil(snapshot.blocks[0].pageInk)
        XCTAssertNil(snapshot.blocks[1].pageInk?[0])
        let ink = try PKDrawing(data: XCTUnwrap(snapshot.blocks[1].pageInk?[1]))
        XCTAssertEqual(ink.strokes.count, 1)
        XCTAssertEqual(ink.bounds.midX, original.drawing.bounds.midX, accuracy: 1)
        XCTAssertEqual(ink.bounds.midY, original.drawing.bounds.midY, accuracy: 1)
    }
}

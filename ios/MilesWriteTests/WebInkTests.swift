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

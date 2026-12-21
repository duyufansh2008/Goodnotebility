import XCTest
import PencilKit
import UIKit
@testable import MilesWrite

extension BoardTests {
    func testClampAtBoardEdges() {
        let board = Board(zoom: 0.25, center: CGPoint(x: -500, y: 9000))
        XCTAssertEqual(board.offset(in: CGSize(width: 800, height: 600)), CGPoint(x: 0, y: 1448))
    }

    @MainActor
    func testPencilPanAndFingerOptIn() {
        let controller = openBoard()
        controller.setFingerDrawing(false)
        XCTAssertEqual(controller.canvas.drawingPolicy, .pencilOnly)
        XCTAssertEqual(controller.canvas.panGestureRecognizer.minimumNumberOfTouches, 1)
        controller.setFingerDrawing(true)
        XCTAssertEqual(controller.canvas.drawingPolicy, .anyInput)
        XCTAssertEqual(controller.canvas.panGestureRecognizer.minimumNumberOfTouches, 2)
    }

    @MainActor
    func testHistoryKeepsEditsAndRedoAfterReplacingDrawing() throws {
        let controller = CanvasController(store: store)
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        controller.view.layoutIfNeeded()
        controller.restore()
        controller.replaceInk(sample())
        XCTAssertEqual(controller.canvas.drawing.strokes.count, 1)
        controller.undo()
        XCTAssertTrue(controller.canvas.drawing.strokes.isEmpty)
        controller.redo()
        XCTAssertEqual(controller.canvas.drawing.strokes.count, 1)
        controller.undo()
        controller.apply(BoardBlock(kind: .text, frame: CGRect(x: 0, y: 0, width: 180, height: 64), text: "test"))
        XCTAssertFalse(try XCTUnwrap(controller.undoManager).canRedo)
        controller.undo()
        XCTAssertTrue(controller.blocks.isEmpty)
        controller.redo()
        XCTAssertEqual(controller.blocks.first?.text, "test")
        controller.save()
    }

    @MainActor
    func testOptionalInkGroupTable() throws {
        var board = Board(drawing: sample())
        let old = try BoardStore.encode(board)
        XCTAssertTrue(try BoardStore.decode(old).inkGroups.isEmpty)
        board.inkGroups = ["1000.005": UUID().uuidString]
        XCTAssertEqual(try BoardStore.decode(BoardStore.encode(board)).inkGroups, board.inkGroups)
    }

    func testInkLayoutAndMathPreserveInput() throws {
        let original = sample()
        var second = sample().strokes[0]
        second.transform = CGAffineTransform(translationX: 25, y: 60)
        let ink = PKDrawing(strokes: original.strokes + [second])
        let output = InkArrangement(ink, groups: [:]).arranged(.lines, factor: 1)
        XCTAssertEqual(output.strokes[0].renderBounds.minX, output.strokes[1].renderBounds.minX, accuracy: 0.01)
        XCTAssertEqual(output.strokes.map(\.groupKey), ink.strokes.map(\.groupKey))
        XCTAssertEqual(ink.strokes[1].transform.tx, 25)
        XCTAssertEqual(InkMath.latex("√(x−1)"), "\\sqrt{x-1}")
        XCTAssertEqual(InkMath.latex("a/b"), "\\frac{a}{b}")
        let points = InkMath.curve("f(x)=\\sqrt{x+1}")
        XCTAssertEqual(points.count, 241)
        XCTAssertEqual(points.dropFirst(120).first ?? nil, 1)
        XCTAssertTrue(InkMath.curve("x+alert(1)").isEmpty)
    }

    func testGraphPowerBindsBeforeUnarySignWithoutChangingSpreadsheets() {
        let values = InkMath.curve("y=-x^2")
        XCTAssertEqual(values.count, 241)
        XCTAssertEqual(values.dropFirst(160).first ?? nil, -4)
        XCTAssertEqual(SheetFormula.curveValue("(-2)^2"), 4)
        XCTAssertEqual(SheetFormula.curveValue("2^-2"), 0.25)
        XCTAssertEqual(SheetFormula.curveValue("2^3^2"), 512)
        XCTAssertEqual(SheetFormula.arithmetic("-2^2"), 4)
    }

    func testSpacedAndTabularLayoutKeepSeparatedGroupMembersTogether() {
        let left = sample().strokes[0]
        var right = sample().strokes[0]
        right.transform = CGAffineTransform(translationX: 150, y: 0)
        let group = [left.groupKey: "one"].merging([right.groupKey: "one"]) { old, _ in old }
        let layout = InkArrangement(PKDrawing(strokes: [left, right]), groups: group)
        for mode in [InkArrangement.Mode.spacing, .table] {
            let result = layout.arranged(mode, factor: 2).strokes
            XCTAssertEqual(result[1].transform.tx - result[0].transform.tx, 150, accuracy: 0.01)
        }
    }

    func testQuickFormulaUsesFormalGraphExpression() throws {
        let curve = InkMath.curve("y=sin(x)")
        XCTAssertEqual(curve.count, 241)
        let graph = try XCTUnwrap(GraphFunction(GraphLayer(kind: .formula, text: "y=sin(x)"), MathGraph()))
        XCTAssertEqual(try XCTUnwrap(curve[140]), graph.eval(1), accuracy: 1e-9)
        XCTAssertNil(InkMath.curve("y=1/x")[120])
        XCTAssertNil(InkMath.curve("y=sqrt(x)")[100])
        XCTAssertTrue(InkMath.curve("x^2+y^2=4").isEmpty)
    }
}

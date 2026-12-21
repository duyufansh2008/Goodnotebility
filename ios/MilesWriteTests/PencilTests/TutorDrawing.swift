import Combine
import PDFKit
import PencilKit
import UIKit
import XCTest
@testable import MilesWrite

extension PencilTests {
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

    @MainActor
    func testTutorPlanUsesNativeInkAndPreservesLaterPencilWork() throws {
        let center = CGPoint(x:520,y:480)
        let initial = mark(center,PKInk(.pen,color:.black))
        var board = Board(drawing:PKDrawing(strokes:[initial]),center:center)
        let focus = try XCTUnwrap(TutorFocus(board.drawing))
        var planner = TutorPlanner(base:board,focus:focus,catalog:TutorCatalog([]),capture:nil,
            previous:nil,source:nil,alphabet:[:],accent:"#FF1122")
        let steps = [TutorStep(action:.highlight,target:"selection"),
                     TutorStep(action:.circle,target:"row:1",brush:"fountain"),
                     TutorStep(action:.handwriting,target:"new",brush:"pencil",value:"x=2")]
        let plan = try planner.build(id:UUID(),steps:steps,seed:MathGraph(),revise:false)
        let preview = try plan.result(board,count:2)
        XCTAssertEqual(preview.drawing.strokes[1].ink.inkType,.marker)
        XCTAssertEqual(preview.drawing.strokes[2].ink.inkType,.fountainPen)
        let applied = try plan.result(board,count:3)
        XCTAssertEqual(applied.drawing.strokes.last?.ink.inkType,.pencil)
        let receipt = TutorReceipt(before:board,after:applied,parts:plan.parts)
        var later = applied
        let extra = mark(CGPoint(x:610,y:800),PKInk(.pen,color:.purple))
        later.drawing = PKDrawing(strokes:later.drawing.strokes + [extra])
        let restored = try receipt.restoring(later)
        XCTAssertEqual(restored.drawing.strokes.map(\.groupKey),[initial.groupKey,extra.groupKey])
        board.drawing = PKDrawing(strokes:[extra])
        XCTAssertThrowsError(try plan.result(board,count:3))
        XCTAssertThrowsError(try receipt.restoring(board))
    }

    @MainActor
    func testTutorIllustrationSharedSpaceAndPageOrder() throws {
        var planner = TutorPlanner(base:Board.notebook(),focus:nil,catalog:TutorCatalog([]),capture:nil,
            previous:nil,source:nil,alphabet:[:],accent:"#2255FF")
        let plan = try planner.build(id:UUID(),steps:[
            TutorStep(action:.newPage,target:"new"),
            TutorStep(action:.rectangle,target:"new",box:[0,0,300,200]),
            TutorStep(action:.arrow,target:"new",box:[350,0,300,200])
        ],seed:MathGraph(),revise:false)
        XCTAssertEqual(plan.parts.last?.page?.sheets.count,2)
        XCTAssertEqual(plan.parts[1].bounds.midY,plan.parts[2].bounds.midY,accuracy:3)
        XCTAssertGreaterThan(plan.parts[2].bounds.minX,plan.parts[1].bounds.maxX)
        XCTAssertNotNil(GraphTutor.literal("请画出 y=x²"))
        XCTAssertNil(GraphTutor.literal("不要画 y=x²"))
        XCTAssertNil(GraphTutor.literal("画 y=x² 并右移两格"))
    }

    @MainActor
    func testTutorUsesSignedWorldCoordinatesOnlyOnInfiniteBoards() throws {
        let point = CGPoint(x:-900,y:-760)
        let original = mark(point,PKInk(.pen,color:.black))
        let board = Board(drawing:PKDrawing(strokes:[original]),center:point)
        let focus = try XCTUnwrap(TutorFocus(board.drawing))
        var planner = TutorPlanner(base:board,focus:focus,catalog:TutorCatalog([]),capture:nil,
                                   previous:nil,source:nil,alphabet:[:],accent:"#3344DD")
        let draft = try planner.build(id:UUID(),steps:[
            TutorStep(action:.circle,target:"selection"),
            TutorStep(action:.move,target:"selection",value:"[-100,-80]"),
            TutorStep(action:.text,target:"new",value:"Notes")
        ],seed:MathGraph(),revise:false)
        XCTAssertTrue(draft.parts.allSatisfy { $0.bounds.maxX < 0 && $0.bounds.maxY < 0 })
        let applied = try draft.result(board,count:3)
        XCTAssertEqual(applied.drawing.strokes[0].renderBounds.midX, original.renderBounds.midX-100,accuracy:0.25)
        XCTAssertEqual(applied.drawing.strokes[0].renderBounds.midY, original.renderBounds.midY-80,accuracy:0.25)
        let restored = try TutorReceipt(before:board,after:applied,parts:draft.parts).restoring(applied)
        XCTAssertTrue(BoardStore.hasPrefix(restored.drawing.strokes,board.drawing))
        XCTAssertTrue(restored.blocks.isEmpty)

        for (scene,region) in [(Board.notebook(), CGRect(x:-120,y:-50,width:80,height:32)),
                               (Board(), CGRect(x:-1e8,y:0,width:80,height:32)),
                               (Board(), CGRect(x:0,y:1e8,width:80,height:32))] {
            var invalid = TutorPlanner(base:scene,focus:nil,catalog:TutorCatalog([]),capture:region,
                                       previous:nil,source:nil,alphabet:[:],accent:"#3344DD")
            XCTAssertThrowsError(try invalid.build(id:UUID(),steps:[
                TutorStep(action:.text,target:"view",box:[0,0,1000,1000],value:"x")
            ],seed:MathGraph(),revise:false))
        }
    }

    @MainActor
    func testHandoutPublishesOnceAndBecomesDurableOnlyAfterSave() throws {
        let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let c = makeBoard(path)
        let first = try Tutor.textBlock("First"), second = try Tutor.textBlock("Second")
        var counts: [Int] = []
        let observation = c.$blocks.dropFirst().sink { counts.append($0.count) }
        defer { observation.cancel() }
        c.undoManager?.removeAllActions()
        try c.addHandout([first, second], beside: nil)
        let receipt = try XCTUnwrap(c.lastNotebookEdit)
        XCTAssertEqual(counts, [2])
        XCTAssertEqual(c.blocks.map(\.id), [first.id, second.id])
        XCTAssertFalse(c.lastNotebookEditIsDurable)
        XCTAssertFalse(c.mayReload)
        c.save()
        XCTAssertTrue(c.lastNotebookEditIsDurable)
        XCTAssertEqual(try BoardStore(url: path).load().blocks, c.blocks)
        c.undo()
        XCTAssertTrue(c.blocks.isEmpty)
        XCTAssertEqual(c.lastNotebookEdit?.id, receipt.id)
        XCTAssertEqual(c.lastNotebookEdit?.revision, receipt.revision + 1)
        XCTAssertFalse(c.lastNotebookEditIsDurable)
        c.redo()
        XCTAssertEqual(c.blocks.map(\.id), [first.id, second.id])
        XCTAssertEqual(c.lastNotebookEdit?.id, receipt.id)
        XCTAssertEqual(counts, [2, 0, 2])
    }

    @MainActor
    func testInvalidLateObjectOrStaleRemovalCannotLeaveInkBehind() throws {
        let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let c = makeBoard(path)
        let first = try Tutor.textBlock("first")
        c.change(first.id, to: first)
        c.save()
        c.undoManager?.removeAllActions()
        let stroke = mark(CGPoint(x: 70, y: 80), PKInk(.pen, color: .red))
        let ok = try Tutor.textBlock("valid")
        var invalid = try Tutor.textBlock("invalid")
        invalid.id = "../bad"
        var stale = first
        stale.text = "no longer exact"
        XCTAssertThrowsError(try c.applyNotebookEdit(removing: first, adding: [ok, invalid], appending: [stroke]))
        XCTAssertThrowsError(try c.applyNotebookEdit(removing: stale, adding: [ok], appending: [stroke]))
        XCTAssertThrowsError(try c.applyNotebookEdit(adding: [ok, first], appending: [stroke]))
        XCTAssertEqual(c.blocks, [first])
        XCTAssertTrue(c.drawing.strokes.isEmpty)
        XCTAssertNil(c.lastNotebookEdit)
        XCTAssertEqual(c.status, .saved)
        XCTAssertFalse(c.undoManager?.canUndo == true)
    }

    @MainActor
    func testCompoundEditPromotesAndUndoesTheExactReserveSheetWithInk() throws {
        let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let store = BoardStore(url: path)
        _ = try store.save(Board.notebook())
        let c = makeBoard(path)
        let original = try XCTUnwrap(c.pages)
        let anchor = CGPoint(x: 95, y: original.frame(1).minY + 90)
        var text = try Tutor.textBlock("annotation")
        text.center(at: anchor)
        let stroke = mark(anchor, PKInk(.pen, color: .red))
        c.undoManager?.removeAllActions()
        try c.applyNotebookEdit(adding: [text], appending: [stroke])
        let promoted = try XCTUnwrap(c.pages)
        XCTAssertEqual(promoted.sheets.count, original.sheets.count + 1)
        c.undo()
        XCTAssertEqual(c.pages, original)
        XCTAssertTrue(c.blocks.isEmpty)
        XCTAssertTrue(c.drawing.strokes.isEmpty)
        c.redo()
        XCTAssertEqual(c.pages, promoted)
        XCTAssertEqual(c.blocks.map(\.id), [text.id])
        XCTAssertEqual(c.drawing.strokes.count, 1)
    }
}

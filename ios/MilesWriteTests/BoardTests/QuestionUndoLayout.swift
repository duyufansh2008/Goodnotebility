import PencilKit
import XCTest
@testable import MilesWrite

extension BoardTests {
    @MainActor
    func testQuestionUndoRestoresFilteredFaceInPlaceWithInkAndExistingOverlap() throws {
        store.practiceLayout = true
        let item = TutorMistake(id: UUID(), book: UUID(), bounds: nil, prompt: "2 + 9", reason: "", solution: "11")
        let face = BoardBlock(id: item.faceID, kind: .text,
                              frame: CGRect(x: 3850, y: 3960, width: 480, height: 280), rotation: .pi / 9)
        let note = BoardBlock(kind: .text, frame: CGRect(x: 3880, y: 4000, width: 100, height: 60), text: "units")
        let center = CGPoint(x: face.frame.midX, y: face.frame.midY)
        let ink = sample()
        XCTAssertTrue(face.frame.contains(ink.bounds))
        XCTAssertTrue(face.canvasBounds.intersects(note.canvasBounds))
        try store.save(Board(drawing: ink, blocks: [face, note]))
        let editor = openBoard()
        XCTAssertTrue(editor.ready)
        editor.displayQuestions([item], matching: [])
        XCTAssertNil(editor.hit(center))
        let prior = try XCTUnwrap(QuestionLayout.Placement(cardID: item.id, blocks: editor.blocks))
        editor.displayQuestions([], matching: [])
        XCTAssertEqual(editor.blocks, [note])
        editor.save()
        XCTAssertEqual(editor.status, .saved)
        XCTAssertEqual(try store.load().blocks, [note])

        editor.displayQuestions([item], matching: [], restoring: prior)
        XCTAssertEqual(editor.blocks, [face, note])
        XCTAssertNil(editor.hit(center), "Undo should not change the active filter")
        editor.filterQuestions([item.faceID])
        XCTAssertEqual(editor.hit(center), face)
        editor.save()
        XCTAssertEqual(editor.status, .saved)
        let reopened = try store.load()
        XCTAssertEqual(reopened.blocks, [face, note])
        XCTAssertEqual(reopened.drawing.strokes.count, 1)
        XCTAssertEqual(reopened.drawing.bounds.midX, ink.bounds.midX, accuracy: 0.1)
        XCTAssertEqual(reopened.drawing.bounds.midY, ink.bounds.midY, accuracy: 0.1)
    }

    @MainActor
    func testQuestionUndoAvoidsNewHiddenOccupantAndNeverMovesAnExistingFace() throws {
        store.practiceLayout = true
        let editor = openBoard()
        XCTAssertTrue(editor.ready)
        let old = TutorMistake(id: UUID(), book: UUID(), bounds: nil, prompt: "9 − 4", reason: "", solution: "5")
        let new = TutorMistake(id: UUID(), book: old.book, bounds: nil, prompt: "3 × 7", reason: "", solution: "21")
        editor.displayQuestions([old], matching: nil)
        let position = try XCTUnwrap(editor.blocks.first?.frame)
        let prior = try XCTUnwrap(QuestionLayout.Placement(cardID: old.id, blocks: editor.blocks))
        editor.displayQuestions([], matching: nil)
        XCTAssertNil(QuestionLayout.Placement(cardID: old.id, blocks: editor.blocks))
        editor.displayQuestions([new], matching: [])
        let occupied = try XCTUnwrap(editor.blocks.first)
        XCTAssertEqual(occupied.frame, position)
        editor.displayQuestions([old, new], matching: [old.faceID], restoring: prior)
        let restored = try XCTUnwrap(editor.blocks.first { $0.id == old.faceID })
        XCTAssertFalse(restored.canvasBounds.intersects(occupied.canvasBounds))
        XCTAssertEqual(editor.blocks, [occupied, restored])
        editor.displayQuestions([old], matching: nil, restoring: prior)
        XCTAssertEqual(editor.blocks, [restored], "A stale undo must not reposition a face already in the layout")
        editor.save()
        XCTAssertEqual(editor.status, .saved)
        XCTAssertEqual(try store.load().blocks, [restored])
    }
}

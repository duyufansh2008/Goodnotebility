import PencilKit
import XCTest
@testable import MilesWrite

extension PencilTests {
    @MainActor
    func testTutorUndoReturnsWithItsConversationAndRestoresTheCommittedContent() throws {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let canvas = makeBoard(url)
        let original = mark(CGPoint(x: 4096, y: 4096), PKInk(.pen, color: .black),
                            date: Date(timeIntervalSinceReferenceDate: 500_000_000))
        let text = try Tutor.textBlock("原文 · Study notes")
        canvas.setContents([text], drawing: PKDrawing(strokes: [original]))
        let before = canvas.scene
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let objectBytes = try encoder.encode(before.blocks)
        let turn = TutorTurn(question: "highlight", answer: "here", sources: [], output: nil)
        let chat = TutorThread(turns: [turn])
        let conversations = TutorConversations()
        conversations.select(chat)
        let scope = TutorHistoryTicket.Scope(generation: 1, workspace: "mine", book: UUID(), board: "board")
        let owner = TutorUndo.Owner(scope: scope, canvas: "first", thread: chat.id)
        let stroke = mark(CGPoint(x: 4090, y: 4100), PKInk(.marker, color: .yellow))
        let note = try Tutor.textBlock("Answer")
        let parts = [TutorPart(step: TutorStep(action: .highlight, target: "selection"), ink: [stroke]),
                     TutorPart(step: TutorStep(action: .text, target: "new"), objects: [note])]
        let draft = TutorDraft(id: turn.id, original: before, parts: parts)
        let edit = try canvas.applyTutor(draft, count: 2, owner: owner)
        XCTAssertEqual(canvas.blocks, [text, note])
        XCTAssertEqual(canvas.drawing.strokes.count, 2)
        XCTAssertTrue(canvas.history.canUndo)

        conversations.select(TutorThread())
        XCTAssertNil(canvas.tutorUndo.edit(for: owner, in: conversations.current))
        XCTAssertThrowsError(try canvas.undoTutor(edit.id, owner: owner, thread: conversations.current))
        conversations.select(TutorThread(id: chat.id))
        XCTAssertNil(canvas.tutorUndo.edit(for: owner, in: conversations.current))
        var renamed = chat
        renamed.customTitle = "Review"
        renamed.turns.append(TutorTurn(question: "why?", answer: "because", sources: [], output: nil))
        conversations.select(renamed)
        let returned = try XCTUnwrap(canvas.tutorUndo.edit(for: owner, in: conversations.current))
        XCTAssertEqual(returned.id, edit.id)
        let other = TutorHistoryTicket.Scope(generation: 2, workspace: scope.workspace, book: scope.book, board: scope.board)
        for stale in [TutorUndo.Owner(scope: other, canvas: owner.canvas, thread: owner.thread),
                      TutorUndo.Owner(scope: scope, canvas: "replacement", thread: owner.thread)] {
            XCTAssertNil(canvas.tutorUndo.edit(for: stale, in: renamed))
            XCTAssertThrowsError(try canvas.undoTutor(edit.id, owner: stale, thread: renamed))
        }
        XCTAssertThrowsError(try canvas.undoTutor(UUID(), owner: owner, thread: renamed))
        XCTAssertEqual(canvas.blocks, [text, note])
        XCTAssertEqual(canvas.drawing.strokes.count, 2)

        try canvas.undoTutor(returned.id, owner: owner, thread: conversations.current)
        let restored = canvas.scene
        XCTAssertEqual(try encoder.encode(restored.blocks), objectBytes)
        XCTAssertEqual(restored.pages, before.pages)
        XCTAssertEqual(restored.inkGroups, before.inkGroups)
        XCTAssertEqual(restored.drawing.strokes.count, before.drawing.strokes.count)
        XCTAssertTrue(BoardStore.hasPrefix(restored.drawing.strokes, before.drawing))
        XCTAssertNil(canvas.tutorUndo.edit(for: owner, in: conversations.current))
        XCTAssertThrowsError(try canvas.undoTutor(edit.id, owner: owner, thread: renamed))
        canvas.save()
        let reopened = try BoardStore(url: url).load()
        XCTAssertEqual(try encoder.encode(reopened.blocks), objectBytes)
        XCTAssertEqual(reopened.drawing.strokes.count, before.drawing.strokes.count)
        XCTAssertEqual(reopened.drawing.strokes.first?.groupKey, original.groupKey)
    }

    @MainActor
    func testTutorUndoRefusesConflictingEditsAndPreservesLaterHandwriting() throws {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let canvas = makeBoard(url)
        let turn = TutorTurn(question: "write", answer: "answer", sources: [], output: nil)
        let thread = TutorThread(turns: [turn])
        let scope = TutorHistoryTicket.Scope(generation: 1, workspace: "mine", book: UUID(), board: "board")
        let owner = TutorUndo.Owner(scope: scope, canvas: "first", thread: thread.id)
        let object = try Tutor.textBlock("Answer")
        let part = TutorPart(step: TutorStep(action: .text, target: "new"), objects: [object])
        let draft = TutorDraft(id: turn.id, original: canvas.scene, parts: [part])
        let edit = try canvas.applyTutor(draft, count: 1, owner: owner)
        var revised = object
        revised.text = "Student correction"
        canvas.apply(revised)
        canvas.instrument = .pen
        XCTAssertThrowsError(try canvas.undoTutor(edit.id, owner: owner, thread: thread)) { error in
            XCTAssertEqual(error.localizedDescription, String(localized: "笔记已有其他修改，无法单独撤销这次助教操作。可用画布的撤销按钮按顺序撤销。", table: "Assistant"))
        }
        XCTAssertEqual(canvas.blocks, [revised])
        XCTAssertEqual(canvas.tutorUndo.edit(for: owner, in: thread)?.id, edit.id)
        canvas.apply(object)
        canvas.instrument = .pen
        let later = mark(CGPoint(x: 4096, y: 4096), PKInk(.pen, color: .purple))
        canvas.install(PKDrawing(strokes: [later]))
        try canvas.undoTutor(edit.id, owner: owner, thread: thread)
        XCTAssertTrue(canvas.blocks.isEmpty)
        XCTAssertEqual(canvas.drawing.strokes.map(\.groupKey), [later.groupKey])
    }
}

import UIKit
import XCTest
@testable import MilesWrite

extension BoardTests {
    @MainActor
    private func withTypingWindow(_ initial: Board, _ check: @MainActor (CanvasController) throws -> Void) throws {
        try store.save(initial)
        let board = openBoard()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let prior = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = board
        window.makeKeyAndVisible()
        defer { window.isHidden = true; prior?.makeKey() }
        window.layoutIfNeeded()
        XCTAssertTrue(board.ready)
        board.instrument = .text
        try check(board)
    }

    @MainActor
    private func dispatchTypingEscape(_ editor: UITextView) throws {
        XCTAssertTrue(editor.isFirstResponder)
        let command = try XCTUnwrap(editor.keyCommands?.first {
            $0.input == UIKeyCommand.inputEscape && $0.modifierFlags.isEmpty
        })
        let action = try XCTUnwrap(command.action)
        XCTAssertTrue(UIApplication.shared.sendAction(action, to: nil, from: command, for: nil))
    }

    @MainActor
    func testCanvasEscapePreservesCompositionAndCommitsOneUndoableEdit() throws {
        let original = BoardBlock(kind: .text, title: "课堂", frame: CGRect(x: 4016, y: 4016, width: 340, height: 120),
                                  text: "原文")
        try withTypingWindow(Board(blocks: [original])) { board in
            board.beginCanvasText(original, existing: true)
            let editor = try XCTUnwrap(board.textEditor)
            let prefix = "原文，已输入"
            editor.text = prefix
            editor.delegate?.textViewDidChange?(editor)
            editor.selectedRange = NSRange(location: prefix.utf16.count, length: 0)
            editor.setMarkedText("pin", selectedRange: NSRange(location: 3, length: 0))
            @MainActor func checkComposition() throws {
                XCTAssertTrue(board.textEditor === editor && editor.isFirstResponder)
                XCTAssertEqual(editor.text, prefix + "pin")
                let range = try XCTUnwrap(editor.markedTextRange)
                XCTAssertEqual(editor.text(in: range), "pin")
                XCTAssertFalse(board.undoManager?.canUndo ?? true)
            }
            try checkComposition()
            try dispatchTypingEscape(editor)
            try checkComposition()
            XCTAssertFalse(editor.accessibilityPerformEscape())
            try checkComposition()
            board.save()
            XCTAssertEqual(try store.load().blocks.map(\.text), [prefix])
            try checkComposition()

            editor.setMarkedText("拼", selectedRange: NSRange(location: 1, length: 0))
            editor.unmarkText()
            board.finishCanvasText()
            board.save()
            let edited = try XCTUnwrap(store.load().blocks.first)
            XCTAssertEqual(edited.id, original.id)
            XCTAssertEqual(edited.text, prefix + "拼")
            board.undo()
            board.save()
            XCTAssertEqual(try store.load().blocks, [original])
            board.redo()
            board.save()
            XCTAssertEqual(try store.load().blocks, [edited])
        }
    }

    @MainActor
    func testOnlyTheCurrentUnmarkedEditorCanCancelACheckpointedDraft() throws {
        try withTypingWindow(Board()) { board in
            board.beginCanvasText(at: board.boardCenter)
            let retired = try XCTUnwrap(board.textEditor)
            retired.text = "第一次"
            retired.delegate?.textViewDidChange?(retired)
            board.save()
            XCTAssertEqual(try store.load().blocks.map(\.text), ["第一次"])
            try dispatchTypingEscape(retired)
            XCTAssertNil(board.textEditor)
            board.save()
            XCTAssertTrue(try store.load().blocks.isEmpty)

            board.beginCanvasText(at: board.boardCenter)
            let active = try XCTUnwrap(board.textEditor)
            active.text = "第二次"
            active.delegate?.textViewDidChange?(active)
            board.save()
            XCTAssertEqual(try store.load().blocks.map(\.text), ["第二次"])
            XCTAssertFalse(retired.accessibilityPerformEscape())
            XCTAssertTrue(board.textEditor === active && active.isFirstResponder)
            XCTAssertEqual(active.text, "第二次")
            XCTAssertTrue(active.accessibilityPerformEscape())
            XCTAssertNil(board.textEditor)
            board.save()
            XCTAssertTrue(try store.load().blocks.isEmpty)
            XCTAssertFalse(board.undoManager?.canUndo ?? true)
        }
    }
}

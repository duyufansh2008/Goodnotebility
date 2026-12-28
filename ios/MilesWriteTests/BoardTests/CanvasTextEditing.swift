import XCTest
import PencilKit
import UIKit
@testable import MilesWrite

@MainActor private final class FirstTextFocusLoss: NSObject {
    private(set) var delivered = false

    @objc func began(_ notification: Notification) {
        guard !delivered, let input = notification.object as? UITextView else { return }
        delivered = true
        input.delegate?.textViewDidEndEditing?(input)
    }
}

extension BoardTests {
    @MainActor
    private func canvasEditor(in board: CanvasController, window: UIWindow) throws -> UITextView {
        // The real UIKit editor is the child of the board's per-session undo host.
        // Do not search other windows, fall back to a different text input, or accept duplicates.
        let matches = board.view.subviews.flatMap(\.subviews).compactMap { $0 as? UITextView }
            .filter { $0.accessibilityIdentifier == "canvas-editor" }
        let input = try XCTUnwrap(matches.count == 1 ? matches.first : nil, "Expected one inline canvas editor.")
        let host = try XCTUnwrap(input.superview)
        XCTAssertTrue(host.superview === board.view)
        XCTAssertTrue(board.view.window === window && input.window === window)
        return input
    }

    @MainActor
    func testNativeCommandUndoAndRedoStayInTheActiveInlineEditor() async throws {
        try store.save(Board.notebook())
        let board = openBoard()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let prior = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = board
        window.makeKeyAndVisible()
        defer { window.isHidden = true; prior?.makeKey() }
        window.layoutIfNeeded()
        board.instrument = .text
        let page = try XCTUnwrap(board.pages).frame(0)
        board.beginCanvasText(at: CGPoint(x: page.midX, y: page.midY))
        let input = try canvasEditor(in: board, window: window)
        let editorHistory = try XCTUnwrap(input.undoManager)
        let notebook = try XCTUnwrap(board.undoManager)
        XCTAssertFalse(editorHistory === notebook)
        XCTAssertTrue(input.isFirstResponder)
        let original = input.text
        input.insertText("x")
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { done.resume() }
        }
        XCTAssertEqual(input.text, "x")
        XCTAssertTrue(editorHistory.canUndo)
        func dispatch(_ modifiers: UIKeyModifierFlags) throws {
            let command = try XCTUnwrap(input.keyCommands?.first {
                $0.input == "z" && $0.modifierFlags == modifiers && $0.wantsPriorityOverSystemBehavior
            })
            // Nil target starts at the current responder, exactly as a keyboard action does.
            let action = try XCTUnwrap(command.action)
            XCTAssertTrue(UIApplication.shared.sendAction(action, to: nil, from: command, for: nil))
            XCTAssertTrue(input.isFirstResponder)
            XCTAssertFalse(notebook.canUndo || notebook.canRedo)
        }
        try dispatch(.command)
        XCTAssertEqual(input.text, original)
        XCTAssertTrue(editorHistory.canRedo)
        try dispatch([.command, .shift])
        XCTAssertEqual(input.text, "x")
        board.finishCanvasText()
        XCTAssertEqual(board.blocks.map(\.text), ["x"])
        board.undo()
        XCTAssertTrue(board.blocks.isEmpty)
    }

    @MainActor
    func testCanvasTypingCheckpointsOneBlockAndOneUndo() throws {
        let board = openBoard()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let prior = scene.windows.first(where: { $0.isKeyWindow })
        let window = UIWindow(windowScene: scene)
        window.rootViewController = board
        window.makeKeyAndVisible()
        defer { window.isHidden = true; prior?.makeKey() }
        window.layoutIfNeeded()
        let p = board.boardCenter
        let notebookUndo = try XCTUnwrap(board.undoManager)
        let windowUndo = try XCTUnwrap(window.undoManager)
        board.instrument = .text
        func editor() throws -> UITextView {
            let input = try canvasEditor(in: board, window: window)
            let editingUndo = try XCTUnwrap(input.undoManager)
            XCTAssertFalse(editingUndo === notebookUndo)
            XCTAssertFalse(editingUndo === windowUndo)
            return input
        }
        func type(_ text: String, into input: UITextView) {
            input.text = text
            input.delegate?.textViewDidChange?(input)
        }
        board.beginCanvasText(at: p)
        board.finishCanvasText()
        XCTAssertTrue(board.blocks.isEmpty)
        board.beginCanvasText(at: p)
        let input = try editor()
        XCTAssertTrue(input.isFirstResponder)
        XCTAssertFalse(board.canvas.canBecomeFirstResponder)
        board.viewDidAppear(false)
        XCTAssertTrue(input.isFirstResponder)
        let firstEditingUndo = try XCTUnwrap(input.undoManager)
        type("第一行", into: input)
        board.save() // a synchronous navigation/save checkpoint need not dismiss the keyboard
        let first = try XCTUnwrap(store.load().blocks.first)
        XCTAssertEqual(first.text, "第一行")
        type("第一行\nsecond", into: input)
        XCTAssertFalse(notebookUndo.canUndo, "Editing and checkpointing must not add a notebook undo before committing.")
        board.instrument = .pen
        board.save()
        let saved = try XCTUnwrap(store.load().blocks.first)
        XCTAssertEqual(saved.id, first.id)
        XCTAssertEqual(saved.text, "第一行\nsecond")
        XCTAssertFalse(board.typingOnCanvas)
        board.undo()
        XCTAssertTrue(board.blocks.isEmpty)
        board.redo()
        XCTAssertEqual(board.blocks.first, saved)
        board.beginCanvasText(saved, existing: true)
        let reopened = try editor()
        XCTAssertTrue(reopened.isFirstResponder)
        XCTAssertFalse(try XCTUnwrap(reopened.undoManager) === firstEditingUndo)
        XCTAssertTrue(board.undoManager === notebookUndo)
        type("temporary", into: reopened)
        board.save()
        board.finishCanvasText(cancel: true)
        board.save()
        XCTAssertEqual(try store.load().blocks.first, saved)
        board.undo() // Escape, even after a durable checkpoint, did not consume an undo slot.
        XCTAssertTrue(board.blocks.isEmpty)
        board.redo()
        XCTAssertEqual(board.blocks.first, saved)
    }

    @MainActor
    func testCanvasTypingPresentationOnlyUsesReadableInkAndSeparatesDockedKeyboard() {
        let dark = Paper.dark.background
        let light = Paper(pattern: .blank, tone: .white).background
        let savedInk = UIColor(inkHex: "#282828")
        XCTAssertTrue(CanvasController.canvasTypingInk(savedInk, on: dark).isEqual(UIColor.white))
        XCTAssertTrue(CanvasController.canvasTypingInk(.white, on: light).isEqual(UIColor.black))
        XCTAssertTrue(CanvasController.canvasTypingInk(savedInk, on: light).isEqual(savedInk))
        let viewport = CGRect(x: 0, y: 0, width: 800, height: 700)
        let dock = CGRect(x: 0, y: 500, width: 800, height: 200)
        XCTAssertEqual(CanvasController.canvasHorizontalCaretOffset(CGRect(x: -32, y: 200, width: 2, height: 24), in: viewport), -42)
        XCTAssertEqual(CanvasController.canvasHorizontalCaretOffset(CGRect(x: 820, y: 200, width: 2, height: 24), in: viewport), 32)
        XCTAssertEqual(CanvasController.canvasHorizontalCaretOffset(CGRect(x: 400, y: 200, width: 2, height: 24), in: viewport), 0)
        let offscreen = CGRect(x: 98, y: 850, width: 1, height: 24)
        XCTAssertEqual(CanvasController.canvasCaretOffset(offscreen, in: viewport, keyboard: dock, docked: true), 384)
        XCTAssertEqual(CanvasController.canvasCaretOffset(offscreen, in: viewport, keyboard: nil, docked: false), 184)
        let aboveViewport = CGRect(x: 210, y: -160, width: 2, height: 24)
        XCTAssertEqual(CanvasController.canvasCaretOffset(aboveViewport, in: viewport, keyboard: nil, docked: false), -170)
        XCTAssertEqual(CanvasController.canvasCaretOffset(aboveViewport, in: viewport, keyboard: dock, docked: true), -170)
        let floating = CGRect(x: 180, y: 400, width: 250, height: 160)
        XCTAssertEqual(CanvasController.canvasCaretOffset(CGRect(x: 20, y: 430, width: 2, height: 24), in: viewport,
                                                          keyboard: floating, docked: false), 0)
        XCTAssertEqual(CanvasController.canvasCaretOffset(CGRect(x: 210, y: 430, width: 2, height: 24), in: viewport,
                                                          keyboard: floating, docked: false), 64)
        XCTAssertEqual(CanvasController.canvasCaretOffset(CGRect(x: 210, y: 530, width: 2, height: 24), in: viewport,
                                                          keyboard: floating, docked: false), -40)
    }

    @MainActor
    func testTextTapTakesPriorityOnlyOverSingleCanvasTaps() throws {
        try store.save(Board.notebook())
        let board = openBoard()
        board.instrument = .text
        let content = UIView()
        board.canvas.addSubview(content)
        let tap = UITapGestureRecognizer()
        content.addGestureRecognizer(tap)
        let text = board.typeTap
        XCTAssertTrue(board.gestureRecognizer(text, shouldBeRequiredToFailBy: tap))
        XCTAssertFalse(board.gestureRecognizer(text, shouldRecognizeSimultaneouslyWith: tap))
        XCTAssertFalse(board.gestureRecognizer(tap, shouldBeRequiredToFailBy: text))
        XCTAssertFalse(board.gestureRecognizer(text, shouldBeRequiredToFailBy: board.canvas.panGestureRecognizer))
        XCTAssertFalse(board.gestureRecognizer(text, shouldBeRequiredToFailBy: board.pinch))
        XCTAssertTrue(board.gestureRecognizer(text, shouldRecognizeSimultaneouslyWith: board.pinch))
        tap.numberOfTapsRequired = 2
        XCTAssertFalse(board.gestureRecognizer(text, shouldBeRequiredToFailBy: tap))
        tap.numberOfTapsRequired = 1
        tap.numberOfTouchesRequired = 2
        XCTAssertFalse(board.gestureRecognizer(text, shouldBeRequiredToFailBy: tap))
        tap.numberOfTouchesRequired = 1
        board.view.addGestureRecognizer(tap)
        XCTAssertFalse(board.gestureRecognizer(text, shouldBeRequiredToFailBy: tap))
        board.canvas.addGestureRecognizer(tap)
        XCTAssertTrue(board.gestureRecognizer(text, shouldBeRequiredToFailBy: tap))
        board.instrument = .pen
        XCTAssertFalse(board.gestureRecognizer(text, shouldBeRequiredToFailBy: tap))
    }

    @MainActor
    func testCanvasTextStartupRecoveryIsConsumedOnlyOnceBeforeKeyboardOrInput() {
        var startup = CanvasTextFocusStartup()
        let now = ContinuousClock.now
        XCTAssertNil(startup.consumeEarlyLoss(empty: true, at: now))

        startup.request()
        XCTAssertTrue(startup.returned(at: now))
        let loss = now.advanced(by: .milliseconds(920))
        let handoff = startup.consumeEarlyLoss(empty: true, at: loss)
        XCTAssertEqual(handoff, loss.advanced(by: .seconds(2)))
        XCTAssertTrue(handoff.map { now.advanced(by: .milliseconds(1500)) < $0 } == true)
        XCTAssertNil(startup.consumeEarlyLoss(empty: true, at: loss))

        startup.request()
        XCTAssertTrue(startup.returned(at: now))
        startup.settle() // a visible keyboard or a change reached the active editor
        XCTAssertNil(startup.consumeEarlyLoss(empty: true, at: now))

        startup.request()
        XCTAssertTrue(startup.returned(at: now))
        XCTAssertNil(startup.consumeEarlyLoss(empty: false, at: now))
        XCTAssertNil(startup.consumeEarlyLoss(empty: true, at: now))

        startup.request()
        XCTAssertTrue(startup.returned(at: now))
        XCTAssertNil(startup.consumeEarlyLoss(empty: true, at: now.advanced(by: .seconds(1))))
    }

    @MainActor
    func testSynchronousFocusLossCannotBeRearmedWhenTheNativeRequestReturns() {
        let now = ContinuousClock.now
        var startup = CanvasTextFocusStartup()
        startup.request()
        XCTAssertEqual(startup.consumeEarlyLoss(empty: true, at: now), now.advanced(by: .seconds(2)))
        XCTAssertFalse(startup.returned(at: now))
        XCTAssertNil(startup.consumeEarlyLoss(empty: true, at: now))

        startup.request()
        startup.settle()
        XCTAssertTrue(startup.returned(at: now))
        XCTAssertNil(startup.consumeEarlyLoss(empty: true, at: now))

        startup.request()
        XCTAssertNil(startup.consumeEarlyLoss(empty: false, at: now))
        XCTAssertTrue(startup.returned(at: now))
        XCTAssertNil(startup.consumeEarlyLoss(empty: true, at: now))
    }

    @MainActor
    func testCanvasTextFocusWaitsForTheViewUpdateAndCannotReopenAnEndedDraft() async throws {
        try store.save(Board.notebook())
        let board = openBoard()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let prior = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = board
        window.makeKeyAndVisible()
        defer { window.isHidden = true; prior?.makeKey() }
        window.layoutIfNeeded()
        board.instrument = .text
        let page = try XCTUnwrap(board.pages).frame(0)
        let point = CGPoint(x: page.midX, y: page.midY)
        func editor() throws -> UITextView {
            try canvasEditor(in: board, window: window)
        }
        func afterViewUpdate() async {
            await withCheckedContinuation { (next: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.async { next.resume() }
            }
        }

        board.beginCanvasText(at: point, afterViewUpdate: true)
        let opened = try editor()
        XCTAssertFalse(opened.isFirstResponder)
        await afterViewUpdate()
        XCTAssertTrue(opened.isFirstResponder)
        XCTAssertNotNil(opened.window)
        board.finishCanvasText()

        board.beginCanvasText(at: point, afterViewUpdate: true)
        let left = try editor()
        board.instrument = .pen
        await afterViewUpdate()
        XCTAssertFalse(left.isFirstResponder)
        XCTAssertNil(left.superview)
        XCTAssertFalse(board.typingOnCanvas)
        XCTAssertTrue(board.blocks.isEmpty)
        XCTAssertFalse(board.undoManager?.canUndo ?? true)

        // A native control in the same window may intentionally take focus.
        // The canvas must not regain it or save an empty object.
        board.instrument = .text
        board.beginCanvasText(at: point, afterViewUpdate: true)
        let relinquished = try editor()
        await afterViewUpdate()
        XCTAssertTrue(relinquished.isFirstResponder)
        let field = UITextField(frame: CGRect(x: 16, y: 16, width: 120, height: 44))
        board.view.addSubview(field)
        XCTAssertTrue(field.becomeFirstResponder())
        await afterViewUpdate()
        XCTAssertTrue(field.isFirstResponder)
        XCTAssertFalse(board.typingOnCanvas)
        XCTAssertNil(relinquished.superview)
        XCTAssertTrue(board.blocks.isEmpty)
        field.resignFirstResponder()
        field.removeFromSuperview()

        board.beginCanvasText(at: point, afterViewUpdate: true)
        let written = try editor()
        await afterViewUpdate()
        XCTAssertTrue(written.isFirstResponder)
        written.text = "保留这段"
        written.delegate?.textViewDidChange?(written)
        XCTAssertTrue(written.resignFirstResponder())
        await afterViewUpdate()
        XCTAssertFalse(board.typingOnCanvas)
        XCTAssertFalse(written.isFirstResponder)
        XCTAssertEqual(board.blocks.map(\.text), ["保留这段"])
    }

    @MainActor
    func testCanvasTextRetriesOneEarlyUIKitFocusLossButHonorsItsOwnDismissButton() async throws {
        try store.save(Board.notebook())
        let board = openBoard()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let prior = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = board
        window.makeKeyAndVisible()
        defer { window.isHidden = true; prior?.makeKey() }
        window.layoutIfNeeded()
        board.instrument = .text
        let page = try XCTUnwrap(board.pages).frame(0)

        func nextViewUpdate() async {
            await withCheckedContinuation { (next: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.async { next.resume() }
            }
        }

        func beginWithoutSoftwareKeyboard() throws -> (UITextView, UIButton) {
            board.beginCanvasText(at: CGPoint(x: page.midX, y: page.midY), afterViewUpdate: true)
            let input = try canvasEditor(in: board, window: window)
            let accessory = try XCTUnwrap(input.inputAccessoryView)
            let button = try XCTUnwrap(accessory.subviews.flatMap(\.subviews).compactMap { $0 as? UIButton }
                .first { $0.accessibilityIdentifier == "rich-keyboard.chevron.compact.down" })
            // Model hardware input without a docked keyboard or suggestions.
            // UIKit still owns the actual responder session and delegate.
            input.inputView = UIView(frame: .zero)
            input.inputAccessoryView = nil
            input.inputAssistantItem.leadingBarButtonGroups = []
            input.inputAssistantItem.trailingBarButtonGroups = []
            return (input, button)
        }

        // Inject the delegate end synchronously during the native request.
        // Keep the actual editor mounted and verify that a later, intentional
        // resignation cannot spend the same recovery permit again.
        let (early, _) = try beginWithoutSoftwareKeyboard()
        let observer = FirstTextFocusLoss()
        NotificationCenter.default.addObserver(observer, selector: #selector(FirstTextFocusLoss.began(_:)),
            name: UITextView.textDidBeginEditingNotification, object: early)
        await nextViewUpdate()
        NotificationCenter.default.removeObserver(observer)
        XCTAssertTrue(observer.delivered)
        await nextViewUpdate()
        XCTAssertTrue(early.isFirstResponder)
        XCTAssertTrue(try canvasEditor(in: board, window: window) === early)
        XCTAssertTrue(early.resignFirstResponder())
        await nextViewUpdate()
        XCTAssertFalse(early.isFirstResponder)
        XCTAssertFalse(board.typingOnCanvas)

        let (lost, _) = try beginWithoutSoftwareKeyboard()
        await nextViewUpdate()
        XCTAssertTrue(lost.isFirstResponder)
        XCTAssertTrue(lost.resignFirstResponder())
        await nextViewUpdate()
        XCTAssertTrue(lost.isFirstResponder)
        XCTAssertTrue(lost.resignFirstResponder())
        await nextViewUpdate()
        XCTAssertFalse(lost.isFirstResponder)
        XCTAssertNil(lost.superview)
        XCTAssertFalse(board.typingOnCanvas)

        let (interrupted, _) = try beginWithoutSoftwareKeyboard()
        await nextViewUpdate()
        XCTAssertTrue(interrupted.isFirstResponder)
        XCTAssertFalse(board.canvas.becomeFirstResponder())
        await nextViewUpdate()
        XCTAssertTrue(interrupted.isFirstResponder)
        board.finishCanvasText()

        let (yielding, _) = try beginWithoutSoftwareKeyboard()
        await nextViewUpdate()
        XCTAssertTrue(yielding.isFirstResponder)
        let embedded = UITextField(frame: CGRect(x: 16, y: 16, width: 120, height: 44))
        board.canvas.addSubview(embedded)
        XCTAssertTrue(embedded.becomeFirstResponder())
        await nextViewUpdate()
        XCTAssertTrue(embedded.isFirstResponder)
        XCTAssertFalse(board.typingOnCanvas)
        embedded.resignFirstResponder()
        embedded.removeFromSuperview()

        let (dismissed, button) = try beginWithoutSoftwareKeyboard()
        await nextViewUpdate()
        XCTAssertTrue(dismissed.isFirstResponder)
        button.sendActions(for: .touchUpInside)
        await nextViewUpdate()
        XCTAssertFalse(dismissed.isFirstResponder)
        XCTAssertNil(dismissed.superview)
        XCTAssertFalse(board.typingOnCanvas)
        XCTAssertTrue(board.blocks.isEmpty)
        XCTAssertFalse(board.undoManager?.canUndo ?? true)
    }

    @MainActor
    func testCanvasTypingCanScrollOriginalMarkdownSourceWithoutChangingBlock() async throws {
        let raw = "[Open](https://example.com/" + String(repeating: "long-path/", count: 80) + ")"
        let block = BoardBlock(kind: .text, frame: CGRect(x: 4040, y: 3980, width: 120, height: 35), text: raw)
        try store.save(Board(blocks: [block]))
        let board = openBoard()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let prior = scene.windows.first(where: { $0.isKeyWindow })
        let window = UIWindow(windowScene: scene)
        window.rootViewController = board
        window.makeKeyAndVisible()
        defer { window.isHidden = true; prior?.makeKey() }
        window.layoutIfNeeded()
        board.beginCanvasText(block, existing: true)
        let input = try canvasEditor(in: board, window: window)
        XCTAssertEqual(input.text, raw)
        XCTAssertTrue(input.isEditable)
        XCTAssertTrue(input.isFirstResponder)
        XCTAssertTrue(input.isScrollEnabled)

        // Cover a controller appearance that completes after editing begins.
        // The canvas must not reclaim the keyboard from the embedded editor.
        board.viewDidAppear(false)
        XCTAssertTrue(input.isFirstResponder)
        XCTAssertTrue(board.typingOnCanvas)

        @MainActor
        func selectCaret(at location: Int) async throws -> CGFloat {
            let selection = NSRange(location: location, length: 0)
            input.selectedRange = selection
            // Programmatic selection doesn't have to call the delegate on
            // every UIKit version. Deliver it and drain the queued app reveal.
            input.delegate?.textViewDidChangeSelection?(input)
            await withCheckedContinuation { (next: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.async { next.resume() }
            }
            // A main-queue turn drains the app reveal, but keyboard and TextKit
            // layout can still be pending. Observe only, never scroll for the app.
            var rect = CGRect.zero
            try await waitForTestState("caret at UTF-16 offset \(location)", within: .seconds(1), every: .milliseconds(16),
                observed: "caret=\(rect), bounds=\(input.bounds), focused=\(input.isFirstResponder)") {
                guard input.isFirstResponder, input.selectedRange == selection, let pending = input.selectedTextRange
                    else { return true } // The following assertions diagnose lost selection immediately.
                rect = input.caretRect(for: pending.end)
                let center = CGPoint(x: rect.midX, y: rect.midY)
                return !rect.isEmpty && input.bounds.insetBy(dx: -1, dy: -1).contains(center)
            }
            XCTAssertTrue(input.isFirstResponder)
            XCTAssertEqual(input.selectedRange, selection)
            let range = try XCTUnwrap(input.selectedTextRange)
            let caret = input.caretRect(for: range.end)
            XCTAssertFalse(caret.isEmpty)
            XCTAssertTrue(input.bounds.insetBy(dx: -1, dy: -1).contains(CGPoint(x: caret.midX, y: caret.midY)))
            return input.contentOffset.y
        }
        let start = try await selectCaret(at: 0)
        let end = try await selectCaret(at: raw.utf16.count)
        XCTAssertGreaterThan(end, start, "The original source must scroll inside the editor, not only pan the canvas.")
        XCTAssertTrue(input.isFirstResponder)
        board.finishCanvasText()
        board.save()
        XCTAssertEqual(try store.load().blocks, [block])
        XCTAssertFalse(board.undoManager?.canUndo ?? true)
    }

    @MainActor
    func testCanvasTypingSettlesBeforeContextActionAndDoesNotReviveClearedText() throws {
        let board = openBoard()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let prior = scene.windows.first(where: { $0.isKeyWindow })
        let window = UIWindow(windowScene: scene)
        window.rootViewController = board
        window.makeKeyAndVisible()
        defer { window.isHidden = true; prior?.makeKey() }
        window.layoutIfNeeded()
        let initial = BoardBlock(kind: .text, title: "Heading", text: "old", color: "#282828")
        board.apply(initial)
        func edit(_ value: String) throws {
            let block = try XCTUnwrap(board.blocks.first)
            board.beginCanvasText(block, existing: true)
            let input = try canvasEditor(in: board, window: window)
            input.text = value
            input.delegate?.textViewDidChange?(input)
        }
        try edit("new before any checkpoint")
        let current = try XCTUnwrap(board.canvasBlockForAction(initial.id))
        XCTAssertEqual(current.text, "new before any checkpoint")
        XCTAssertEqual(current.color, initial.color)
        board.save()
        XCTAssertEqual(try store.load().blocks.first?.color, initial.color)
        try edit("")
        XCTAssertNil(board.canvasBlockForAction(initial.id))
        XCTAssertTrue(board.blocks.isEmpty)
    }

    @MainActor
    func testCanvasTypingReservePromotionRollsBackOnlyForItsOwnEmptyPage() throws {
        try store.save(Board.notebook())
        let board = openBoard()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let prior = scene.windows.first(where: { $0.isKeyWindow })
        let window = UIWindow(windowScene: scene)
        window.rootViewController = board
        window.makeKeyAndVisible()
        defer { window.isHidden = true; prior?.makeKey() }
        window.layoutIfNeeded()
        let original = try XCTUnwrap(board.pages)
        let virtual = original.frame(original.sheets.count)
        let p = CGPoint(x: virtual.midX, y: virtual.midY)
        board.instrument = .text
        func typeAndCheckpoint() throws {
            board.beginCanvasText(at: p)
            let input = try canvasEditor(in: board, window: window)
            input.text = "临时文字"
            input.delegate?.textViewDidChange?(input)
            board.save()
            XCTAssertEqual(try store.load().pages?.sheets.count, original.sheets.count + 1)
        }
        try typeAndCheckpoint()
        board.finishCanvasText(cancel: true)
        board.save()
        XCTAssertEqual(try store.load().pages, original)
        XCTAssertTrue(try store.load().blocks.isEmpty)

        try typeAndCheckpoint()
        let extra = BoardBlock(kind: .text, frame: CGRect(x: virtual.minX + 24, y: virtual.minY + 24,
                                                          width: 240, height: 40), text: "Different object")
        board.change(extra.id, to: extra)
        board.finishCanvasText(cancel: true)
        board.save()
        XCTAssertEqual(try store.load().pages?.sheets.count, original.sheets.count + 1)
        XCTAssertEqual(try store.load().blocks.map(\.id), [extra.id])
    }
}

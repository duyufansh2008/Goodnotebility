import PencilKit
import SwiftUI

// Give UIKit's text view its normal undo lookup in a responder scope that
// ends before the canvas controller's notebook history. A new inline session
// gets a new fallback manager; the view never replaces UIKit's own manager.
@MainActor private final class CanvasTypingUndoHost: UIView {
    private let sessionHistory = UndoManager()
    override var undoManager: UndoManager? { sessionHistory }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        // The transparent overlay must never swallow paper or Pencil touches.
        let result = super.hitTest(point, with: event)
        return result === self ? nil : result
    }
}

// The editor stays over the same paper, not in a separate window or sheet.
// Its document-space bounds use the same world transform as BlockLayer.
@MainActor private final class CanvasTypingView: UITextView {
    var escape: (() -> Bool)?
    override var keyCommands: [UIKeyCommand]? {
        let undo = UIKeyCommand(input: "z", modifierFlags: .command, action: #selector(undoTyping))
        let redo = UIKeyCommand(input: "z", modifierFlags: [.command, .shift], action: #selector(redoTyping))
        undo.wantsPriorityOverSystemBehavior = true
        redo.wantsPriorityOverSystemBehavior = true
        let escape = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(cancelTyping))
        return [undo, redo, escape] + (super.keyCommands ?? [])
    }
    @objc private func undoTyping() {
        guard isFirstResponder, markedTextRange == nil, let manager = undoManager, manager.canUndo else { return }
        manager.undo()
    }
    @objc private func redoTyping() {
        guard isFirstResponder, markedTextRange == nil, let manager = undoManager, manager.canRedo else { return }
        manager.redo()
    }
    @objc private func cancelTyping() { _ = escape?() }
    override func accessibilityPerformEscape() -> Bool { escape?() ?? false }
}

private struct CanvasTextPromotion {
    let index: Int
    let sheet: NotePages.Sheet
}

/// A newly mounted empty field may lose native focus before the input
/// system establishes its first keyboard layout. Only one unclaimed
/// handoff is recoverable; deliberate exits do not use this permit.
struct CanvasTextFocusStartup {
    private enum Phase {
        case idle, requesting, eligible(until: ContinuousClock.Instant), handingOff
    }
    private var phase = Phase.idle

    mutating func request() { phase = .requesting }

    // UIKit can end editing inside becomeFirstResponder(). A consumed loss or
    // an already settled keyboard must not be armed again when it returns.
    mutating func returned(at now: ContinuousClock.Instant = ContinuousClock.now) -> Bool {
        switch phase {
        case .handingOff: return false
        case .requesting: phase = .eligible(until: now.advanced(by: .seconds(1)))
        default: break
        }
        return true
    }

    mutating func settle() { phase = .idle }

    mutating func consumeEarlyLoss(empty: Bool, at now: ContinuousClock.Instant = ContinuousClock.now)
        -> ContinuousClock.Instant? {
        let previous = phase
        settle()
        guard empty else { return nil }
        switch previous {
        case .requesting: break
        case .eligible(let deadline) where now < deadline: break
        default: return nil
        }
        phase = .handingOff
        // Eligibility is measured when UIKit reports the loss. A cold keyboard
        // can keep the main queue busy past that deadline before the next turn.
        // Only this already-consumed handoff gets a separate bounded lifetime.
        return now.advanced(by: .seconds(2))
    }
}

@MainActor fileprivate final class CanvasTextResponderProbe: NSObject {
    weak var responder: UIResponder?
}

extension UIResponder {
    @objc fileprivate func milesWriteCanvasCurrentResponder(_ probe: CanvasTextResponderProbe) {
        probe.responder = self
    }
}

@MainActor final class CanvasTextSession {
    let seed: BoardBlock
    fileprivate let original: BoardBlock?
    fileprivate let editor = CanvasTypingView()
    fileprivate let undoHost = CanvasTypingUndoHost()
    fileprivate let rich = NativeRichEditor.Coordinator(text: .constant(""))
    fileprivate var draft: BoardBlock
    fileprivate var checkpoint: Task<Void, Never>?
    fileprivate var styledSize: CGFloat?
    fileprivate var editorInk = UIColor.black
    fileprivate(set) var keyboardPadding: CGFloat = 0
    fileprivate var focusStartup = CanvasTextFocusStartup()
    fileprivate weak var startupWindow: UIWindow?
    fileprivate var revealPending = false
    fileprivate var lastSelection: NSRange?
    fileprivate var seedSourceOverflows = false
    fileprivate var usesSeedEditor = true
    fileprivate var seedMinimumHeight: CGFloat = 0
    fileprivate var promotion: CanvasTextPromotion?
    var hasChanges: Bool { draft.text != (original?.text ?? "") }
    init(_ block: BoardBlock, existing: Bool) {
        seed = block
        original = existing ? block : nil
        draft = block
    }
}

extension CanvasController {
    #if DEBUG && targetEnvironment(simulator)
    // An opt-in UI test may read the sequence after a failed first tap.
    // No text, notebook identifiers or touch coordinates are recorded.
    func traceTextFocus(_ event: StaticString) {
        guard ProcessInfo.processInfo.environment["MW_UI_TEXT_FOCUS"] == "1" else { return }
        let previous = canvas.accessibilityLabel ?? ""
        guard previous.count < 320 else { return }
        canvas.accessibilityLabel = previous + " " + String(describing: event)
    }
    #endif

    // Toolbar actions capture only an ID. Calling after finalizing retains
    // uncheckpointed typing and returns nil if the user erased the whole item.
    func canvasBlockForAction(_ id: String) -> BoardBlock? {
        finishCanvasText()
        return blocks.first { $0.id == id }
    }

    func beginCanvasText(at point: CGPoint, afterViewUpdate: Bool = false) {
        guard ready else { return }
        if let item = hit(point), item.kind == .text {
            beginCanvasText(item, existing: true, caretAt: point, afterViewUpdate: afterViewUpdate)
            return
        }
        let page = pages.map { $0.frame($0.index(point.y)) }
        guard page?.contains(point) != false else { return }
        guard blocks.count < 10_000 else { issue = String(localized: "页数或对象数量超过上限。", table: "Canvas"); return }
        let width = min(page?.width ?? 544, max(96, min(544, (page?.maxX ?? visible.maxX) - point.x)))
        let size = tools.textSize ?? 20
        let height = max(32, ceil(UIFont.systemFont(ofSize: size).lineHeight) + 12)
        var frame = CGRect(x: point.x - 6, y: point.y - 6, width: width, height: height)
        if let page {
            frame.origin.x = max(page.minX, min(frame.minX, page.maxX - width))
            frame.origin.y = max(page.minY, min(frame.minY, page.maxY - height))
        }
        beginCanvasText(BoardBlock(kind: .text, title: "文字", frame: frame,
                                   color: tools.textColor ?? "#282828", size: size), existing: false,
                        afterViewUpdate: afterViewUpdate)
    }

    func beginCanvasText(_ requested: BoardBlock, existing: Bool, caretAt point: CGPoint? = nil,
                         afterViewUpdate: Bool = false) {
        guard ready, !inkBusy, requested.kind == .text else { return }
        if inlineText?.seed.id == requested.id { return }
        finishCanvasText()
        guard let block = existing ? blocks.first(where: { $0.id == requested.id }) : requested,
              block.kind == .text, block.valid, questionCard(block.id) == nil else { return }
        stopSurface()
        let s = CanvasTextSession(block, existing: existing)
        s.editorInk = Self.canvasTypingInk(block.color.tutorColor ?? .black,
                                         on: paper.background.resolvedColor(with: background.paperTraits))
        let input = s.editor
        input.isOpaque = false
        input.backgroundColor = .clear
        input.isScrollEnabled = false
        input.contentInsetAdjustmentBehavior = .never
        input.textContainerInset = UIEdgeInsets(top: 6, left: 6, bottom: 6, right: 6)
        input.textContainer.lineFragmentPadding = 0
        input.smartQuotesType = .no
        input.smartDashesType = .no
        input.smartInsertDeleteType = .no
        input.accessibilityIdentifier = "canvas-editor"
        input.accessibilityLabel = String(localized: "编辑画布文字", table: "Canvas")
        input.delegate = s.rich
        input.text = block.text
        s.rich.decorate(input, size: block.size, color: s.editorInk)
        s.styledSize = block.size
        if existing {
            // The saved height describes rendered text (a Markdown link may
            // appear as just a few characters). Let TextKit scroll the raw
            // source when it does not fit, without resizing the stored object.
            let sourceBounds = CGSize(width: block.frame.width, height: .greatestFiniteMagnitude)
            s.seedSourceOverflows = block.text.utf16.prefix(16_001).count > 16_000 ||
                input.sizeThatFits(sourceBounds).height > block.frame.height + 0.5
            s.seedMinimumHeight = ceil(UIFont.systemFont(ofSize: block.size).lineHeight) + 12
        }
        s.rich.mount(input)
        s.rich.canvasChange = { [weak self, weak s] _ in
            guard let self, let s, self.inlineText === s else { return }
            self.updateCanvasText(s)
        }
        s.rich.canvasSelection = { [weak self, weak s] in
            guard let self, let s, self.inlineText === s, s.editor.selectedRange != s.lastSelection else { return }
            s.lastSelection = s.editor.selectedRange
            self.queueCanvasCaretReveal(s)
        }
        s.rich.canvasEnd = { [weak self, weak s] in
            guard let self, let s, self.inlineText === s else { return }
            self.canvasTextFocusEnded(s)
        }
        s.rich.dismissCanvasEditor = { [weak self, weak s] in
            guard let self, let s, self.inlineText === s else { return }
            self.finishCanvasText()
        }
        // Both hardware Escape and VoiceOver belong to this field. Leave
        // provisional text to the input method and ignore a retired field.
        input.escape = { [weak self, weak s] in
            guard let self, let s, self.inlineText === s, s.editor.markedTextRange == nil else { return false }
            self.finishCanvasText(cancel: true)
            return true
        }
        beginTextSession(s, editor: input)
        #if DEBUG && targetEnvironment(simulator)
        traceTextFocus("mount")
        #endif

        s.undoHost.frame = view.bounds
        s.undoHost.bounds = view.bounds
        s.undoHost.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        s.undoHost.isOpaque = false
        s.undoHost.addSubview(input)
        view.addSubview(s.undoHost)
        positionObjects()
        view.keyboardLayoutGuide.followsUndockedKeyboard = true
        NotificationCenter.default.addObserver(self, selector: #selector(typingKeyboardChanged(_:)),
            name: UIResponder.keyboardDidChangeFrameNotification, object: nil)
        if afterViewUpdate {
            // A SwiftUI tap arrives during an onChange update. Let that
            // transaction attach the field before asking UIKit for focus.
            DispatchQueue.main.async { [weak self, weak s, weak window = view.window] in
                guard let self, let s, self.inlineText === s else { return }
                guard let window, self.isCanvasTextWindow(window, session: s) else {
                    self.finishCanvasText(cancel: true)
                    return
                }
                if s.original == nil, self.instrument == .text { s.startupWindow = window }
                self.activateCanvasText(s, caretAt: point)
            }
        } else {
            activateCanvasText(s, caretAt: point)
        }
    }

    private func isCanvasTextWindow(_ window: UIWindow, session: CanvasTextSession) -> Bool {
        window.isKeyWindow && !window.isHidden && window.windowScene?.activationState == .foregroundActive &&
            viewIfLoaded?.window === window && viewIfLoaded?.isHidden == false &&
            session.editor.window === window && !session.editor.isHidden
    }

    private func canvasTextFocusEnded(_ s: CanvasTextSession) {
        #if DEBUG && targetEnvironment(simulator)
        traceTextFocus("didEnd")
        #endif
        // UIKit's delegate also reports an aborted initial keyboard attachment
        // as ordinary editing end. Keep just that empty draft through one
        // handoff, and never take focus from another control.
        let empty = s.draft.text.isEmpty && (s.editor.text ?? "").isEmpty && s.editor.markedTextRange == nil
        guard let window = s.startupWindow, let deadline = s.focusStartup.consumeEarlyLoss(empty: empty) else {
            finishCanvasText()
            return
        }
        #if DEBUG && targetEnvironment(simulator)
        traceTextFocus("handoff")
        #endif
        DispatchQueue.main.async { [weak self, weak s, weak window] in
            guard let self, let s, self.inlineText === s else { return }
            @MainActor func abandon(_ reason: StaticString) {
                // A native responder request can end this session and start
                // another one on the same stack. Never dismiss its replacement.
                guard self.inlineText === s else { return }
                #if DEBUG && targetEnvironment(simulator)
                self.traceTextFocus(reason)
                #endif
                self.finishCanvasText()
            }
            guard ContinuousClock.now < deadline else { return abandon("expired") }
            guard let window, self.instrument == .text, self.isCanvasTextWindow(window, session: s)
            else { return abandon("inactive") }
            guard !self.hasCompetingCanvasTextResponder(s.editor) else { return abandon("occupied") }
            guard s.editor.isFirstResponder || s.editor.becomeFirstResponder() else { return abandon("retry-denied") }
            guard self.inlineText === s else { return }
            if UIAccessibility.isVoiceOverRunning {
                UIAccessibility.post(notification: .layoutChanged, argument: s.editor)
            }
            self.revealCanvasCaret()
        }
    }

    private func hasCompetingCanvasTextResponder(_ editor: UITextView) -> Bool {
        // A nil action target follows UIKit's real responder chain, including
        // controllers that are not in the window's UIView descendants.
        let probe = CanvasTextResponderProbe()
        UIApplication.shared.sendAction(#selector(UIResponder.milesWriteCanvasCurrentResponder(_:)),
                                        to: nil, from: probe, for: nil)
        guard let current = probe.responder, current !== editor, current.isFirstResponder else { return false }
        // PencilKit can restore focus to its own drawing surface during the
        // first keyboard attachment. Only yield that passive canvas responder.
        guard let surface = current as? UIView, surface === canvas || surface.isDescendant(of: canvas) else {
            return true
        }
        return surface is UIControl || surface is UITextInput
    }

    private func activateCanvasText(_ s: CanvasTextSession, caretAt point: CGPoint?) {
        let input = s.editor
        if s.startupWindow != nil { s.focusStartup.request() }
        #if DEBUG && targetEnvironment(simulator)
        traceTextFocus("request")
        #endif
        let activated = input.becomeFirstResponder()
        #if DEBUG && targetEnvironment(simulator)
        traceTextFocus(activated ? "accepted" : "denied")
        #endif
        guard inlineText === s, s.focusStartup.returned() else { return }
        guard activated else { finishCanvasText(cancel: true); return }
        if let point {
            let boardPoint = CGPoint(x: point.x * canvas.zoomScale - worldOffset.x, y: point.y * canvas.zoomScale - worldOffset.y)
            if let caret = input.closestPosition(to: input.convert(boardPoint, from: view)) {
                input.selectedTextRange = input.textRange(from: caret, to: caret)
            }
        }
        if UIAccessibility.isVoiceOverRunning { UIAccessibility.post(notification: .layoutChanged, argument: input) }
        revealCanvasCaret()
    }

    func positionCanvasText() {
        guard let s = inlineText else { return }
        let b = s.draft, input = s.editor, z = canvas.zoomScale
        let scrolls = s.seedSourceOverflows && s.usesSeedEditor
        let height = scrolls ? max(b.frame.height, s.seedMinimumHeight) : b.frame.height
        let dy = (height - b.frame.height) / 2
        let x = b.frame.midX - sin(b.rotation) * dy
        let y = b.frame.midY + cos(b.rotation) * dy
        // Keep the world-space top edge fixed even if a legacy block was
        // shorter than a line. Never reset TextKit selection or marked text.
        // A scrolling UITextView also uses bounds.origin as its scroll offset;
        // change only its size when the paper pans.
        let size = CGSize(width: b.frame.width, height: height)
        if input.bounds.size != size { input.bounds.size = size }
        if input.isScrollEnabled != scrolls {
            input.isScrollEnabled = scrolls
            if !scrolls { input.setContentOffset(.zero, animated: false) }
        }
        input.center = CGPoint(x: x * z - worldOffset.x, y: y * z - worldOffset.y)
        input.transform = CGAffineTransform(rotationAngle: b.rotation).scaledBy(x: z, y: z)
        // Scrolling/zooming must not rerun Markdown highlighting.
        if input.markedTextRange == nil, s.styledSize != b.size {
            s.styledSize = b.size
            s.rich.decorate(input, size: b.size, color: s.editorInk)
        }
    }

    private func updateCanvasText(_ s: CanvasTextSession) {
        let input = s.editor
        guard input.markedTextRange == nil else { return }
        let value = input.text ?? ""
        guard value != s.draft.text else { return }
        s.focusStartup.settle()
        let base = s.seed
        // A legacy imported source may exceed the interactive limit. Allow it
        // to be shortened without ever slicing its Unicode text on entry.
        let limit = max(16_000, base.text.utf16.count)
        func reject(_ message: String) {
            input.text = s.draft.text
            s.styledSize = s.draft.size
            s.rich.decorate(input, size: s.draft.size, color: s.editorInk)
            issue = message
        }
        guard value.utf16.count <= limit else { reject(String(localized: "文字超过 16000 字符")); return }
        var next = base
        if value != base.text {
            next.text = value
            next.exerciseCode = nil
            next.liveMemo?.equation = nil
            next.liveMemo?.table = nil
            if next.title == "文字" || next.title == String(base.text.prefix(32)) {
                next.title = String(value.prefix(32))
            }
            // The old export/BlockContent and this editor keep six *document*
            // points of padding even after a paper fit. Re-measure after each
            // actual width/font change; assuming height scales would clip lines.
            func measure(_ b: BoardBlock) -> CGFloat {
                s.rich.decorate(input, size: b.size, color: s.editorInk)
                s.styledSize = b.size
                let fit = CGSize(width: b.frame.width, height: .greatestFiniteMagnitude)
                var height = input.sizeThatFits(fit).height
                // Markdown or a rendered formula can have a different height
                // from its editing source. Measure the same attributed content
                // as the committed block only when it can differ.
                if value.rangeOfCharacter(from: CharacterSet(charactersIn: "#*_~`$\\[]<>!")) != nil {
                    let label = UILabel()
                    label.numberOfLines = 0
                    label.lineBreakMode = .byWordWrapping
                    label.attributedText = TutorTextRenderer(source: value, size: b.size, color: s.editorInk).attributedText()
                    height = max(height, 12 + label.sizeThatFits(CGSize(width: max(1, b.frame.width - 12),
                                                                       height: .greatestFiniteMagnitude)).height)
                }
                return max(32, ceil(height))
            }
            let page = pages.map { $0.frame($0.index(base.frame.midY)) }
            var fits = false
            for _ in 0..<5 {
                let height = next.liveMemo == nil ? measure(next) : base.frame.height
                guard height.isFinite, height <= 32_768 else { break }
                let oldCenter = CGPoint(x: next.frame.midX, y: next.frame.midY)
                let dy = (height - next.frame.height) / 2
                next.frame.size.height = height
                next.center(at: CGPoint(x: oldCenter.x - sin(next.rotation) * dy,
                                        y: oldCenter.y + cos(next.rotation) * dy))
                guard let pages, let page else { fits = true; break }
                next.center(at: CGPoint(x: next.frame.midX, y: min(page.maxY, max(page.minY, next.frame.midY))))
                let fitted = pages.fitted(next)
                let sameLayout = fitted.frame.width == next.frame.width && fitted.size == next.size
                next = fitted
                if sameLayout || measure(next) <= next.frame.height { fits = true; break }
            }
            guard fits else {
                reject(page == nil ? String(localized: "内容超过画板支持的范围", table: "Canvas") :
                           String(localized: "本次输入无法完整放在这一页，已保留之前的文字。请分段输入或使用无限画布。", table: "Canvas"))
                return
            }
            guard next.valid else { reject(String(localized: "内容超过画板支持的范围", table: "Canvas")); return }
        }
        s.draft = next
        s.usesSeedEditor = value == base.text
        positionCanvasText()
        queueCanvasCaretReveal(s)
        updateHistory()
        // One bounded wake per burst, not one full board mutation per key.
        if s.checkpoint == nil {
            s.checkpoint = Task { @MainActor [weak self, weak s] in
                do { try await Task.sleep(for: .milliseconds(380)) } catch { return }
                guard let self, let s, self.inlineText === s else { return }
                s.checkpoint = nil
                self.flushCanvasText()
            }
        }
    }

    func flushCanvasText() {
        guard let s = inlineText else { return }
        // A new empty draft is never a notebook object. Blanking an existing
        // block retains its original until the user actually leaves the field.
        if s.draft.text.isEmpty { return }
        let current = blocks.first { $0.id == s.seed.id }
        if current != s.draft { applyCanvasTypingBlock(s.draft, session: s) }
    }

    func finishCanvasText(cancel: Bool = false) {
        guard let s = inlineText else { return }
        #if DEBUG && targetEnvironment(simulator)
        traceTextFocus(cancel ? "cancel" : "finish")
        #endif
        if !cancel {
            if s.editor.markedTextRange != nil { s.editor.unmarkText() }
            updateCanvasText(s)
        }
        let after: BoardBlock? = cancel || !s.hasChanges ? s.original : (s.draft.text.isEmpty ? nil : s.draft)
        endTextSession {
            s.checkpoint?.cancel()
            NotificationCenter.default.removeObserver(self, name: UIResponder.keyboardDidChangeFrameNotification, object: nil)
            view.keyboardLayoutGuide.followsUndockedKeyboard = false
            s.editor.delegate = nil
            s.editor.resignFirstResponder()
            s.editor.removeFromSuperview()
        } removeHost: {
            s.undoHost.removeFromSuperview()
        }
        if blocks.first(where: { $0.id == s.seed.id }) != after {
            applyCanvasTypingBlock(after, session: s)
        }
        if after == nil, let promotion = s.promotion { removeTypingPageIfEmpty(promotion) }
        if after != s.original {
            let id = s.seed.id, before = s.original, promotion = s.promotion
            history.registerUndo(withTarget: self) { $0.restoreTypingEdit(id: id, block: before, page: promotion) }
        }
        positionObjects()
        updateHistory()
    }

    // Record only an append induced by this text checkpoint, not any page
    // promoted by subsequent handwriting or unrelated edits.
    private func applyCanvasTypingBlock(_ block: BoardBlock?, session: CanvasTextSession) {
        let oldCount = pages?.sheets.count
        change(session.seed.id, to: block, inlineCheckpoint: true)
        if session.promotion == nil, let oldCount, let pages,
           pages.sheets.count == oldCount + 1, let sheet = pages.sheets.last {
            session.promotion = CanvasTextPromotion(index: oldCount, sheet: sheet)
        }
    }

    private func removeTypingPageIfEmpty(_ promotion: CanvasTextPromotion) {
        guard var next = pages, next.sheets.count == promotion.index + 1, next.sheets.last == promotion.sheet,
              !inkBusy else { return }
        let rect = next.frame(promotion.index)
        // An object crossing a page boundary still counts. Include audio
        // drafts and native ink not yet delivered through the save observer.
        guard !blocks.contains(where: { rect.intersects($0.canvasBounds) }),
              recordingDraft.map({ !rect.intersects($0.canvasBounds) }) ?? true,
              !canvas.drawing.strokes.contains(where: { rect.intersects($0.renderBounds) }) else { return }
        next.sheets.removeLast()
        setPageLayout(next) // the same blank surface remains available as the virtual sheet
        changed(.content(scope: .all))
    }

    private func restoreTypingEdit(id: String, block: BoardBlock?, page: CanvasTextPromotion?) {
        let previous = blocks.first { $0.id == id }
        if let block, let page, var next = pages, next.sheets.count == page.index,
           next.index(block.frame.midY) == page.index {
            // Redo recreates the same automatically promoted page identity.
            next.sheets.append(page.sheet)
            setPageLayout(next)
            changed(.content(scope: .all))
        }
        change(id, to: block, inlineCheckpoint: true)
        if block == nil, let page { removeTypingPageIfEmpty(page) }
        history.registerUndo(withTarget: self) { $0.restoreTypingEdit(id: id, block: previous, page: page) }
        positionObjects()
        updateHistory()
    }

    static func canvasTypingInk(_ source: UIColor, on background: UIColor) -> UIColor {
        func luminance(_ color: UIColor) -> Double {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
            guard color.getRed(&r, green: &g, blue: &b, alpha: nil) else { return 0 }
            func linear(_ value: CGFloat) -> Double {
                let x = Double(value)
                return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        }
        let paper = luminance(background)
        let ink = luminance(source)
        guard (max(paper, ink) + 0.05) / (min(paper, ink) + 0.05) < 4.5 else { return source }
        return (paper + 0.05) / 0.05 >= 1.05 / (paper + 0.05) ? .black : .white
    }

    func refreshCanvasTextInk() {
        guard let s = inlineText else { return }
        let next = Self.canvasTypingInk(s.draft.color.tutorColor ?? .black,
                                      on: paper.background.resolvedColor(with: background.paperTraits))
        guard !s.editorInk.isEqual(next) else { return }
        s.editorInk = next
        s.styledSize = nil // changed appearance, not the saved color
        positionCanvasText()
    }

    static func canvasHorizontalCaretOffset(_ caret: CGRect, in viewport: CGRect) -> CGFloat {
        guard !caret.isNull, !viewport.isEmpty, viewport.width.isFinite,
              caret.minX.isFinite, caret.maxX.isFinite else { return 0 }
        let padding = min(10, viewport.width / 4)
        let left = viewport.minX + padding, right = viewport.maxX - padding
        if caret.width > right - left { return caret.midX - viewport.midX }
        if caret.minX < left { return caret.minX - left }
        if caret.maxX > right { return caret.maxX - right }
        return 0
    }

    static func canvasCaretOffset(_ caret: CGRect, in viewport: CGRect, keyboard: CGRect?, docked: Bool) -> CGFloat {
        guard caret.minY.isFinite, caret.maxY.isFinite, viewport.height.isFinite,
              !caret.isNull, !viewport.isNull, !viewport.isEmpty else { return 0 }
        func offset(top: CGFloat, bottom: CGFloat) -> CGFloat? {
            guard bottom > top else { return nil }
            let padding = min(10, (bottom - top) / 4)
            let upper = top + padding
            let lower = bottom - padding
            if caret.height > lower - upper { return caret.midY - (upper + lower) / 2 }
            if caret.minY < upper { return caret.minY - upper }
            if caret.maxY > lower { return caret.maxY - lower }
            return 0
        }
        let keyboard = keyboard.flatMap { $0.isNull || $0.isEmpty ? nil : $0 }
        if docked, let keyboard {
            return offset(top: viewport.minY, bottom: min(viewport.maxY, keyboard.minY)) ?? 0
        }
        let ordinary = offset(top: viewport.minY, bottom: viewport.maxY) ?? 0
        // The viewport edges apply even with a hardware keyboard. A floating
        // keyboard only gets a vote if it overlaps the caret's projected x/y.
        let projected = caret.offsetBy(dx: 0, dy: -ordinary)
        guard let keyboard, projected.maxX > keyboard.minX, projected.minX < keyboard.maxX,
              projected.maxY + 10 > keyboard.minY, projected.minY < keyboard.maxY else { return ordinary }
        let above = offset(top: viewport.minY, bottom: min(viewport.maxY, keyboard.minY))
        let below = offset(top: max(viewport.minY, keyboard.maxY), bottom: viewport.maxY)
        if let above, let below { return abs(above) <= abs(below) ? above : below }
        return above ?? below ?? ordinary
    }

    @objc private func typingKeyboardChanged(_ note: Notification) {
        guard let s = inlineText, s.editor.isFirstResponder else { return }
        if let screen = s.editor.window?.windowScene?.screen,
           let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue {
            let keyboard = view.convert(frame.cgRectValue, from: screen.coordinateSpace).intersection(view.bounds)
            if !keyboard.isNull, keyboard.height > view.safeAreaInsets.bottom + 8 { s.focusStartup.settle() }
        }
        queueCanvasCaretReveal(s)
    }

    private func queueCanvasCaretReveal(_ s: CanvasTextSession) {
        guard !s.revealPending else { return }
        s.revealPending = true
        // Let UIKit finish updating the selection/caret layout after paste.
        DispatchQueue.main.async { [weak self, weak s] in
            guard let self, let s, self.inlineText === s else { return }
            s.revealPending = false
            self.revealCanvasCaret()
        }
    }

    private func revealCanvasCaret() {
        guard let s = inlineText, s.editor.isFirstResponder,
              s.editor.markedTextRange == nil, let range = s.editor.selectedTextRange else { return }
        let kb = view.keyboardLayoutGuide.layoutFrame.intersection(view.bounds)
        let visible = !kb.isNull && kb.height > view.safeAreaInsets.bottom + 8
        let docked = visible && abs(kb.maxY - view.bounds.maxY) <= 2 &&
            kb.minX <= view.bounds.minX + view.safeAreaInsets.left + 2 &&
            kb.maxX >= view.bounds.maxX - view.safeAreaInsets.right - 2
        let padding = docked ? kb.height + 10 : 0
        if s.keyboardPadding != padding {
            s.keyboardPadding = padding
            if pages != nil { constrainPages() }
        }
        let input = s.editor
        if input.isScrollEnabled {
            // The editor may just have gained its document-sized bounds.
            // Resolve the inner TextKit scroll before panning the outer canvas.
            input.layoutIfNeeded()
            UIView.performWithoutAnimation {
                input.scrollRangeToVisible(input.selectedRange)
                let insertion = input.caretRect(for: range.end)
                if Self.canCapture(insertion) { input.scrollRectToVisible(insertion, animated: false) }
            }
        }
        let caret = input.convert(input.caretRect(for: range.end), to: view)
        let viewport = view.bounds.inset(by: view.safeAreaInsets)
        let inset = canvas.adjustedContentInset
        let original = canvas.contentOffset
        let minX = -inset.left, minY = -inset.top
        let maxX = max(minX, canvas.contentSize.width + inset.right - canvas.bounds.width)
        let maxY = max(minY, canvas.contentSize.height + inset.bottom - canvas.bounds.height)
        let x = min(maxX, max(minX, original.x + Self.canvasHorizontalCaretOffset(caret, in: viewport)))
        // Evaluate a floating keyboard against the position the caret will occupy after the pan.
        let projected = caret.offsetBy(dx: original.x - x, dy: 0)
        let dy = Self.canvasCaretOffset(projected, in: viewport, keyboard: visible ? kb : nil, docked: docked)
        let y = min(maxY, max(minY, original.y + dy))
        guard x.isFinite, y.isFinite, abs(x - original.x) > 0.5 || abs(y - original.y) > 0.5 else { return }
        canvas.setContentOffset(CGPoint(x: x, y: y), animated: false)
    }
}

extension CanvasController {
    var textEditor: UITextView? { inlineText?.editor }
}

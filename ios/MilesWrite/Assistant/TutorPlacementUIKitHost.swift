import Combine
import SwiftUI
import UIKit
import PencilKit

/// One WritingDesk owns one port. The port is inert until a vetted local
/// feature supplies its own content factory; it does not accept Tutor replies.
@MainActor
final class TutorPlacementUIKitHost: ObservableObject {
    struct Owner: Equatable {
        let visit: UUID
        let generation: UInt64
        let workspace: String
        let book: UUID
        let directory: URL
        let canvas: String
        let editor: ObjectIdentifier

        func ownsEditor(_ candidate: ObjectIdentifier) -> Bool { candidate == editor }
    }

    struct Ticket: Equatable {
        let id = UUID()
        let owner: Owner
        let window: ObjectIdentifier
        let presenter: ObjectIdentifier
        let destination: ObjectIdentifier

        func permitsFocus(owner: Owner?, window: ObjectIdentifier?, isForeground: Bool,
                          continuous: Bool) -> Bool {
            continuous && self.owner == owner && self.window == window && isForeground
        }
    }

    /// Independent of the expected presenter: a rejected *owned* blank can
    /// close itself only after UIKit actually shows this exact controller.
    struct DestinationAppearance {
        let destination: ObjectIdentifier
        let activeChild: ObjectIdentifier?
        let window: ObjectIdentifier
        let presenterWindow: ObjectIdentifier?

        func ownsVisibleDestination(_ ticket: Ticket) -> Bool {
            matchesDestination(ticket) && presenterWindow == window
        }

        /// A system full-screen fallback may remove its presenter's view.
        /// Dismiss this already-mounted neutral destination only; never treat
        /// a detached presenter as authority to show content or clear a fence.
        func ownsNeutralDestination(_ ticket: Ticket) -> Bool {
            matchesDestination(ticket) && (presenterWindow == nil || presenterWindow == window)
        }

        private func matchesDestination(_ ticket: Ticket) -> Bool {
            destination == ticket.destination && activeChild == destination && window == ticket.window
        }
    }

    /// A synchronous SwiftUI content factory can reenter the desk or let
    /// another window gain focus. Check the same live admission on both sides.
    static func buildCurrentContent<Value>(isCurrent: () -> Bool, _ make: () -> Value?) -> Value? {
        guard isCurrent(), let value = make(), isCurrent() else { return nil }
        return value
    }

    /// Continuity of this native presentation only, never permission for a
    /// particular answer, desk visit, document or PDF leaf.
    struct NativeInterval {
        struct Identity: Equatable {
            let window: ObjectIdentifier
            let scene: ObjectIdentifier
            let anchor: ObjectIdentifier
        }

        enum Loss {
            case window(ObjectIdentifier)
            case scene(ObjectIdentifier)
            case anchor(ObjectIdentifier)
        }

        let identity: Identity
        private(set) var ended = false

        init(_ identity: Identity) { self.identity = identity }

        func permits(_ live: Identity) -> Bool { !ended && live == identity }

        mutating func revoke() { ended = true }

        @discardableResult
        mutating func interrupt(_ loss: Loss) -> Bool {
            guard !ended else { return false }
            switch loss {
            case let .window(id): guard id == identity.window else { return false }
            case let .scene(id): guard id == identity.scene else { return false }
            case let .anchor(id): guard id == identity.anchor else { return false }
            }
            revoke()
            return true
        }
    }

    enum PDFWriteOutcome {
        case rejected(CanvasController.SelectedPDFInkError)
        case committed(NotebookChangeSet.Commit, observedOwnUpdate: Bool)
    }

    /// Exactly what the local selector is showing. The layout generation
    /// changes on remount/reflow even if numeric bounds return to old values.
    /// This value isn't an issuer or a proof that content was displayed.
    struct PDFDisplayedSelection: Equatable {
        let layout: UUID
        let raster: ObjectIdentifier
        let fittedPage: CGRect
        let selectedInSurface: CGRect
        let selectedWorld: CGRect
        let visibleAnswerUTF8: Data

        func fits(_ site: CanvasPDFAnnotationAttempt.Site) -> Bool {
            let rectangles = [fittedPage, selectedInSurface, selectedWorld]
            return !visibleAnswerUTF8.isEmpty && visibleAnswerUTF8.count <= 256 &&
                rectangles.allSatisfy { rect in
                    !rect.isEmpty && !rect.isNull && !rect.isInfinite &&
                        rect.minX.isFinite && rect.minY.isFinite && rect.maxX.isFinite && rect.maxY.isFinite
                } &&
                fittedPage.contains(selectedInSurface) && selectedWorld == site.selectedWorld
        }
    }

    @MainActor
    final class PDFConfirmControl {
        let button = UIButton(type: .system)
        private var activate: (@MainActor (UIButton) -> Void)?

        init(title: String, activate: @escaping @MainActor (UIButton) -> Void) {
            self.activate = activate
            button.setTitle(title, for: .normal)
            button.addAction(UIAction { [weak self] event in
                guard let self, let sender = event.sender as? UIButton,
                      self.matches(sender), sender.isEnabled, let activate = self.activate
                else { return }
                // Consume the native action before external code can reenter.
                // Keep this control enabled through the synchronous mount check.
                self.activate = nil
                activate(sender)
                self.button.isEnabled = false
            }, for: .primaryActionTriggered)
        }

        func matches(_ sender: UIButton) -> Bool { sender === button }

        func retire() {
            activate = nil
            button.isEnabled = false
        }
    }

    /// Buffers one willSet from the synchronous writer. A structural match
    /// alone is not an acknowledgement and gives no permission to write.
    struct PDFPublication {
        enum Phase: Equatable { case reviewing, writing, ended }
        let before: [BoardBlock]
        let source: String
        let leaf: Int
        private(set) var phase = Phase.reviewing
        private var emitted: [BoardBlock]?
        private var multiple = false

        init(before: [BoardBlock], source: String, leaf: Int) {
            self.before = before
            self.source = source
            self.leaf = leaf
        }

        var canWrite: Bool { phase == .writing && emitted == nil }

        mutating func begin() -> Bool {
            guard phase == .reviewing else { return false }
            phase = .writing
            return true
        }

        /// Reports preview invalidation immediately outside a write. In a
        /// write, any observation blocks further admission before the writer.
        mutating func observe(_ blocks: [BoardBlock]) -> Bool {
            switch phase {
            case .reviewing:
                guard blocks != before else { return false }
                phase = .ended
                return true
            case .writing:
                if emitted == nil { emitted = blocks } else { multiple = true }
                return false
            case .ended:
                return false
            }
        }

        mutating func finish(acknowledged: Bool, current: [BoardBlock]) -> Bool {
            defer { phase = .ended; emitted = nil }
            guard phase == .writing, acknowledged, !multiple, emitted == current,
                  let slot = before.firstIndex(where: { $0.id == source }),
                  before.filter({ $0.id == source }).count == 1, current.indices.contains(slot),
                  current[slot].id == source, let newInk = current[slot].pageInk?[leaf],
                  newInk != before[slot].pageInk?[leaf]
            else { return false }
            var unchanged = current
            unchanged[slot].setReaderMarkup(before[slot].pageInk?[leaf], at: leaf)
            return unchanged == before
        }

        mutating func retire() { phase = .ended; emitted = nil }
    }

    struct Lifetime {
        enum Phase: Equatable { case reserved, starting, visible }
        private(set) var ticket: Ticket?
        private(set) var phase: Phase?
        private(set) var shielded = false

        mutating func reserve(_ next: Ticket) -> Bool {
            // Replacing a soft attempt cannot release actual native input.
            guard ticket == nil || phase == .reserved else { return false }
            ticket = next
            phase = .reserved
            return true
        }

        mutating func didStart(_ ticket: Ticket) -> Bool {
            guard self.ticket == ticket, phase == .reserved else { return false }
            phase = .starting
            return true
        }

        mutating func installedShield(_ ticket: Ticket) -> Bool {
            guard self.ticket == ticket, phase == .starting, !shielded else { return false }
            shielded = true
            return true
        }

        mutating func presentationEnded(_ ticket: Ticket, completed: Bool) -> Bool {
            guard self.ticket == ticket, phase == .starting else { return false }
            if completed { phase = .visible; return false }
            clear()
            return true
        }

        mutating func dismissalEnded(_ ticket: Ticket, completed: Bool) -> Bool {
            guard self.ticket == ticket, phase == .visible, completed else { return false }
            clear()
            return true
        }

        mutating func withdrawUnsubmitted(_ ticket: Ticket) -> Bool {
            guard self.ticket == ticket, phase == .reserved else { return false }
            clear()
            return true
        }

        private mutating func clear() { ticket = nil; phase = nil; shielded = false }
    }

    // This observation only refreshes SwiftUI, never carries an input ticket.
    // Native commands consult the already committed lifetime synchronously.
    @Published private var redraw: UInt64 = 0
    private var redrawPending = false
    private var lifetime = Lifetime()
    private weak var anchor: UIViewController?
    private var submission: TutorPlacementUIKitAttempt?
    var blocksDeskCommands: Bool { lifetime.shielded }

    func attach(_ controller: UIViewController) {
        if let previous = anchor, previous !== controller { anchorWillLeaveWindow(previous) }
        anchor = controller
    }

    fileprivate func anchorWillLeaveWindow(_ controller: UIViewController) {
        guard anchor === controller else { return }
        submission?.interruptNative(.anchor(ObjectIdentifier(controller)))
    }

    func detach(_ controller: UIViewController) {
        guard anchor === controller else { return }
        anchorWillLeaveWindow(controller)
        anchor = nil
    }

    fileprivate func nativeIntervalEnded(_ attempt: TutorPlacementUIKitAttempt) {
        queueNeutralClose(of: attempt)
    }

    private func queueNeutralClose(of attempt: TutorPlacementUIKitAttempt) {
        guard submission === attempt else { return }
        attempt.retired = true
        attempt.eraseMountedPDFPreview()
        // The attempt already declined content synchronously. Only defer neutral
        // cleanup so that a UIKit window move doesn't start a nested transition.
        Task { @MainActor [weak self, weak attempt] in
            guard let self, let attempt, self.submission === attempt else { return }
            self.revoke()
        }
    }

    /// The desk has independently verified the same live accepted answer and
    /// original physical leaf. This opens a new local review, never a write.
    @discardableResult
    func open(owner: Owner, in editor: CanvasController,
              ownerNow: @escaping @MainActor () -> Owner?,
              content: @escaping @MainActor (Ticket) -> AnyView?) -> Ticket? {
        guard owner.ownsEditor(ObjectIdentifier(editor)), ownerNow() == owner,
              let anchor, let window = anchor.viewIfLoaded?.window, let scene = window.windowScene,
              Self.foreground(window), editor.viewIfLoaded?.window === window, editor.canvas.window === window,
              let presenter = window.rootViewController, presenter.viewIfLoaded?.window === window,
              presenter.presentedViewController == nil, editor.presentedViewController == nil,
              !presenter.isBeingPresented, !presenter.isBeingDismissed, presenter.transitionCoordinator == nil,
              Self.idle(editor)
        else { return nil }

        let destination = TutorPlacementUIKitDestination(rootView: Self.emptyBackground)
        let ticket = Ticket(owner: owner, window: ObjectIdentifier(window),
                            presenter: ObjectIdentifier(presenter), destination: ObjectIdentifier(destination))
        guard lifetime.reserve(ticket) else { return nil }
        // A previous soft reservation can no longer display any content.
        submission?.stopObservingNativeLoss()
        let attempt = TutorPlacementUIKitAttempt(ticket: ticket, host: self, editor: editor, window: window,
                                                scene: scene, anchor: anchor, presenter: presenter,
                                                destination: destination, ownerNow: ownerNow, content: content)
        // Retain the original delegate even if a soft attempt is later superseded.
        // It can dismiss only its own UIKit controller, never a later one.
        destination.placementAttempt = attempt
        attempt.showNeutralClose()
        destination.modalPresentationStyle = .custom
        destination.transitioningDelegate = attempt
        submission = attempt
        attempt.observeNativeLoss(in: window, scene: scene)
        presenter.present(destination, animated: true)
        return lifetime.ticket == ticket && !attempt.retired ? ticket : nil
    }

    func revoke() {
        guard let attempt = submission else { return }
        attempt.retired = true
        attempt.eraseMountedPDFPreview()
        attempt.pdfReview?.retire()
        attempt.revokeNativeContinuity()
        attempt.showNeutralClose()
        if lifetime.withdrawUnsubmitted(attempt.ticket) {
            submission = nil
        } else if lifetime.phase == .visible {
            attempt.dismissOwnPresentation()
        }
        // If an animation is in progress, the actual native transition owns
        // cleanup. No soft callback, disappear modifier, or timer releases it.
        refresh()
    }

    fileprivate func nativeWillStart(_ attempt: TutorPlacementUIKitAttempt,
                                     transition: TutorPlacementUIKitController) {
        // Reserve the actual native phase before resigning a responder, which
        // can synchronously reenter the desk. Reentry cannot replace this flight.
        guard self.submission === attempt, attempt.ownsTransition(transition),
              lifetime.didStart(attempt.ticket) else { attempt.retired = true; return }
        guard !attempt.retired, attempt.hasNativeContinuity, attempt.witnessStart(transition),
              let editor = attempt.editor, attempt.ticket.owner.ownsEditor(ObjectIdentifier(editor)),
              let window = attempt.window, Self.foreground(window),
              attempt.ownerNow() == attempt.ticket.owner, editor.viewIfLoaded?.window === window,
              editor.canvas.window === window, Self.idle(editor),
              let acquired = TutorPlacementUIKitFence.acquire(editor: editor)
        else { attempt.retired = true; return }
        guard self.submission === attempt, !attempt.retired, attempt.ownerNow() == attempt.ticket.owner,
              attempt.hasNativeContinuity, Self.foreground(window), acquired.isInstalled,
              lifetime.installedShield(attempt.ticket) else {
            acquired.restore()
            attempt.retired = true
            return
        }
        attempt.fence = acquired
        refresh()
    }

    fileprivate func nativePresentationEnded(_ attempt: TutorPlacementUIKitAttempt,
                                              transition: TutorPlacementUIKitController, completed: Bool) {
        guard attempt.ownsTransition(transition) else {
            // Its exact UIKit destination will dismiss a positively appeared
            // blank. Mismatched callbacks never release a physical fence.
            attempt.retired = true
            attempt.showNeutralClose()
            attempt.dismissOwnPresentation()
            return
        }
        if completed { attempt.nativePresentationFinished = true }
        guard submission === attempt else {
            if completed { attempt.dismissOwnPresentation() }
            return
        }
        guard !lifetime.shielded || attempt.startWindowWitness == attempt.ticket.window else { return }
        if lifetime.presentationEnded(attempt.ticket, completed: completed) {
            finish(attempt)
            return
        }
        guard completed else { return }
        let rendered = Self.buildCurrentContent(isCurrent: { self.displayIsCurrent(attempt) }) {
            attempt.content(attempt.ticket)
        }
        guard let rendered, let destination = attempt.destination else {
            attempt.retired = true
            attempt.showNeutralClose()
            attempt.dismissOwnPresentation()
            return
        }
        destination.rootView = rendered
    }

    private func displayIsCurrent(_ attempt: TutorPlacementUIKitAttempt) -> Bool {
        // Fetch the potentially reentrant supplied owner before the final UIKit
        // checks, on both sides of the content factory.
        let owner = attempt.ownerNow()
        guard submission === attempt, lifetime.ticket == attempt.ticket, lifetime.phase == .visible,
              lifetime.shielded, !attempt.retired, attempt.hasNativeContinuity,
              attempt.startWindowWitness == attempt.ticket.window,
              owner == attempt.ticket.owner, let editor = attempt.editor,
              attempt.ticket.owner.ownsEditor(ObjectIdentifier(editor)),
              let window = attempt.window, Self.foreground(window), attempt.fence?.isInstalled == true,
              editor.viewIfLoaded?.window === window, editor.canvas.window === window,
              let presenter = attempt.presenter, window.rootViewController === presenter,
              presenter.viewIfLoaded?.window === window, let destination = attempt.destination,
              presenter.presentedViewController === destination, destination.presentingViewController === presenter,
              destination.presentedViewController == nil, !destination.isBeingDismissed,
              let view = destination.viewIfLoaded, view.window === window,
              view.convert(view.bounds, to: window).insetBy(dx: -1, dy: -1).contains(window.bounds)
        else { return false }
        return true
    }

    /// Bind just this actual mounted child, not a second native presentation.
    func bindMountedPDFPreview(_ ticket: Ticket, editor: CanvasController, child: UIViewController,
                               erase: @escaping @MainActor () -> Void) -> Bool {
        guard let attempt = submission, attempt.ticket == ticket, attempt.previewChild == nil,
              ownsMountedPDFChild(attempt, editor: editor, child: child), attempt.previewChild == nil
        else { return false }
        attempt.previewChild = child
        attempt.erasePDFPreview = erase
        attempt.previewChanges = Self.watchPDFPreviewBlocks(editor.$blocks) { [weak self, weak attempt] _ in
            guard let self, let attempt, self.submission === attempt, !attempt.retired else { return }
            self.queueNeutralClose(of: attempt)
        }
        return true
    }

    func permitsMountedPDFPreview(_ ticket: Ticket, editor: CanvasController, child: UIViewController) -> Bool {
        guard let attempt = submission, attempt.ticket == ticket, attempt.previewChild === child,
              ownsMountedPDFChild(attempt, editor: editor, child: child)
        else { return false }
        return attempt.previewChild === child
    }

    private func ownsMountedPDFChild(_ attempt: TutorPlacementUIKitAttempt, editor: CanvasController,
                                     child: UIViewController) -> Bool {
        guard attempt.editor === editor, displayIsCurrent(attempt),
              let window = attempt.window, let destination = attempt.destination?.viewIfLoaded,
              let view = child.viewIfLoaded, view.window === window, view.isDescendant(of: destination)
        else { return false }
        return true
    }

    // A prepared raster is not a permit. Wipe on stale admission or on a
    // synchronous invalidation during installation, before returning to UIKit.
    @discardableResult
    static func publishMountedPDFPreview<Value>(_ prepared: Value, current: () -> Bool,
                                               install: (Value) -> Void, erase: () -> Void) -> Bool {
        guard current() else { erase(); return false }
        install(prepared)
        guard current() else { erase(); return false }
        return true
    }

    /// Close this native preview without applying or retiring more than
    /// the exact presentation whose ordinary Cancel is being pressed.
    func closePDFReview(_ ticket: Ticket) {
        guard let attempt = submission, attempt.ticket == ticket else { return }
        attempt.eraseMountedPDFPreview()
        attempt.dismissOwnPresentation()
    }

    static func watchPDFPreviewBlocks(_ source: Published<[BoardBlock]>.Publisher,
                                      onChange: @escaping @MainActor ([BoardBlock]) -> Void) -> AnyCancellable {
        source.dropFirst().sink { blocks in onChange(blocks) }
    }

    static func handOffPDFPreviewBlocks(_ source: Published<[BoardBlock]>.Publisher,
                                         watching early: AnyCancellable, isCurrent: () -> Bool,
                                         onHeldChange: @escaping @MainActor ([BoardBlock]) -> Void) -> AnyCancellable? {
        // The live predicate can synchronously change and restore blocks.
        // Keep the early watcher through validation and until the new one is attached.
        guard isCurrent() else { return nil }
        let held = watchPDFPreviewBlocks(source, onChange: onHeldChange)
        early.cancel()
        return held
    }

    /// The mounted local selector supplies its actual displayed region/text
    /// and a fresh live-origin check. Reviewing is not write authorization.
    func holdPDFReview(_ ticket: Ticket, site: CanvasPDFAnnotationAttempt.Site,
                       before: [BoardBlock], displayInk: PKDrawing,
                       displayed: PDFDisplayedSelection, confirmTitle: String,
                       currentVerifiedSelection: @escaping @MainActor () -> PDFDisplayedSelection?,
                       finished: @escaping @MainActor (PDFWriteOutcome) -> Void) -> UIButton? {
        guard let attempt = submission, attempt.ticket == ticket, attempt.pdfReview == nil,
              let early = attempt.previewChanges, let editor = attempt.editor, editor.blocks == before,
              site.editor == ObjectIdentifier(editor), displayed.fits(site)
        else { return nil }
        let review = TutorPlacementUIKitPDFReview(site: site, before: before, displayInk: displayInk,
                                                  displayed: displayed, current: currentVerifiedSelection, finished: finished)
        attempt.pdfReview = review
        guard let held = Self.handOffPDFPreviewBlocks(editor.$blocks, watching: early, isCurrent: {
            review.isStillShowing && displayIsCurrent(attempt) && editor.blocks == before && !attempt.retired
        }, onHeldChange: { [weak self, weak attempt, weak review] emitted in
            guard let self, let attempt, let review, self.submission === attempt, !attempt.retired else { return }
            if review.publication.observe(emitted) { self.queueNeutralClose(of: attempt) }
        }) else {
            review.retire()
            return nil
        }
        // Only this already attached subscription can see the eventual writer.
        review.changes = held
        attempt.previewChanges = nil
        let control = PDFConfirmControl(title: confirmTitle) { [weak self, weak attempt, weak review] button in
            guard let self, let attempt, let review, self.submission === attempt,
                  attempt.pdfReview === review, !attempt.retired
            else { return } // A retired native control cannot replace an older terminal status.
            let outcome = self.confirmPDFWrite(attempt.ticket, from: button)
            review.deliver(outcome)
        }
        review.control = control
        return control.button
    }

    /// Called only by the actual explicit confirm control in the presented
    /// selector, while mounted and fenced. Not a dismissal/onAppear callback.
    /// A fresh control action mints no persistent/provider authority.
    private func confirmPDFWrite(_ ticket: Ticket, from sender: UIButton) -> PDFWriteOutcome {
        guard let attempt = submission, attempt.ticket == ticket, let editor = attempt.editor, !attempt.retired,
              let review = attempt.pdfReview, review.control?.matches(sender) == true, review.publication.begin()
        else { return .rejected(.stale) }

        func stillCurrent() -> Bool {
            guard review.publication.canWrite, submission === attempt, attempt.pdfReview === review,
                  review.isStillShowing, displayIsCurrent(attempt),
                  let view = attempt.destination?.viewIfLoaded, let window = attempt.window,
                  Self.isMountedConfirmControl(sender, in: view, on: window)
            else { return false }
            return review.publication.canWrite && editor.blocks == review.publication.before
        }

        // No await or dismissal handoff. The existing Canvas transaction calls
        // the local gate twice, validates its own immutable site/ink, and
        // returns only after its serial CAS/checkpoint and native undo publish.
        let input = CanvasPDFAnnotationAttempt(site: review.site, displayInk: review.displayInk,
                                               ownsConfirmation: stillCurrent)
        do {
            let receipt = try editor.checkpointSelectedPDFInk(input)
            let current = editor.durableChanges.last?.commit
            let acknowledged = receipt.after?.base != nil && current?.after == receipt.after &&
                current?.checkpoint == receipt.checkpoint && editor.savedContentRevision == editor.contentRevision
            let observed = review.publication.finish(acknowledged: acknowledged, current: editor.blocks)
            review.changes = nil
            if !observed { queueNeutralClose(of: attempt) }
            // A real receipt is still a write even if an external change
            // interrupted the preview. Never turn it into "nothing was saved".
            return .committed(receipt, observedOwnUpdate: observed)
        } catch let error as CanvasController.SelectedPDFInkError {
            review.retire()
            return .rejected(error)
        } catch {
            review.retire()
            return .rejected(.commitUnconfirmed)
        }
    }

    private static func isMountedConfirmControl(_ sender: UIControl, in root: UIView, on window: UIWindow) -> Bool {
        guard sender.window === window, sender.isEnabled, !sender.bounds.isEmpty else { return false }
        var view: UIView? = sender
        while let candidate = view {
            guard !candidate.isHidden, candidate.alpha > 0.01, candidate.isUserInteractionEnabled else { return false }
            if candidate === root { return true }
            view = candidate.superview
        }
        return false
    }

    fileprivate func nativeDismissalEnded(_ attempt: TutorPlacementUIKitAttempt,
                                           transition: TutorPlacementUIKitController, completed: Bool) {
        guard submission === attempt, attempt.ownsTransition(transition),
              !lifetime.shielded || attempt.startWindowWitness == attempt.ticket.window
        else { return }
        guard lifetime.dismissalEnded(attempt.ticket, completed: completed) else {
            // On a cancelled dismissal the native controller remains visible.
            // Keep its fence and an actual Close button even after revocation.
            if !completed, attempt.retired { attempt.showNeutralClose() }
            return
        }
        finish(attempt)
    }

    /// Positive appearance of the exact destination allows closing its own
    /// blank, even when UIKit chose a different presenter. This path can
    /// discard only the matching *soft* reservation; never a hard gate.
    fileprivate func discardUnarmedFallback(_ attempt: TutorPlacementUIKitAttempt,
                                            appearance: DestinationAppearance) {
        guard appearance.ownsNeutralDestination(attempt.ticket) else { return }
        if submission === attempt, lifetime.withdrawUnsubmitted(attempt.ticket) {
            submission = nil
            attempt.stopObservingNativeLoss()
            refresh()
        }
        attempt.retired = true
        attempt.showNeutralClose()
        attempt.dismissOwnPresentation()
    }

    private func finish(_ attempt: TutorPlacementUIKitAttempt) {
        guard submission === attempt else { return }
        submission = nil
        let remainingOwner = attempt.ownerNow(), window = attempt.window
        let canFocus = attempt.ticket.permitsFocus(owner: remainingOwner, window: window.map(ObjectIdentifier.init),
                                                   isForeground: window.map(Self.foreground) == true,
                                                   continuous: attempt.hasNativeContinuity)
        // Don't steal focus from a different modal possibly scheduled by an
        // owner callback while the old terminal notification is unwinding.
        let idlePresenter = attempt.presenter.map {
            $0 === window?.rootViewController && $0.presentedViewController == nil &&
            !$0.isBeingPresented && !$0.isBeingDismissed
        } == true
        attempt.releaseFence(focusWindow: canFocus && idlePresenter ? window : nil)
        refresh()
    }

    private func refresh() {
        guard !redrawPending else { return }
        redrawPending = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            redrawPending = false
            redraw &+= 1
        }
    }

    fileprivate static var emptyBackground: AnyView {
        AnyView(Color(uiColor: .systemBackground).ignoresSafeArea().accessibilityHidden(true))
    }

    fileprivate static func foreground(_ window: UIWindow) -> Bool {
        window.isKeyWindow && !window.isHidden && window.windowScene?.activationState == .foregroundActive &&
            UIApplication.shared.isProtectedDataAvailable
    }

    private static func idle(_ editor: CanvasController) -> Bool {
        let canvas = editor.canvas
        return editor.canEditPages && !editor.openingReadOnly && !editor.committingNotebookEdit &&
            !editor.typingOnCanvas && !editor.hasUnreportedInk && !editor.voice.capturing &&
            editor.recordingDraft == nil && editor.inkSelection == nil && !canvas.isTracking &&
            !canvas.isDragging && !canvas.isDecelerating && !canvas.isZooming &&
            canvas.drawingGestureRecognizer.state == .possible
    }
}

@MainActor
fileprivate final class TutorPlacementUIKitPDFReview {
    let site: CanvasPDFAnnotationAttempt.Site
    let displayInk: PKDrawing
    let displayed: TutorPlacementUIKitHost.PDFDisplayedSelection
    let current: @MainActor () -> TutorPlacementUIKitHost.PDFDisplayedSelection?
    private var finished: (@MainActor (TutorPlacementUIKitHost.PDFWriteOutcome) -> Void)?
    var publication: TutorPlacementUIKitHost.PDFPublication
    var changes: AnyCancellable?
    var control: TutorPlacementUIKitHost.PDFConfirmControl?

    init(site: CanvasPDFAnnotationAttempt.Site, before: [BoardBlock], displayInk: PKDrawing,
         displayed: TutorPlacementUIKitHost.PDFDisplayedSelection,
         current: @escaping @MainActor () -> TutorPlacementUIKitHost.PDFDisplayedSelection?,
         finished: @escaping @MainActor (TutorPlacementUIKitHost.PDFWriteOutcome) -> Void) {
        self.site = site
        self.displayInk = displayInk
        self.displayed = displayed
        self.current = current
        self.finished = finished
        publication = .init(before: before, source: site.source.id, leaf: site.leaf)
    }

    var isStillShowing: Bool { current() == displayed }

    func deliver(_ outcome: TutorPlacementUIKitHost.PDFWriteOutcome) {
        let callback = finished
        finished = nil
        control?.retire()
        callback?(outcome)
    }

    func retire() {
        publication.retire()
        changes = nil
        // Never discard a real synchronous outcome while its callback is active.
        // Retirement prevents future actions; the in-flight action still owns its result.
        control?.retire()
    }
}

@MainActor
fileprivate final class TutorPlacementUIKitDestination: UIHostingController<AnyView> {
    var placementAttempt: TutorPlacementUIKitAttempt?

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        placementAttempt?.destinationAppeared()
    }
}

@MainActor
fileprivate final class TutorPlacementUIKitAttempt: NSObject, UIViewControllerTransitioningDelegate {
    let ticket: TutorPlacementUIKitHost.Ticket
    weak var host: TutorPlacementUIKitHost?
    weak var editor: CanvasController?
    weak var window: UIWindow?
    private weak var scene: UIWindowScene?
    private weak var anchor: UIViewController?
    private var nativeInterval: TutorPlacementUIKitHost.NativeInterval
    weak var presenter: UIViewController?
    weak var destination: TutorPlacementUIKitDestination?
    private weak var ownedTransition: TutorPlacementUIKitController?
    private(set) var startWindowWitness: ObjectIdentifier?
    var fence: TutorPlacementUIKitFence?
    var pdfReview: TutorPlacementUIKitPDFReview?
    weak var previewChild: UIViewController?
    var erasePDFPreview: (@MainActor () -> Void)?
    var previewChanges: AnyCancellable?
    let ownerNow: @MainActor () -> TutorPlacementUIKitHost.Owner?
    let content: @MainActor (TutorPlacementUIKitHost.Ticket) -> AnyView?
    var retired = false
    var nativePresentationFinished = false
    private var didSeeOwnDestination = false

    init(ticket: TutorPlacementUIKitHost.Ticket, host: TutorPlacementUIKitHost, editor: CanvasController,
         window: UIWindow, scene: UIWindowScene, anchor: UIViewController,
         presenter: UIViewController, destination: TutorPlacementUIKitDestination,
         ownerNow: @escaping @MainActor () -> TutorPlacementUIKitHost.Owner?,
         content: @escaping @MainActor (TutorPlacementUIKitHost.Ticket) -> AnyView?) {
        self.ticket = ticket
        self.host = host
        self.editor = editor
        self.window = window
        self.scene = scene
        self.anchor = anchor
        nativeInterval = .init(.init(window: ObjectIdentifier(window), scene: ObjectIdentifier(scene),
                                     anchor: ObjectIdentifier(anchor)))
        self.presenter = presenter
        self.destination = destination
        self.ownerNow = ownerNow
        self.content = content
    }

    var hasNativeContinuity: Bool {
        guard let window, let scene, let anchor, window.windowScene === scene,
              anchor.viewIfLoaded?.window === window else { return false }
        return nativeInterval.permits(.init(window: ObjectIdentifier(window), scene: ObjectIdentifier(scene),
                                            anchor: ObjectIdentifier(anchor)))
    }

    func observeNativeLoss(in window: UIWindow, scene: UIWindowScene) {
        let center = NotificationCenter.default
        // Filter to the original UIKit sender. Never defer the loss through a
        // run-loop delivery that could miss the loss-and-return interval.
        center.addObserver(self, selector: #selector(windowLost(_:)), name: UIWindow.didResignKeyNotification, object: window)
        center.addObserver(self, selector: #selector(windowLost(_:)), name: UIWindow.didBecomeHiddenNotification, object: window)
        center.addObserver(self, selector: #selector(sceneLost(_:)), name: UIScene.willDeactivateNotification, object: scene)
    }

    func revokeNativeContinuity() {
        // Ending observation before an actual UIKit dismissal must also
        // permanently forbid focus, even if the old window returns meanwhile.
        nativeInterval.revoke()
        stopObservingNativeLoss()
    }

    func stopObservingNativeLoss() {
        // The attempt registers only these named, exact-sender observations.
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func windowLost(_ note: Notification) {
        guard let source = note.object as? UIWindow else { return }
        interruptNative(.window(ObjectIdentifier(source)))
    }

    @objc private func sceneLost(_ note: Notification) {
        guard let source = note.object as? UIWindowScene else { return }
        interruptNative(.scene(ObjectIdentifier(source)))
    }

    func interruptNative(_ loss: TutorPlacementUIKitHost.NativeInterval.Loss) {
        guard nativeInterval.interrupt(loss) else { return }
        retired = true
        eraseMountedPDFPreview()
        stopObservingNativeLoss()
        if let host { host.nativeIntervalEnded(self) }
        else {
            // UIKit may still own this exact destination after its desk unmounts.
            Task { @MainActor [weak self] in
                self?.showNeutralClose()
                self?.dismissOwnPresentation()
            }
        }
    }

    func presentationController(forPresented presented: UIViewController, presenting: UIViewController?,
                                source: UIViewController) -> UIPresentationController? {
        guard presented === destination, source === presenter,
              presenting == nil || presenting === presenter else { return nil }
        if let ownedTransition { return ownedTransition }
        let controller = TutorPlacementUIKitController(presentedViewController: presented, presenting: presenting)
        controller.attempt = self
        ownedTransition = controller
        return controller
    }

    func ownsTransition(_ transition: TutorPlacementUIKitController) -> Bool {
        ownedTransition === transition &&
            ObjectIdentifier(transition.presentingViewController) == ticket.presenter &&
            ObjectIdentifier(transition.presentedViewController) == ticket.destination
    }

    func witnessStart(_ transition: TutorPlacementUIKitController) -> Bool {
        guard ownsTransition(transition), let window, ObjectIdentifier(window) == ticket.window,
              presenter?.viewIfLoaded?.window === window else { return false }
        if let attached = transition.containerView?.window, attached !== window { return false }
        if let attached = transition.presentedViewController.viewIfLoaded?.window, attached !== window { return false }
        // Record the actual origin before UIKit can detach the transition views.
        startWindowWitness = ObjectIdentifier(window)
        return true
    }

    func eraseMountedPDFPreview() {
        previewChanges = nil
        let erase = erasePDFPreview
        erasePDFPreview = nil
        previewChild = nil
        erase?()
    }

    func releaseFence(focusWindow: UIWindow? = nil) {
        eraseMountedPDFPreview()
        pdfReview?.retire()
        stopObservingNativeLoss()
        let held = fence
        fence = nil
        held?.restore(focusWindow: focusWindow)
    }

    func ownerlessTerminal(_ transition: TutorPlacementUIKitController) {
        guard ownsTransition(transition), startWindowWitness == ticket.window else { return }
        // UIKit retained the exact attempt even if SwiftUI removed its desk host.
        // Restore only its old view, without claiming focus in a successor desk.
        releaseFence()
    }

    private var liveAppearance: TutorPlacementUIKitHost.DestinationAppearance? {
        guard let destination, let presenter = destination.presentingViewController,
              let actualWindow = destination.viewIfLoaded?.window else { return nil }
        let presenterWindow = presenter.viewIfLoaded?.window
        return .init(destination: ObjectIdentifier(destination),
                     activeChild: presenter.presentedViewController.map(ObjectIdentifier.init),
                     window: ObjectIdentifier(actualWindow),
                     presenterWindow: presenterWindow.map(ObjectIdentifier.init))
    }

    func destinationAppeared() {
        let isFallback = ownedTransition.map(ownsTransition) != true
        guard let appearance = liveAppearance,
              (isFallback || retired) ? appearance.ownsNeutralDestination(ticket) : appearance.ownsVisibleDestination(ticket)
        else { return }
        didSeeOwnDestination = true
        if isFallback {
            retired = true
            showNeutralClose()
            if let host { host.discardUnarmedFallback(self, appearance: appearance) }
            else { dismissOwnPresentation() }
        } else if retired { dismissOwnPresentation() }
    }

    func showNeutralClose() {
        destination?.rootView = AnyView(TutorPlacementNeutralClose { [weak self] in self?.dismissOwnPresentation() })
    }

    func dismissOwnPresentation() {
        guard nativePresentationFinished || didSeeOwnDestination,
              let appearance = liveAppearance,
              retired ? appearance.ownsNeutralDestination(ticket) : appearance.ownsVisibleDestination(ticket),
              let destination, destination.presentedViewController == nil, !destination.isBeingDismissed
        else { return }
        destination.dismiss(animated: true)
    }
}

@MainActor
fileprivate final class TutorPlacementUIKitController: UIPresentationController {
    var attempt: TutorPlacementUIKitAttempt?

    override var shouldRemovePresentersView: Bool { false }
    override var frameOfPresentedViewInContainerView: CGRect { containerView?.bounds ?? .zero }

    override func presentationTransitionWillBegin() {
        super.presentationTransitionWillBegin()
        if let attempt { attempt.host?.nativeWillStart(attempt, transition: self) }
    }

    override func presentationTransitionDidEnd(_ completed: Bool) {
        super.presentationTransitionDidEnd(completed)
        if let attempt, let host = attempt.host {
            host.nativePresentationEnded(attempt, transition: self, completed: completed)
        } else if let attempt, attempt.ownsTransition(self) {
            if completed {
                attempt.nativePresentationFinished = true
                attempt.dismissOwnPresentation()
            } else {
                attempt.ownerlessTerminal(self)
            }
        }
    }

    override func dismissalTransitionDidEnd(_ completed: Bool) {
        super.dismissalTransitionDidEnd(completed)
        if let attempt, let host = attempt.host {
            host.nativeDismissalEnded(attempt, transition: self, completed: completed)
        } else if completed { attempt?.ownerlessTerminal(self) }
    }
}

/// No source/title/assistant text: a revoked cover remains recoverable if
/// UIKit cancels its first dismissal. Close affects only this destination.
private struct TutorPlacementNeutralClose: View {
    let close: @MainActor () -> Void

    var body: some View {
        ZStack {
            Color(uiColor: .systemBackground).ignoresSafeArea().accessibilityHidden(true)
            Button("关闭", role: .cancel) { close() }
                .buttonStyle(.bordered)
                .controlSize(.large)
        }
    }
}

/// Native editor-only input fence. Do not mutate PKCanvasView's own interaction
/// flag (the opening/read-only workflow owns it); disable this controller's root
/// and its exact hardware-pencil interactions. Never resign the whole window.
@MainActor
fileprivate final class TutorPlacementUIKitFence {
    private weak var root: UIView?
    private weak var canvas: PKCanvasView?
    private let pencils: [UIPencilInteraction]
    private let hadFocus: Bool

    static func acquire(editor: CanvasController) -> TutorPlacementUIKitFence? {
        guard let root = editor.viewIfLoaded, root.isUserInteractionEnabled,
              editor.canvas.isDescendant(of: root), editor.canvas.isUserInteractionEnabled else { return nil }
        let canvas = editor.canvas
        let hadFocus = canvas.isFirstResponder
        if hadFocus && !canvas.resignFirstResponder() { return nil }
        let pencils = (root.interactions + canvas.interactions)
            .compactMap { $0 as? UIPencilInteraction }.filter(\.isEnabled)
        for pencil in pencils { pencil.isEnabled = false }
        root.isUserInteractionEnabled = false
        return TutorPlacementUIKitFence(root: root, canvas: canvas, pencils: pencils, hadFocus: hadFocus)
    }

    private init(root: UIView, canvas: PKCanvasView, pencils: [UIPencilInteraction], hadFocus: Bool) {
        self.root = root
        self.canvas = canvas
        self.pencils = pencils
        self.hadFocus = hadFocus
    }

    var isInstalled: Bool {
        root?.isUserInteractionEnabled == false && canvas?.isFirstResponder == false &&
            pencils.allSatisfy { !$0.isEnabled }
    }

    func restore(focusWindow: UIWindow? = nil) {
        guard let root else { return }
        root.isUserInteractionEnabled = true
        for pencil in pencils where pencil.view === root || pencil.view === canvas { pencil.isEnabled = true }
        if hadFocus, let focusWindow, TutorPlacementUIKitHost.foreground(focusWindow),
           let canvas, root.window === focusWindow, canvas.window === focusWindow, canvas.isUserInteractionEnabled {
            canvas.becomeFirstResponder()
        }
    }
}

/// A zero-input attachment locates *this* desk's UIWindow. It does not present,
/// close, count UIKit events, or claim that a missing descendant has dismissed.
struct TutorPlacementUIKitAnchor: UIViewControllerRepresentable {
    let host: TutorPlacementUIKitHost

    @MainActor
    final class Anchor: UIViewController {
        @MainActor
        private final class WindowWitness: UIView {
            weak var anchor: Anchor?

            override func willMove(toWindow newWindow: UIWindow?) {
                if window !== newWindow, let anchor { anchor.host?.anchorWillLeaveWindow(anchor) }
                super.willMove(toWindow: newWindow)
            }
        }

        weak var host: TutorPlacementUIKitHost?

        override func loadView() {
            let transparent = WindowWitness()
            transparent.anchor = self
            transparent.isUserInteractionEnabled = false
            transparent.isAccessibilityElement = false
            view = transparent
        }
    }

    func makeUIViewController(context: Context) -> Anchor {
        let anchor = Anchor()
        anchor.host = host
        host.attach(anchor)
        return anchor
    }

    func updateUIViewController(_ controller: Anchor, context: Context) {}

    static func dismantleUIViewController(_ controller: Anchor, coordinator: ()) {
        controller.host?.detach(controller)
    }
}

#if DEBUG
import PencilKit
import UIKit

/// Experiment only: one native contact on one version-pinned, world-space sheet.
/// Never pass its partial drawing to the notebook writer. A host owns the stage,
/// settles the contact, and commits with the pinned receipt. This class does not
/// replace a surface, synthesize touches, change tools, save, or move the viewport.
@MainActor
final class PagedCanvasGestureGate: PKCanvasView {
    typealias Receipt = PagedRevisionStage.Receipt
    struct Scope: Equatable {
        let revision: Receipt
        let page: UUID
    }
    enum Drain {
        case waitingForNativeInk
        case noChange
        case append([PagedRevisionStage.InkAppend])
        /// Keep the live surface and its pending ink. Never reload or silently clip.
        case preserveSurface
    }

    struct HandoffSeal {
        fileprivate let surface: UUID
        fileprivate let oldScope: Scope
        fileprivate let nativeBytes: Data
        fileprivate let needsCommit: Bool
    }
    enum Handoff {
        case waitingForNativeInk
        /// Keep the actual native view alive for reconciliation. Do not replace
        /// it with an earlier portable file or proceed because a timer elapsed.
        case preserveSurface
        case inspect(HandoffSeal, [PagedRevisionStage.InkAppend])
    }

    private let surfaceIdentity = UUID()
    private var admission: PagedNativeInkGate?
    private var scope: Scope?
    private var liveScope: (() -> Scope?)?
    private var paper: CGRect?
    private var sealed = true
    private var receivedContact = false
    private var ended = false
    private var explicitCancellation = false

    // Native undo gestures must not mutate a partial drawing behind the host.
    // App-level undo/redo must call requestCompleteEditor() before routing them.
    override var undoManager: UndoManager? { nil }

    /// One-shot install onto an already prepared synthetic canvas. Initial ink is
    /// checked against the active sheet; a dirty existing surface is never replaced.
    func arm(_ window: PagedRevisionStage.Window, current: @escaping () -> Scope?) -> Bool {
        let pin = Scope(revision: window.revision, page: window.active)
        // Only arm when UIView owns the very recognizer our override can veto.
        // An SDK which hosts it on a private subview must use the complete editor.
        guard admission == nil, self.window == nil, drawingGestureRecognizer.state == .possible,
              drawingGestureRecognizer.view === self, current() == pin,
              let sheet = window.sheets.first(where: { $0.id == pin.page }),
              (0..<NotePages.limit).contains(sheet.index),
              let proof = PagedNativeInkGate.bind(self, to: window) else { return false }
        scope = pin
        liveScope = current
        paper = CGRect(origin: CGPoint(x: 0, y: CGFloat(sheet.index) * NotePages.pitch), size: NotePages.size)
        admission = proof
        sealed = false
        return true
    }

    /// A recognizer's location(in: this scroll view) is in its bounds coordinates
    /// (already includes contentOffset). This experiment uses world-space drawings,
    /// with no inkOrigin or per-sheet translation. Never use this for a stroke path.
    static func paperPoint(at location: CGPoint, zoom: CGFloat, frame: CGRect) -> CGPoint? {
        guard zoom.isFinite, zoom > 0, location.x.isFinite, location.y.isFinite else { return nil }
        let world = CGPoint(x: location.x / zoom, y: location.y / zoom)
        guard world.x.isFinite, world.y.isFinite, frame.contains(world) else { return nil }
        return CGPoint(x: world.x - frame.minX, y: world.y - frame.minY)
    }

    // Also callable from a synthetic test without fabricating UIKit events.
    // A second contact is not admitted until the host has settled the first and
    // constructed a fresh version-pinned probe. An eraser/lasso routes to the full
    // editor before PencilKit can apply the destructive change.
    func admitContact(at location: CGPoint) -> Bool {
        guard !sealed, !receivedContact, let scope, liveScope?() == scope,
              tool is PKInkingTool, let paper,
              Self.paperPoint(at: location, zoom: zoomScale, frame: paper) != nil else {
            sealed = true
            return false
        }
        receivedContact = true
        return true
    }

    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard super.gestureRecognizerShouldBegin(recognizer) else { return false }
        guard recognizer === drawingGestureRecognizer else { return true }
        return admitContact(at: recognizer.location(in: self))
    }

    /// Tool selection, lock, rollover, navigation, export or undo: freeze admission
    /// BEFORE changing the tool/scope. Do not disable a recognizer mid-contact.
    func requestCompleteEditor() { sealed = true }

    /// Forward only canvasViewDidEndUsingTool from this same native surface.
    /// End may precede the final drawing change; it is NOT a durable edit receipt.
    func nativeContactEnded(_ source: PKCanvasView) {
        guard source === self, receivedContact else { return }
        ended = true
    }

    /// Explicit cancellation routes to reconciliation, never to "unchanged":
    /// PencilKit may still deliver a final drawing callback after cancellation.
    /// A host must retain the original view and confirm any remaining ink.
    func nativeContactCancelled(_ source: PKCanvasView) {
        guard source === self, receivedContact else { return }
        explicitCancellation = true
        sealed = true
    }

    func prepareHandoff() -> Handoff {
        guard let scope else { return .preserveSurface }
        let edits: [PagedRevisionStage.InkAppend]
        switch pending() {
        case .waitingForNativeInk: return .waitingForNativeInk
        case .preserveSurface: return .preserveSurface
        case .noChange: edits = []
        case .append(let pending): edits = pending
        }
        let bytes = drawing.dataRepresentation()
        guard bytes.count <= 4 * 1024 * 1024 else { return .preserveSurface }
        return .inspect(HandoffSeal(surface: surfaceIdentity, oldScope: scope, nativeBytes: bytes,
                                    needsCommit: !edits.isEmpty), edits)
    }

    /// The host presents the receipt from the exact commit it just awaited,
    /// and an authenticated complete readback from that receipt. Still never
    /// removes a view, installs a drawing, or changes a workspace here.
    func confirmsHandoff(_ seal: HandoffSeal, committed: Receipt,
                         verified: PagedRevisionStage.CompleteHandoff) -> Bool {
        guard sealed, !explicitCancellation, seal.surface == surfaceIdentity,
              scope == seal.oldScope, liveScope?() == seal.oldScope,
              verified.archive.revision == committed, verified.active.id == seal.oldScope.page
        else { return false }
        if seal.needsCommit {
            guard committed.isLaterInSameStage(than: seal.oldScope.revision) else { return false }
        } else {
            guard committed == seal.oldScope.revision else { return false }
        }
        // The last original view check must be synchronous with a potential
        // handoff. A late PencilKit append or recolour invalidates the proof.
        return drawing.dataRepresentation() == seal.nativeBytes &&
            verified.active.drawing.dataRepresentation() == seal.nativeBytes
    }

    /// Call only at a frozen transition boundary. The page lock survives scroll,
    /// zoom and subsequent focus changes. Late ink may require another drain.
    /// An append is a candidate for CAS, never authority to discard the surface.
    func pending() -> Drain {
        guard sealed else { return .waitingForNativeInk }
        guard !explicitCancellation else { return .preserveSurface }
        guard let scope, liveScope?() == scope, let admission, let paper else { return .preserveSurface }
        if receivedContact && !ended { return .waitingForNativeInk }
        switch admission.classify(self, current: scope.revision, active: scope.page) {
        case .unchanged:
            // Empty contact, late materialization and cancelled ink cannot be
            // distinguished from didEnd alone. Retain the view until reconciled.
            return receivedContact ? .waitingForNativeInk : .noChange
        case .append(let edits):
            guard receivedContact, ended, edits.count == 1, let edit = edits.first,
                  edit.sheet == scope.page, let first = edit.stroke.path.first else { return .preserveSurface }
            let origin = first.location.applying(edit.stroke.transform)
            let bounds = edit.stroke.renderBounds
            guard origin.x.isFinite, origin.y.isFinite, paper.contains(origin),
                  !bounds.isNull, !bounds.isInfinite, !bounds.isEmpty,
                  paper.contains(bounds) else { return .preserveSurface }
            return .append(edits) // unmodified native stroke in world coordinates
        case .needsCompleteEditor:
            return .preserveSurface
        }
    }
}
#endif

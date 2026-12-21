import Observation
import PencilKit
import SwiftUI

@MainActor
final class CanvasPencilInput {
    fileprivate var usingTool = false
    fileprivate var settlingTool = false
    fileprivate var toolSequence = 0
    fileprivate var observedDrawing = PKDrawing()
    fileprivate var needsToolRefresh = false
    fileprivate var originalInk = [CanvasController.AppearanceKey: PKInk]()
    fileprivate var nativeContact: CanvasController.NativeContact?
    fileprivate var applyingInkAppearance = false
    fileprivate var contactCount = 0
    fileprivate var proposal: CanvasController.ShapeProposal?
}

// UI-only edge signals, owned by a single controller. Pencil samples, drawings
// and UndoManager stay in UIKit; observing a shape affordance must not subscribe
// a view to every callback (or to undo availability and contact changes).
@MainActor
@Observable
final class CanvasInkControlState {
    private(set) var offersShape = false
    private(set) var busy = false
    private(set) var recordingLocked = false
    private var hasUndo = false
    private var hasRedo = false
    private var layoutBarrier: HistoryBarrier?

    enum HistoryBarrier: Equatable {
        case ink, recording, zoom, object, transaction
        static func current(ink: Bool, recording: Bool, layout: Self?) -> Self? {
            if ink { return .ink }
            if recording { return .recording }
            return layout
        }
        var hint: String {
            switch self {
            case .ink: return String(localized: "等这一笔完成后再试。")
            case .recording: return String(localized: "当前音频操作结束后再试。")
            case .zoom, .object: return String(localized: "等当前手势完成后再试。")
            case .transaction: return String(localized: "等当前笔记操作完成后再试。")
            }
        }
    }
    var historyBarrier: HistoryBarrier? {
        HistoryBarrier.current(ink: busy, recording: recordingLocked, layout: layoutBarrier)
    }
    var canUndo: Bool { hasUndo && historyBarrier == nil }
    var canRedo: Bool { hasRedo && historyBarrier == nil }

    func updateLayoutBarrier(_ next: HistoryBarrier?) {
        if layoutBarrier != next { layoutBarrier = next }
    }

    func updateShape(_ visible: Bool) {
        if offersShape != visible { offersShape = visible }
    }

    func updateBusy(_ value: Bool) {
        if busy != value { busy = value }
    }

    func updateRecordingLock(_ value: Bool) {
        if recordingLocked != value { recordingLocked = value }
    }

    func updateHistory(undo: Bool, redo: Bool) {
        if hasUndo != undo { hasUndo = undo }
        if hasRedo != redo { hasRedo = redo }
    }
}

extension CanvasController {
    var inkBusy: Bool { pencilInput.usingTool || pencilInput.settlingTool || trace.trackingInput }
    var hasNativeContact: Bool { pencilInput.nativeContact != nil }
    private(set) var observedDrawing: PKDrawing {
        get { pencilInput.observedDrawing }
        set { pencilInput.observedDrawing = newValue }
    }
    var originalInk: [AppearanceKey: PKInk] { pencilInput.originalInk }
    private(set) var shapeProposal: ShapeProposal? {
        get { pencilInput.proposal }
        set {
            pencilInput.proposal = newValue
            inkControls.updateShape(newValue != nil)
        }
    }

    // PencilKit runs in a fixed light appearance so it cannot also adjust colored ink.
    // Keep the stored ink separate from its on-screen substitute even when
    // several imported strokes share the same creation date.
    struct InkIdentity: Hashable {
        let date: Date
        let seed: UInt32
        init(_ stroke: PKStroke) {
            date = stroke.path.creationDate
            seed = stroke.randomSeed
        }
    }
    struct AppearanceKey: Hashable {
        let identity: InkIdentity
        let type: String
        let count: Int
        let firstX: CGFloat
        let firstY: CGFloat
        let lastX: CGFloat
        let lastY: CGFloat

        init(_ stroke: PKStroke) {
            identity = InkIdentity(stroke)
            type = stroke.ink.inkType.rawValue
            count = stroke.path.count
            let first = stroke.path.first?.location ?? .zero
            let last = stroke.path.last?.location ?? .zero
            firstX = first.x
            firstY = first.y
            lastX = last.x
            lastY = last.y
        }
    }
    fileprivate struct NativeContact {
        let start: Int
        let ink: PKInk
        var ended = false
    }
    var nativeDrawing: PKDrawing {
        Self.canonicalInk(canvas.drawing, origin: inkOrigin, originalInk: originalInk)
    }

    nonisolated static func canonicalInk(_ drawing: PKDrawing, origin: CGPoint,
                                                  originalInk: [AppearanceKey: PKInk]) -> PKDrawing {
        let native = origin == .zero ? drawing : drawing.transformed(
            using: CGAffineTransform(translationX: -origin.x, y: -origin.y))
        guard !originalInk.isEmpty else { return native }
        var strokes = native.strokes
        for i in strokes.indices {
            if let ink = originalInk[AppearanceKey(strokes[i])],
               Self.sameDisplayColor(strokes[i].ink.color, Paper.displayInk(ink.color, dark: true)) {
                strokes[i].ink = ink
            }
        }
        return PKDrawing(strokes: strokes)
    }

    private nonisolated static func sameDisplayColor(_ first: UIColor, _ second: UIColor) -> Bool {
        // PencilKit may round-trip equivalent gray or RGB color spaces.
        first.inkHex == second.inkHex && abs(first.cgColor.alpha - second.cgColor.alpha) < 0.0001
    }

    private func displayDrawing(_ source: PKDrawing, remember: Bool = true) -> PKDrawing {
        if remember { pencilInput.originalInk.removeAll(keepingCapacity: true) }
        guard darkPaper else { return source }
        var strokes = source.strokes
        var keys = Set<AppearanceKey>()
        var ambiguous = Set<AppearanceKey>()
        for stroke in strokes {
            let key = AppearanceKey(stroke)
            if !keys.insert(key).inserted { ambiguous.insert(key) }
        }
        for i in strokes.indices {
            let stroke = strokes[i]
            let key = AppearanceKey(stroke)
            let color = Paper.displayInk(stroke.ink.color, dark: true)
            // The native display can make a black stroke look identical to a
            // real white one. Fall back to the true color for ambiguous paths.
            guard !ambiguous.contains(key), !color.isEqual(stroke.ink.color) else { continue }
            if remember { pencilInput.originalInk[key] = stroke.ink }
            strokes[i].ink = PKInk(stroke.ink.inkType, color: color)
        }
        return PKDrawing(strokes: strokes)
    }

    func setFingerDrawing(_ enabled: Bool) {
        fingerDrawing = enabled
        trace.includeFinger = enabled && instrument != .move && instrument != .text
        let editing = instrument == .move || instrument == .text
        let canSelect = instrument != .text && (editing || !enabled || voice.itemID != nil || voice.capturing)
        let canType = instrument == .text
        if typeTap.isEnabled != canType { typeTap.isEnabled = canType }
        let canDrag = instrument == .move || (!enabled && !canType)
        if drag.isEnabled != canDrag { drag.isEnabled = canDrag }
        if pick.isEnabled != canSelect { pick.isEnabled = canSelect }
        let canOpen = instrument == .move || (!enabled && instrument != .text)
        if double.isEnabled != canOpen { double.isEnabled = canOpen }
        let policy: PKCanvasViewDrawingPolicy = enabled ? .anyInput : .pencilOnly
        if canvas.drawingPolicy != policy { canvas.drawingPolicy = policy }
        let minimum = enabled && instrument != .move && instrument != .text ? 2 : 1
        if canvas.panGestureRecognizer.minimumNumberOfTouches != minimum {
            canvas.panGestureRecognizer.minimumNumberOfTouches = minimum
        }
    }

    var observesNativeKnot: Bool { askGesture && instrument == .pen && !canvas.isRulerActive }

    func synchronizeAppearance() {
        guard isViewLoaded else { return }
        if paper.isDark(in: background.paperTraits) != darkPaper { refreshAppearance() }
    }

    func refreshAppearance() {
        let next = paper.isDark(in: background.paperTraits)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        background.refreshPaper()
        background.position(canvas, offset: worldOffset)
        refreshCanvasTextInk()
        guard next != darkPaper, !pencilInput.usingTool, !pencilInput.settlingTool else { return }
        // Reconstruct original ink under the old mapping before changing it.
        rememberNativeInk(canvas)
        let source = nativeDrawing
        setDarkPaper(next)
        if !source.strokes.isEmpty { installNative(source, appearanceOnly: true) }
        cursor.hideTip()
        refreshToolInk()
    }

    private func refreshToolInk() {
        canvas.tool = tools.tool(instrument, on: darkPaper ? .dark : .plain)
        cursor.color = Paper.displayInk(tools.baseColor(instrument), dark: darkPaper)
    }

    func configureTool() {
        guard !pencilInput.usingTool, !pencilInput.settlingTool else { pencilInput.needsToolRefresh = true; return }
        pencilInput.needsToolRefresh = false
        cursor.hideTip()
        shapeProposal = nil
        inkAssist.cancel()
        refreshToolInk()
        cursor.settings = tools
        cursor.tool = instrument
        let editing = instrument == .move || instrument == .text
        if #available(iOS 18.0, *) { canvas.isDrawingEnabled = !editing }
        else { canvas.drawingGestureRecognizer.isEnabled = !editing }
        if !editing, selected != nil { selected = nil }
        setFingerDrawing(fingerDrawing)
    }

    func install(_ drawing: PKDrawing, slotEdit edit: InkSlotEdit? = nil) {
        shapeProposal = nil
        if let edit, let index = strokeIndex, !darkPaper, originalInk.isEmpty,
           let native = patchedNative(drawing, edit: edit) {
            let old = canvas.drawing
            pencilInput.nativeContact = nil
            publishNative(native)
            // PencilKit may replace the assigned drawing. Never carry the
            // receipt through a normalization that cannot be proved identical.
            if observedDrawing != native ||
                !index.advance(from: old, to: observedDrawing, edit: edit, groups: inkGroups) {
                strokeIndex = nil
            } else { voice.invalidateInk() }
        } else {
            strokeIndex = nil
            installNative(drawing)
        }
        canvas.accessibilityValue = String(drawing.strokes.count)
    }

    /// Keep precisely the previously displayed native strokes for untouched
    /// slots. Project only changed canonical ink. Dark-paper recoloring can
    /// affect an untouched colliding key, so it deliberately takes the full path.
    private func patchedNative(_ next: PKDrawing, edit: InkSlotEdit) -> PKDrawing? {
        let prior = canvas.drawing
        guard prior == observedDrawing else { return nil }
        var native = prior.strokes
        let world = next.strokes
        guard edit.fits(from: native.count, to: world.count) else { return nil }
        let translation = CGAffineTransform(translationX: inkOrigin.x, y: inkOrigin.y)
        switch edit {
        case .replace(let slots):
            let patches = PKDrawing(strokes: slots.map { world[$0] }).transformed(using: translation).strokes
            guard patches.count == slots.count else { return nil }
            for (slot, patch) in zip(slots, patches) { native[slot] = patch }
        case .remove(let slots):
            // Compact once even when thousands of disjoint slots were selected.
            native = native.enumerated().compactMap { slots.contains($0.offset) ? nil : $0.element }
        case .append(let count):
            let patches = PKDrawing(strokes: Array(world.suffix(count))).transformed(using: translation).strokes
            guard patches.count == count else { return nil }
            native.append(contentsOf: patches)
        }
        return PKDrawing(strokes: native)
    }

    private func installNative(_ source: PKDrawing, appearanceOnly: Bool = false) {
        let wasAdapted = !originalInk.isEmpty
        let display = displayDrawing(source)
        if appearanceOnly && !wasAdapted && originalInk.isEmpty { return }
        if !appearanceOnly { pencilInput.nativeContact = nil }
        publishNative(display.transformed(using: CGAffineTransform(translationX: inkOrigin.x, y: inkOrigin.y)))
    }

    private func publishNative(_ native: PKDrawing) {
        let wasApplying = pencilInput.applyingInkAppearance
        pencilInput.applyingInkAppearance = true
        defer { pencilInput.applyingInkAppearance = wasApplying }
        let registrar = canvas.undoManager
        registrar?.disableUndoRegistration()
        defer { registrar?.enableUndoRegistration() }
        canvas.drawing = native
        observedDrawing = canvas.drawing
    }

    func appendInk(_ stroke: PKStroke) {
        voice.wrote(stroke)
        var next = drawing
        next.strokes.append(stroke)
        if pages == nil { commitInk(next, slotEdit: .append(1)) }
        else { replaceInk(next) } // Page clipping can change more than the appended stroke.
    }

    func replaceInk(_ next: PKDrawing) {
        guard let pages else { commitInk(next); return }
        let cleaned = next.strokes.compactMap { stroke -> PKStroke? in
            let sheet = pages.frame(pages.index(stroke.renderBounds.midY))
            return sheet.contains(stroke.renderBounds) ? stroke : pages.bounded(stroke)
        }
        commitInk(PKDrawing(strokes: cleaned))
    }

    func commitInk(_ next: PKDrawing, restoringSheets: NotePages? = nil, slotEdit: InkSlotEdit? = nil) {
        let previous = drawing
        let previousSheets = pages
        if let restoringSheets, pages != restoringSheets {
            setPageLayout(restoringSheets)
            constrainPages()
        }
        install(next, slotEdit: slotEdit)
        promoteReserveIfNeeded()
        inkSelection = nil
        history.registerUndo(withTarget: self) { target in
            target.commitInk(previous, restoringSheets: previousSheets)
        }
        changed()
        updateHistory()
    }

    func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
        captureNativeChanges()
        pencilInput.usingTool = true
        pencilInput.settlingTool = false
        inkControls.updateBusy(inkBusy)
        pencilInput.toolSequence &+= 1
        pencilInput.nativeContact = nil
        pencilInput.contactCount = canvasView.drawing.strokes.count
        if pages != nil {
            pageLayoutState.beginContact(pencilInput.contactCount)
            if showPageTools && (instrument == .pen || instrument == .marker) { showPageTools = false }
        }
        guard darkPaper, instrument == .pen || instrument == .marker,
              let pen = canvasView.tool as? PKInkingTool else { return }
        let source = tools.baseColor(instrument)
        guard !Paper.displayInk(source, dark: true).isEqual(source) else { return }
        // Capture the chosen ink at contact, never infer it from a white stroke
        // or from the tool selected when PencilKit eventually finishes.
        pencilInput.nativeContact = NativeContact(start: canvasView.drawing.strokes.count,
                                      ink: PKInk(pen.inkType, color: source))
    }

    func rememberNativeInk(_ view: PKCanvasView) {
        guard let contact = pencilInput.nativeContact else { return }
        let strokes = view.drawing.strokes
        guard strokes.count > contact.start else { return }
        for stroke in strokes.dropFirst(contact.start) {
            pencilInput.originalInk[AppearanceKey(stroke)] = contact.ink
        }
        // Drawing-change callbacks may arrive before or after the tool-end event.
        if contact.ended {
            pencilInput.nativeContact = nil
            // The final white display stroke can arrive after the paper has
            // already returned to light. Restore the captured source now.
            if !darkPaper { installNative(nativeDrawing, appearanceOnly: true) }
        }
    }

    func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
        pencilInput.usingTool = false
        pencilInput.settlingTool = true
        inkControls.updateBusy(inkBusy)
        pencilInput.nativeContact?.ended = true
        captureNativeChanges()
        // PencilKit may report drawing changes on either side of tool end.
        // Never clear an active stroke, or reload a remote file during handoff.
        let token = pencilInput.toolSequence
        DispatchQueue.main.async { [weak self] in
            guard let self, self.pencilInput.toolSequence == token else { return }
            self.captureNativeChanges()
            self.pencilInput.settlingTool = false
            self.inkControls.updateBusy(self.inkBusy)
            if self.pencilInput.needsToolRefresh { self.configureTool() }
            self.synchronizeAppearance()
        }
    }

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        guard !pencilInput.applyingInkAppearance else { return }
        captureNativeChanges()
    }

    func captureNativeChanges() {
        guard ready, !pencilInput.applyingInkAppearance else { return }
        if pages != nil, !pencilInput.usingTool, !pageLayoutState.isCheckingBounds { settlePageInk() }
        let priorCount = observedDrawing.strokes.count
        let modified = hasUnreportedInk
        rememberNativeInk(canvas)
        guard modified else { return }
        observedDrawing = canvas.drawing
        strokeIndex = nil
        inkSelection = nil
        shapeProposal = nil
        if voice.capturing {
            for stroke in observedDrawing.strokes.dropFirst(priorCount) { voice.wrote(stroke) }
        }
        let count = observedDrawing.strokes.count
        canvas.accessibilityValue = String(count)
        // PencilKit can change its drawing outside a regular pen/marker
        // transaction. Undo, erasing, corrections of existing paths and
        // programmatic edits belong on the full-checkpoint path.
        let mayAppend = (pencilInput.usingTool || pencilInput.settlingTool) && (instrument == .pen || instrument == .marker) &&
            count > priorCount && !history.isUndoing && !history.isRedoing
        changed(incremental: mayAppend)
        updateHistory()
    }

    func proposeShape(_ shape: InkModel.Shape) {
        let sequence = pencilInput.toolSequence
        let count = pencilInput.contactCount
        DispatchQueue.main.async { [weak self] in
            guard let self, sequence == self.pencilInput.toolSequence, !self.pencilInput.usingTool,
                  self.canvas.drawing.strokes.count == count + 1 else { return }
            self.captureNativeChanges()
            self.shapeProposal = ShapeProposal(shape: shape, sequence: sequence, original: self.canvas.drawing)
        }
    }

    func applyShape() {
        defer { shapeProposal = nil }
        guard let proposal = shapeProposal, pencilInput.toolSequence == proposal.sequence, !inkBusy,
              proposal.original == canvas.drawing else { return }
        var result = drawing
        guard let old = result.strokes.last, let first = old.path.first else { return }
        let vertices = proposal.shape.vertices
        let controls = vertices.flatMap { [$0, $0, $0] }.enumerated().map { index, point in
            PKStrokePoint(location: point, timeOffset: Double(index) * 0.005,
                          size: first.size, opacity: first.opacity, force: first.force,
                          azimuth: first.azimuth, altitude: first.altitude)
        }
        let path = PKStrokePath(controlPoints: controls, creationDate: old.path.creationDate)
        result.strokes[result.strokes.count - 1] = PKStroke(ink: old.ink, path: path, transform: .identity,
                                                            mask: nil, randomSeed: old.randomSeed)
        replaceInk(result)
    }

    func beginInkContact() {
        shapeProposal = nil
        pencilInput.contactCount = canvas.drawing.strokes.count
    }
}

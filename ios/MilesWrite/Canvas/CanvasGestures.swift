import Combine
import PencilKit
import SwiftUI
import PDFKit

@MainActor
final class CanvasObjectGesture {
    fileprivate var preview: BoardBlock?
    fileprivate var source: BoardBlock?
    fileprivate weak var owner: UIGestureRecognizer?
    fileprivate var focus = CGPoint.zero
}

extension CanvasController {
    private(set) var moving: BoardBlock? {
        get { objectGesture.preview }
        set {
            let hadPreview = objectGesture.preview != nil
            objectGesture.preview = newValue
            if newValue == nil { movingSlot = nil }
            if hadPreview != (newValue != nil) { refreshHistoryLayoutEdge() }
        }
    }

    private(set) var transformSource: BoardBlock? {
        get { objectGesture.source }
        set {
            let wasActive = objectGesture.source != nil
            objectGesture.source = newValue
            if wasActive != (newValue != nil) { refreshHistoryLayoutEdge() }
        }
    }

    private func requiresTransformSelection(_ block: BoardBlock) -> Bool {
        // Paper navigation must not depend on the format of the underlying
        // attachment. Require an explicit selection for ordinary board objects,
        // including office files, books and videos. Keep the existing question
        // card policy and one-finger playback/placement paths independent.
        if block.kind == .image || block.kind == .recording { return true }
        return questionCard(block.id) == nil
    }

    func target(for gesture: UIGestureRecognizer) -> BoardBlock? {
        guard !typingOnCanvas, gesture.numberOfTouches == 2, !isFocused || instrument == .move else { return nil }
        // A selected image/diagram, text or table can be smaller than the fingers' span.
        if instrument == .move, let selected, let center = hit(point(gesture)), center.id == selected,
           questionCard(center.id)?.locked != true, [.image, .text, .sheet].contains(center.kind) { return center }
        let targets = (0..<2).compactMap { i -> BoardBlock? in
            let p = gesture.location(ofTouch: i, in: canvas)
            return hit(CGPoint(x: p.x / canvas.zoomScale - inkOrigin.x, y: p.y / canvas.zoomScale - inkOrigin.y))
        }
        guard targets.count == 2, targets[0].id == targets[1].id, !targets[0].continuousPDF,
              targets[0].recording?.locked != true,
              questionCard(targets[0].id) == nil || (instrument == .move && questionCard(targets[0].id)?.locked != true) else { return nil }
        let block = targets[0]
        if requiresTransformSelection(block) && (instrument != .move || selected != block.id) { return nil }
        return block
    }

    @objc func turnObject(_ gesture: UIRotationGestureRecognizer) { transformObject(gesture) }

    private func transformObject(_ gesture: UIGestureRecognizer) {
        if gesture.state == .began { tutorWriting.pause() }
        if gesture.state == .began, transformSource == nil {
            guard !zoomingBoard, let block = target(for: gesture) else { return }
            DeviceEvents.record(.object)
            cancelDraggingForPinch()
            transformSource = block
            objectGesture.owner = gesture
            objectGesture.focus = point(gesture)
            if selected != block.id { selected = block.id } // Question-card selection keeps its existing behavior.
            moving = block
            canvas.panGestureRecognizer.isEnabled = false
            pinch.scale = 1
            turn.rotation = 0
        }
        guard let source = transformSource else { return }
        switch gesture.state {
        case .changed:
            let scale = (gesture as? UIPinchGestureRecognizer)?.scale ?? pinch.scale
            let angle = (gesture as? UIRotationGestureRecognizer)?.rotation ?? turn.rotation
            guard gesture.numberOfTouches == 2, scale.isFinite, scale > 0, angle.isFinite else { return }
            let minimum = max(0.01, 32 / max(1, min(source.frame.width, source.frame.height)))
            let zoom = min(32768 / max(source.frame.width, source.frame.height), max(minimum, scale))
            let delta = CGPoint(x: source.frame.midX-objectGesture.focus.x, y: source.frame.midY-objectGesture.focus.y)
                .applying(CGAffineTransform(rotationAngle: angle))
            var item = source
            item.rotation = atan2(sin(source.rotation + angle), cos(source.rotation + angle))
            item.frame.size = CGSize(width: source.frame.width * zoom, height: source.frame.height * zoom)
            if item.kind == .text { item.size = min(96, max(8, source.size * zoom)) }
            let p = point(gesture)
            item.center(at: CGPoint(x: p.x + zoom*delta.x, y: p.y + zoom*delta.y))
            guard item.valid else { return }
            moving = item
            meter.tick(lowPower: lowPower, action: .zoom)
            positionObjects()
        case .ended, .failed, .cancelled:
            // Pinch and rotation can recognize together. A late cancellation of
            // the secondary recognizer must not clear or commit the owner's edit.
            guard objectGesture.owner === gesture else { return }
            let result = moving
            objectGesture.owner = nil
            transformSource = nil
            moving = nil
            canvas.panGestureRecognizer.isEnabled = true
            if gesture.state == .ended, let result, result != source { commitTransform(result) }
            positionObjects()
        default: break
        }
    }

    @objc func magnify(_ gesture: UIPinchGestureRecognizer) {
        if transformSource != nil || (gesture.state == .began && target(for: gesture) != nil) {
            transformObject(gesture)
            return
        }
        switch gesture.state {
        case .began:
            if gesture.numberOfTouches == 2 {
                cancelDraggingForPinch()
                beginBoardZoom(at: gesture.location(in: view))
            }
        case .changed:
            updateBoardZoom(scale: gesture.scale, at: gesture.location(in: view), touches: gesture.numberOfTouches)
        case .ended, .cancelled, .failed:
            if isFocused && zoomingBoard && gesture.state == .ended && gesture.scale < 0.62 {
                confirmFocusExit = true
            }
            endBoardZoom()
        default: break
        }
    }

    func point(_ gesture: UIGestureRecognizer) -> CGPoint {
        let location = gesture.location(in: canvas)
        return CGPoint(x: location.x / canvas.zoomScale - inkOrigin.x, y: location.y / canvas.zoomScale - inkOrigin.y)
    }
    // In text mode one paper tap belongs to the inline editor. A simultaneous
    // canvas tap can request its own edit menu as the keyboard is appearing.
    func gestureRecognizer(_ gesture: UIGestureRecognizer,
                           shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        guard gesture === typeTap, instrument == .text, let tap = other as? UITapGestureRecognizer,
              tap.numberOfTapsRequired == 1, tap.numberOfTouchesRequired == 1,
              let host = tap.view else { return false }
        return host === canvas || host.isDescendant(of: canvas)
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        g === trace || other === trace || g === pinch || other === pinch
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if (gestureRecognizer === pinch || gestureRecognizer === turn) && trace.pencilInContact { return false }
        if gestureRecognizer === turn { return !zoomingBoard && (transformSource != nil || target(for: turn) != nil) }
        if gestureRecognizer === drag { return objectDragTarget(at: point(drag)) != nil }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if let editor = textEditor, let v = touch.view, v === editor || v.isDescendant(of: editor) {
            return gestureRecognizer === pinch // UIKit owns selection; two fingers may still zoom the paper.
        }
        if gestureRecognizer === typeTap {
            guard ready, instrument == .text, let hit = touch.view else { return false }
            // With native drawing disabled PencilKit may pass through an
            // empty sheet to the controller. Never intercept editor controls.
            return hit === view || hit === canvas || hit.isDescendant(of: canvas)
        }
        if gestureRecognizer === trace {
            if let hit = touch.view, isQuestionButton(hit) { return false }
            // Ignore palm and navigation touches *before* the recognizer starts.
            // A rejected finger must not fail the next Pencil contact.
            guard touch.type == .pencil || (touch.type == .direct && trace.includeFinger && !trace.pencilInContact),
                  instrument != .move, instrument != .text, !hasActiveSurface else { return false }
            restoreIfNeeded()
            guard ready else { return false }
            alignInkSurface()
            trace.zoom = canvas.zoomScale
            paletteStroke = palette ? touch : nil
            return true
        }
        if gestureRecognizer === drag && palette { return false }
        if gestureRecognizer === drag && instrument != .move { return touch.type == .direct }
        if gestureRecognizer === pick || gestureRecognizer === double {
            // The stroke recognizer may close the palette before a simultaneous
            // recording tap sees the same contact. Reject either ordering.
            if trace.includeFinger && (palette || touch === paletteStroke) { return false }
            return touch.type != .pencil || instrument == .move || instrument == .text
        }
        return true
    }

    var canToggleRuler: Bool {
        ready && !inkBusy && !zoomingBoard && transformSource == nil
    }

    @objc func toggleRuler() {
        setRuler(!canvas.isRulerActive)
    }

    func setRuler(_ enabled: Bool) {
        guard canToggleRuler, canvas.isRulerActive != enabled else { return }
        // Publish only this occasional UI state transition, never per stroke.
        // The native ruler remains the sole state source for the gesture and palette.
        objectWillChange.send()
        canvas.isRulerActive = enabled
        if canvas.isRulerActive && (instrument == .move || instrument == .text || instrument == .lasso) {
            instrument = .pen
        }
        configureTool()
        UIAccessibility.post(notification: .announcement, argument: canvas.isRulerActive
            ? String(localized: "直尺已打开", table: "Canvas") : String(localized: "直尺已关闭", table: "Canvas"))
    }

    @objc func tap(_ gesture: UITapGestureRecognizer) {
        tutorWriting.pause()
        finishCanvasText()
        if palette {
            palette = false
            // Dismissing the panel must never operate a recording or select
            // an object underneath. Drawing begins on its own input path.
            if gesture !== typeTap || hit(point(gesture)) != nil { return }
        }
        let position = point(gesture)
        let touched = hit(position)
        if let item = touched, questionCard(item.id) != nil {
            selected = item.id
            if gesture === double { openSelected = true }
            return
        }
        if let item = touched, item.kind == .recording {
            let delta = CGPoint(x: position.x-item.frame.midX, y: position.y-item.frame.midY)
                .applying(CGAffineTransform(rotationAngle: -item.rotation))
            let x = delta.x / item.frame.width + 0.5, y = delta.y / item.frame.height + 0.5
            if voice.isCapturing(item.id) {
                if y > 0.61 {
                    if x > 0.82 { voice.finish() }
                    else if x > 0.64 { voice.togglePause() }
                    else if x > 0.46 { voice.mark() }
                }
                return
            }
            guard let note = item.recording else { return }
            // A first single tap on the waveform in the object tool can
            // select an inactive, unlocked, saved card without changing any
            // review or playback session. Its explicit controls, a subsequent
            // waveform tap, and an already playing card keep their audio role.
            if gesture !== double, instrument == .move, selected != item.id,
               ready, !inkBusy, !committingNotebookEdit, !zoomingBoard,
               moving == nil, transformSource == nil,
               !note.locked, !voice.locked, blocks.contains(where: { $0.id == item.id }),
               !(voice.itemID == item.id && voice.playing), (0.3...0.65).contains(y) {
                selected = item.id
                return
            }
            guard voice.selectForReview(item) else { return }
            if instrument == .move { selected = item.id }
            if y < 0.3 || (y > 0.65 && x > 0.78) { voice.expanded = true }
            else if y > 0.65 {
                if x < 0.42 { voice.seek(voice.elapsed-15) }
                else if x > 0.58 { voice.seek(voice.elapsed+15) }
                else { voice.togglePlay() }
            } else { voice.seek(note.duration * Double(max(0,min(1,(x-0.04)/0.92))), start: true) }
            return
        }
        if gesture === typeTap {
            #if DEBUG && targetEnvironment(simulator)
            traceTextFocus("tap")
            #endif
            guard ready, instrument == .text, !zoomingBoard, !canvas.isDragging else { return }
            if store.practiceLayout { textPoint = position }
            else { beginCanvasText(at: position, afterViewUpdate: true) }
            return
        }
        if gesture === pick, voice.tapInk(position) { return }
        if let touched, touched.pdfSizes != nil, let index = blocks.firstIndex(where: { $0.id == touched.id }),
           blocks[index].page != touched.page {
            setDocumentPage(touched.page, at: index)
            changed(blocks[index].continuousPDF ? .readingPage : .content(scope: .all))
        }
        selected = touched?.id
        if gesture === double && selected != nil {
            if activeBlock?.kind == .text { textPoint = point(gesture) }
            else { openSelected = true }
        }
    }
    private func cancelDraggingForPinch() {
        // A staggered pinch may have started a one-finger drag preview. Drop
        // that preview before either the board or the selected object takes over.
        if drag.state == .began || drag.state == .changed {
            drag.isEnabled = false
            drag.isEnabled = true
        }
        if moving != nil { moving = nil; positionObjects() }
    }

    // Writing tools reserve finger drags for paper navigation. Choosing the
    // object tool explicitly authorizes a drag, including on live audio cards
    // which expose recording commands rather than a separate selection tap.
    func objectDragTarget(at position: CGPoint) -> BoardBlock? {
        guard instrument == .move, inlineText == nil, !zoomingBoard, transformSource == nil,
              let item = hit(position), !item.continuousPDF,
              item.recording?.locked != true, questionCard(item.id)?.locked != true else { return nil }
        return item
    }

    @objc func dragBlock(_ gesture: UIPanGestureRecognizer) {
        if gesture.state == .began { tutorWriting.pause() }
        guard !zoomingBoard, transformSource == nil else { return }
        guard instrument == .move else {
            if moving != nil { moving = nil; positionObjects() }
            return
        }
        switch gesture.state {
        case .began:
            guard let target = objectDragTarget(at: point(gesture)) else {
                if moving != nil { moving = nil; positionObjects() }
                return
            }
            moving = target
            // Selection-backed objects wait until a completed drag; a second
            // finger may still turn the preview into navigation. Preserve the
            // existing early selection for specialised question cards.
            if moving.map({ !requiresTransformSelection($0) }) ?? true { selected = moving?.id }
        case .changed:
            guard let id = moving?.id, let original = dragOriginal(for: id) else { return }
            let delta = gesture.translation(in: view)
            moving?.frame = original.frame.offsetBy(dx: delta.x / canvas.zoomScale, dy: delta.y / canvas.zoomScale)
            meter.tick(lowPower: lowPower, action: .pan)
            positionObjects()
        case .ended:
            if let moved = moving {
                moving = nil
                if moved.kind == .recording, dragOriginal(for: moved.id)?.recording?.locked == true {
                    positionObjects()
                    return
                }
                commitTransform(moved)
            }
        default: moving = nil; positionObjects()
        }
    }

    private func commitTransform(_ result: BoardBlock) {
        if let card = questionCard(result.id), let before = blocks.first(where: { $0.id == result.id }) {
            guard card.locked != true, result.valid, result.frame.width >= 240, result.frame.height >= 160 else {
                positionObjects()
                return
            }
            let ink = QuestionLayout.movingInk(drawing, from: before, to: result)
            change(result.id, to: result, drawing: ink)
        } else if result.id == recordingDraft?.id {
            moveRecordingDraft(result)
            voice.savePlacement(result)
            refresh(result.id)
            positionObjects()
        } else if result.kind == .recording {
            // Transcription may have finished during the gesture.
            guard var saved = blocks.first(where: { $0.id == result.id }) else { return }
            saved.frame = result.frame
            saved.rotation = result.rotation
            change(saved.id, to: saved)
        } else {
            // A late gesture is never an insertion. A deleted target may be
            // gone by the time UIKit delivers the final drag/rotation event.
            guard blocks.contains(where: { $0.id == result.id }) else { positionObjects(); return }
            apply(result, centerNew: false)
        }
    }
}

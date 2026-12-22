import PencilKit
import SwiftUI

// One assistant action can change both the object layer and PencilKit. Prepare
// the entire edit before touching either. Ordinary pencil input, typing and
// per-document navigation continue to use their existing native histories.
extension CanvasController {
    struct NotebookEditReceipt {
        let id: UUID
        let revision: Int
    }

    private struct CompoundEdit {
        let id = UUID()
        let focusID: String?
        let removed: BoardBlock?
        let index: Int?
        let added: [BoardBlock]
        let ink: [PKStroke]
        let priorStrokeCount: Int
        let oldPages: NotePages?
        let newPages: NotePages?
    }

    // Scoped to this controller's current local board, not a sync ACK.
    var lastNotebookEditIsDurable: Bool {
        guard let edit = lastNotebookEdit else { return false }
        return savedContentRevision >= edit.revision
    }

    func applyNotebookEdit(removing original: BoardBlock? = nil, adding incoming: [BoardBlock],
                           appending strokes: [PKStroke] = []) throws {
        guard ready, !committingNotebookEdit, !typingOnCanvas, !inkBusy, !hasUnreportedInk,
              !zoomingBoard, !voice.locked, moving == nil, transformSource == nil,
              !incoming.isEmpty || !strokes.isEmpty else { throw TutorError("请回到原画板再加入讲义。", table: "Assistant") }
        guard incoming.allSatisfy({ $0.valid && [.text, .sheet, .image].contains($0.kind) }) else { throw TutorError() }
        let ids = Set(incoming.map(\.id))
        let all = allBlocks
        let removedIndex = original.flatMap { blocks.firstIndex(of: $0) }
        guard original == nil || removedIndex != nil, ids.count == incoming.count,
              !all.contains(where: { ids.contains($0.id) }),
              all.count - (original == nil ? 0 : 1) + incoming.count <= store.blockLimit else { throw TutorError() }

        // Fit/promote on a private value. No reserve sheet leaks if the last
        // label or stroke is invalid. Never re-clip the user's existing ink.
        var nextPages = pages
        func promote(at y: CGFloat) {
            guard var p = nextPages, p.sheets.count < NotePages.limit,
                  p.index(y) == p.sheets.count else { return }
            let pattern = p.pattern(p.sheets.count)
            p.sheets.append(.init(pattern: pattern))
            nextPages = p
        }
        let added = try incoming.map { source -> BoardBlock in
            let block = nextPages?.fitted(source) ?? source
            guard block.valid else { throw TutorError() }
            promote(at: block.frame.midY)
            return block
        }
        let ink = try strokes.map { source -> PKStroke in
            guard !source.path.isEmpty, !source.renderBounds.isNull, !source.renderBounds.isInfinite else { throw TutorError() }
            guard let p = nextPages else { return source }
            guard let bounded = p.bounded(source), let first = bounded.path.first else { throw TutorError() }
            promote(at: first.location.applying(bounded.transform).y)
            return bounded
        }
        let count = ink.isEmpty ? 0 : canvas.drawing.strokes.count
        let edit = CompoundEdit(focusID: focus?.id, removed: original, index: removedIndex, added: added,
                                ink: ink, priorStrokeCount: count, oldPages: pages, newPages: nextPages)
        try commitNotebookEdit(edit, undoing: false)
        // Removing a focused diagram must merge the labels AND ink, not close
        // focus halfway through the edit. The parent keeps its session undo.
        if let original, focus?.id == original.id { exitFocus(editAlreadyRecorded: true) }
    }

    private func commitNotebookEdit(_ edit: CompoundEdit, undoing: Bool, expectedTail: PKDrawing? = nil) throws {
        let changesPages = edit.oldPages != edit.newPages
        guard ready, !committingNotebookEdit, !inkBusy, !hasUnreportedInk, focus?.id == edit.focusID,
              !changesPages || pages == (undoing ? edit.newPages : edit.oldPages) else { throw TutorError() }
        let ids = Set(edit.added.map(\.id))
        var next = blocks
        if undoing {
            let visible = next.filter { ids.contains($0.id) }
            guard visible == edit.added else { throw TutorError() }
            next.removeAll { ids.contains($0.id) }
            if let original = edit.removed, let index = edit.index {
                guard index <= next.count, !allBlocks.contains(where: { $0.id == original.id }) else { throw TutorError() }
                next.insert(original, at: index)
            }
        } else {
            guard !allBlocks.contains(where: { ids.contains($0.id) }) else { throw TutorError() }
            if let original = edit.removed, let index = edit.index {
                guard next.indices.contains(index), next[index] == original else { throw TutorError() }
                next.remove(at: index)
            }
            next.append(contentsOf: edit.added)
        }
        var nextInk: PKDrawing?
        if !edit.ink.isEmpty {
            var existing = drawing.strokes
            if undoing {
                guard existing.count == edit.priorStrokeCount + edit.ink.count, let expectedTail,
                      BoardStore.hasPrefix(Array(existing.suffix(edit.ink.count)), expectedTail) else { throw TutorError() }
                existing.removeLast(edit.ink.count)
            } else {
                guard existing.count == edit.priorStrokeCount else { throw TutorError() }
                existing.append(contentsOf: edit.ink)
            }
            nextInk = PKDrawing(strokes: existing)
        }

        // No await or fallible work below this line. Publish the complete
        // object list once, and schedule one autosave for the compound edit.
        publishNotebookEdit(edit.id) {
            let removed = edit.removed.map { [$0] } ?? []
            let before = undoing ? edit.added : removed
            let after = undoing ? removed : edit.added
            blockIndex = nil
            for item in before {
                unload(item.id)
                if onSavedBlocks != nil { editedBlocks.remove(item.id) }
            }
            if onSavedBlocks != nil {
                for item in after where QuestionIntake.changed(from: nil, to: item) { editedBlocks.insert(item.id) }
            }
            if let nextInk {
                let slots = edit.priorStrokeCount..<(edit.priorStrokeCount + edit.ink.count)
                install(nextInk, slotEdit: undoing ? .remove(IndexSet(integersIn: slots)) : .append(edit.ink.count))
                inkSelection = nil
            }
            let targetPages = undoing ? edit.oldPages : edit.newPages
            if changesPages { setPageLayout(targetPages) }
            replaceBlockList(next)
            if let selected, before.contains(where: { $0.id == selected }) { self.selected = nil }
            if pages != nil, showPageTools, !after.isEmpty { showPageTools = false }
            // Compare the canonical tail read back from PencilKit, not the input
            // stroke transform before translation to/from the scroll origin.
            let tail: PKDrawing? = (!undoing && nextInk != nil)
                ? Self.canonicalInk(PKDrawing(strokes: Array(canvas.drawing.strokes.suffix(edit.ink.count))),
                                    origin: inkOrigin, originalInk: originalInk) : nil
            history.registerUndo(withTarget: self) { target in
                do { try target.commitNotebookEdit(edit, undoing: !undoing, expectedTail: tail) }
                catch { target.issue = error.localizedDescription }
            }
        }
    }
}
extension CanvasController {
    func applyTutor(_ draft: TutorDraft, count: Int) throws -> TutorReceipt {
        guard canEditPages, canvas.drawingGestureRecognizer.state == .possible else {
            throw TutorError("请先退出专注模式或结束当前笔迹操作。", table: "Assistant")
        }
        captureNativeChanges()
        let before = scene
        var updated = try draft.result(before,count:count)
        let parts = Array(draft.parts.prefix(count))
        if let b = parts.last?.bounds, !visible.intersects(b) {
            updated.center = CGPoint(x:b.midX,y:b.midY)
        } else { updated.center = before.center }
        if parts.contains(where:{ $0.step.action != .select }) { installPages(updated, replacing: before) }
        if let part = parts.last, part.step.action == .select {
            let keys = Set(part.indices.map { before.drawing.strokes[$0].groupKey })
            let ink = drawing.strokes
            let ids = IndexSet(ink.indices.filter { keys.contains(ink[$0].groupKey) })
            if !ids.isEmpty {
                instrument = .lasso
                lasso.selectAppendedInk(ids)
                inkSelection = PKDrawing(strokes:ids.map { ink[$0] })
            }
        }
        return TutorReceipt(before:before,after:scene,parts:parts)
    }

    func undoTutor(_ receipt: TutorReceipt) throws {
        guard canEditPages, canvas.drawingGestureRecognizer.state == .possible else { throw TutorError() }
        captureNativeChanges()
        let before = scene
        let result = try receipt.restoring(before)
        installPages(result, replacing: before)
    }
}

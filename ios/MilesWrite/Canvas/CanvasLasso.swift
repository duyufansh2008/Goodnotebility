import Combine
import PencilKit
import SwiftUI

@MainActor
final class CanvasLassoSelection {
    fileprivate var indices = IndexSet()
    fileprivate var labels = Set<String>()

    func clear() {
        labels.removeAll()
        indices.removeAll()
    }

    func selectAppendedInk(_ ids: IndexSet) { indices = ids }
}

extension CanvasController {
    var hasLassoLabels: Bool { !lasso.labels.isEmpty }

    func selectInk(_ samples: [InkSample]) {
        guard !zoomingBoard, !canvas.isZooming, !canvas.isDragging else { return }
        guard let first = samples.first, let last = samples.last, samples.count > 1 else {
            inkSelection = nil
            return
        }
        let path = CGMutablePath()
        path.move(to: first.point)
        for point in samples.dropFirst() { path.addLine(to: point.point) }
        path.closeSubpath()
        let bounds = path.boundingBoxOfPath

        // PencilKit can select ink with a straight sweep. A collinear lasso
        // has no fill, so test the actual crossing, not a wider hit target.
        let dx = last.point.x - first.point.x, dy = last.point.y - first.point.y
        let length = hypot(dx, dy)
        let sweep = instrument == .lasso && length > 0 && samples.allSatisfy {
            abs(($0.point.x - first.point.x) * dy - ($0.point.y - first.point.y) * dx) <= length * 0.0001
        }
        guard sweep ? length * canvas.zoomScale >= 4 : samples.count > 2 else { inkSelection = nil; return }
        func crosses(_ a: CGPoint, _ b: CGPoint) -> Bool {
            let x = a.x - first.point.x, y = a.y - first.point.y
            let w = b.x - a.x, h = b.y - a.y
            let determinant = dx * h - dy * w
            guard determinant != 0 else { return false }
            let alongSweep = (x * h - y * w) / determinant
            let alongInk = (x * dy - y * dx) / determinant
            return alongSweep > 0 && alongSweep < 1 && alongInk >= 0 && alongInk <= 1
        }
        // Pre-1.5.1 diagrams stored labels separately. Only include enclosed
        // plain text when explicitly requested from the lasso menu.
        lasso.labels = sweep ? [] : Set(self.candidates(in: bounds).compactMap { _, item in
            guard item.kind == .text, item.exerciseCode == nil,
                  path.contains(CGPoint(x: item.frame.midX, y: item.frame.midY), using: .evenOdd)
            else { return nil }
            return item.id
        })
        // Keep slots in native draw order. In particular, do not translate
        // and recolor the entire notebook just to test a small polygon.
        let native = canvas.drawing
        let strokes = native.strokes
        // The spatial index needs a nonempty box even for an axis-aligned line.
        let nativeBounds = nativeInkRect(sweep ? bounds.insetBy(dx: -0.01, dy: -0.01) : bounds)
        let toWorld = CGAffineTransform(translationX: -inkOrigin.x, y: -inkOrigin.y)
        let candidates: [Int]
        if strokes.count >= 256 {
            // A same-count move or erase can arrive before the delegate. A
            // matching count/revision alone does not identify these bounds.
            if strokeIndex?.source != native {
                strokeIndex = CanvasInkSpatialIndex(native, groups: inkGroups)
            }
            candidates = strokeIndex?.candidates(in: nativeBounds) ?? Array(strokes.indices)
        } else {
            candidates = Array(strokes.indices)
        }
        var indices = IndexSet()
        for i in candidates {
            let stroke = strokes[i]
            guard nativeBounds.intersects(stroke.renderBounds), !stroke.path.isEmpty else { continue }
            let worldTransform = stroke.transform.concatenating(toWorld)
            // Only visible pieces count. Sample between sparse controls without
            // bridging the gap left by a bitmap eraser.
            let pieces = stroke.visibleCenterline
            for piece in pieces {
                let segment = CGMutablePath()
                var t = piece.lowerBound
                while t <= piece.upperBound {
                    let sample = stroke.path.count == 1 ? stroke.path[0] : stroke.path.interpolatedPoint(at: t)
                    let p = sample.location.applying(worldTransform)
                    let hit = sweep ? (t > piece.lowerBound && crosses(segment.currentPoint, p))
                                    : path.contains(p, using: .evenOdd)
                    if hit { indices.insert(i); break }
                    if t == piece.lowerBound { segment.move(to: p) } else { segment.addLine(to: p) }
                    if t == piece.upperBound { break }
                    t = min(t + 0.5, piece.upperBound)
                }
                if indices.contains(i) { break }
                if !sweep, piece.lowerBound < piece.upperBound,
                   path.intersects(segment.copy(strokingWithWidth: 0.01, lineCap: .round, lineJoin: .round, miterLimit: 1)) {
                    indices.insert(i)
                    break
                }
            }
        }
        if !inkGroups.isEmpty {
            let groups = Set(indices.compactMap { inkGroups[strokes[$0].groupKey] })
            if !groups.isEmpty, strokes.count >= 256, let strokeIndex {
                strokeIndex.addMembers(of: groups, to: &indices)
            } else if !groups.isEmpty {
                for i in strokes.indices where inkGroups[strokes[i].groupKey].map(groups.contains) == true {
                    indices.insert(i)
                }
            }
        }
        lasso.indices = indices
        inkSelection = indices.isEmpty ? nil : Self.canonicalInk(
            PKDrawing(strokes: indices.map { strokes[$0] }), origin: inkOrigin, originalInk: originalInk)
    }

    // A date is not unique. Before any destructive edit revalidate the
    // exact selected slots, including path, transform, color and eraser mask.
    func matchingIndices(_ selection: PKDrawing, in strokes: [PKStroke]) -> IndexSet? {
        guard !lasso.indices.isEmpty, lasso.indices.count == selection.strokes.count,
              let last = lasso.indices.last, last < strokes.count,
              BoardStore.hasPrefix(lasso.indices.map { strokes[$0] }, selection) else { return nil }
        return lasso.indices
    }

    var groupedSelection: Bool {
        inkSelection?.strokes.contains { inkGroups[$0.groupKey] != nil } == true
    }
    func groupInk(_ join: Bool) {
        guard let inkSelection else { return }
        let all = drawing.strokes
        guard let indices = matchingIndices(inkSelection, in: all) else { return }
        let keys = Set(inkSelection.strokes.map(\.groupKey))
        guard !all.indices.contains(where: { !indices.contains($0) && keys.contains(all[$0].groupKey) }) else { return }
        let group = join ? UUID().uuidString : nil
        var next = inkGroups
        for stroke in inkSelection.strokes { next[stroke.groupKey] = group }
        setGroups(next)
    }
    private func setGroups(_ next: [String: String]) {
        let previous = inkGroups
        history.registerUndo(withTarget: self) { $0.setGroups(previous) }
        installGroups(next)
        objectWillChange.send()
        changed(.content(scope: .all))
        updateHistory()
    }

    func layoutForSelection(_ selection: PKDrawing) -> InkArrangement {
        InkArrangement(selection, groups: inkGroups)
    }

    func arrangeSelection(_ input: PKDrawing, result: PKDrawing) {
        guard inkSelection == input, result.strokes.count == input.strokes.count else { return }
        var all = drawing.strokes
        guard let indices = matchingIndices(input, in: all), indices.count == result.strokes.count else { return }
        for (index, replacement) in zip(indices, result.strokes) {
            guard all[index].groupKey == replacement.groupKey else { return }
            all[index] = replacement
        }
        inkSelection = nil
        replaceInk(PKDrawing(strokes: all))
    }

    // A lasso transformation edits selected PencilKit slots and optional legacy
    // text labels, not a whole notebook. Keep only their inverses in history.
    private struct LassoLabelEdit {
        let index: Int
        let before: BoardBlock
        let after: BoardBlock
    }

    private struct LassoEdit {
        let id = UUID()
        let focusID: String?
        let indices: IndexSet
        let labels: [LassoLabelEdit]
        let sheetCount: Int?
        let promotedSheet: NotePages.Sheet?
    }

    private var canApplyLassoEdit: Bool {
        ready && !committingNotebookEdit && !typingOnCanvas && !inkBusy && !hasUnreportedInk &&
        !zoomingBoard && !voice.locked && moving == nil && transformSource == nil
    }

    func transformLasso(scale: CGFloat = 1, angle: CGFloat = 0, includeLabels: Bool) {
        guard canApplyLassoEdit, let selection = inkSelection, !selection.bounds.isEmpty,
              scale.isFinite, scale > 0, angle.isFinite, scale != 1 || angle != 0,
              max(selection.bounds.width, selection.bounds.height) * scale <= 32768 else { return }
        let labels = includeLabels ? blocks.enumerated().filter { lasso.labels.contains($0.element.id) } : []
        guard !includeLabels || (labels.count == lasso.labels.count &&
            labels.allSatisfy { $0.element.kind == .text && $0.element.exerciseCode == nil }) else { return }
        let bounds = labels.reduce(selection.bounds) { $0.union($1.element.canvasBounds) }
        let transform = CGAffineTransform(translationX: bounds.midX, y: bounds.midY)
            .rotated(by: angle).scaledBy(x: scale, y: scale).translatedBy(x: -bounds.midX, y: -bounds.midY)

        var promote = false
        func fits(_ rect: CGRect) -> Bool {
            guard !rect.isNull, !rect.isInfinite, rect.midX.isFinite, rect.midY.isFinite else { return false }
            guard let pages else { return true }
            let index = pages.index(rect.midY)
            guard pages.frame(index).contains(rect) else { return false }
            if index == pages.sheets.count { promote = true }
            return true
        }
        var edits: [LassoLabelEdit] = []
        for (index, original) in labels {
            var item = original
            let center = CGPoint(x: item.frame.midX, y: item.frame.midY).applying(transform)
            item.frame.size = CGSize(width: item.frame.width * scale, height: item.frame.height * scale)
            item.center(at: center)
            item.size *= scale
            item.rotation += angle
            // Fitting each label separately would shear the group at a paper edge.
            guard item.valid, fits(item.canvasBounds) else { issue = String(localized: "内容超过画板支持的范围", table: "Canvas"); return }
            edits.append(LassoLabelEdit(index: index, before: original, after: item))
        }
        var replacements = selection.strokes
        for i in replacements.indices {
            replacements[i].transform = replacements[i].transform.concatenating(transform)
            guard fits(replacements[i].renderBounds) else { issue = "所选笔迹不能移出纸张"; return }
        }
        let newSheet = promote ? pages.map { NotePages.Sheet(pattern: $0.pattern($0.sheets.count)) } : nil
        let edit = LassoEdit(focusID: focus?.id, indices: lasso.indices, labels: edits,
                             sheetCount: pages?.sheets.count, promotedSheet: newSheet)
        applyLassoEdit(edit, expected: selection, replacingWith: PKDrawing(strokes: replacements),
                       reverse: false, keepSelection: true)
    }

    private func applyLassoEdit(_ edit: LassoEdit, expected: PKDrawing, replacingWith replacement: PKDrawing,
                                reverse: Bool, keepSelection: Bool = false) {
        guard canApplyLassoEdit, focus?.id == edit.focusID else { return }
        var nextPages = pages
        if let sheet = edit.promotedSheet {
            guard var paper = nextPages, let count = edit.sheetCount,
                  paper.sheets.count >= count else { return }
            if !reverse, paper.sheets.count == count {
                guard count < NotePages.limit, !paper.sheets.contains(where: { $0.id == sheet.id }) else { return }
                paper.sheets.append(sheet)
            }
            nextPages = paper
        } else if (pages == nil) != (edit.sheetCount == nil) { return }

        var nextInk = drawing.strokes
        let target = replacement.strokes
        guard let last = edit.indices.last, last < nextInk.count,
              edit.indices.count == expected.strokes.count, edit.indices.count == target.count,
              BoardStore.hasPrefix(edit.indices.map { nextInk[$0] }, expected) else { return }
        var nextBlocks = blocks
        for label in edit.labels {
            let expectedLabel = reverse ? label.after : label.before
            let slot: Int
            if nextBlocks.indices.contains(label.index), nextBlocks[label.index].id == expectedLabel.id {
                slot = label.index
            } else if let moved = nextBlocks.firstIndex(where: { $0.id == expectedLabel.id }) {
                slot = moved
            } else { return }
            guard nextBlocks[slot] == expectedLabel else { return }
            nextBlocks[slot] = reverse ? label.before : label.after
        }
        for (slot, stroke) in zip(edit.indices, target) { nextInk[slot] = stroke }
        if reverse, let promoted = edit.promotedSheet, let paper = pages,
           let index = edit.sheetCount, paper.sheets.count == index + 1,
           paper.sheets.last == promoted {
            let sheet = paper.frame(index)
            // Removing a now-unused tail is optional. Retain it when any other
            // content still occupies that sheet, including hidden focus content.
            let occupied = nextBlocks.contains { sheet.intersects($0.canvasBounds) } ||
                nextInk.contains { sheet.intersects($0.renderBounds) }
            let hidden = focus.map { focus in
                focus.original.blocks.contains { $0.id != focus.id && sheet.intersects($0.canvasBounds) } ||
                focus.original.drawing.strokes.enumerated().contains {
                    !focus.inkIndices.contains($0.offset) && sheet.intersects($0.element.renderBounds)
                }
            } ?? false
            if !occupied && !hidden { nextPages?.sheets.removeLast() }
        }

        // No fallible work from here to publication. The registered closure
        // captures the touched slots, never nextInk, nextBlocks or the whole board.
        publishNotebookEdit(edit.id) {
            install(PKDrawing(strokes: nextInk), slotEdit: .replace(edit.indices))
            if nextPages != pages { setPageLayout(nextPages); constrainPages() }
            if !edit.labels.isEmpty {
                blockIndex = nil
                replaceBlockList(nextBlocks)
                for label in edit.labels { refresh(label.before.id) }
                if showPageTools { showPageTools = false }
            }
            let native = canvas.drawing.strokes
            let actual = Self.canonicalInk(PKDrawing(strokes: edit.indices.map { native[$0] }),
                                           origin: inkOrigin, originalInk: originalInk)
            if keepSelection { inkSelection = actual } else { inkSelection = nil }
            history.registerUndo(withTarget: self) { target in
                target.applyLassoEdit(edit, expected: actual, replacingWith: expected, reverse: !reverse)
            }
        }
    }
}

extension PKStroke {
    // PencilKit preserves the creation date when a stroke is moved or archived.
    var groupKey: String { String(path.creationDate.timeIntervalSinceReferenceDate.bitPattern, radix: 16) }
}

import PDFKit
import PencilKit
import UIKit

/// The canvas's local inputs, not an issuer token or consent. No production
/// path creates this attempt before it can bind a real confirmed modal,
/// verified exact answer/source, and continuously owned editor/window.
@MainActor
final class CanvasPDFAnnotationAttempt {
    struct Site {
        let editor: ObjectIdentifier
        let notebook: UUID
        let checkpointURL: URL
        let source: BoardBlock
        let leaf: Int
        let revision: Int
        let viewport: CGRect
        let zoom: CGFloat
        let beforeInk: PKDrawing
        let selectedWorld: CGRect
    }

    let site: Site
    let displayInk: PKDrawing
    private let ownsConfirmation: @MainActor () -> Bool
    private var used = false

    init(site: Site, displayInk: PKDrawing, ownsConfirmation: @escaping @MainActor () -> Bool) {
        self.site = site
        self.displayInk = displayInk
        self.ownsConfirmation = ownsConfirmation
    }

    fileprivate func reserve() -> Bool {
        guard !used else { return false }
        // Reserve before calling external code. A synchronous re-entrant
        // confirmation or an uncertain save must not reuse the same attempt.
        used = true
        return ownsConfirmation()
    }

    fileprivate func stillOwned() -> Bool { ownsConfirmation() }
}

extension CanvasController {
    enum SelectedPDFInkError: Error, Equatable {
        case stale
        case unsupportedPlacement
        case checkpointConflict
        case commitUnconfirmed
    }

    /// Only the mounted local-preview route calls this transaction. The
    /// caller's required predicate must validate the independently reserved
    /// one-use confirmation and its same visit, real window and verified
    /// answer; this function does not turn a snapshot into that authority.
    func checkpointSelectedPDFInk(_ attempt: CanvasPDFAnnotationAttempt) throws -> NotebookChangeSet.Commit {
        let site = attempt.site
        guard attempt.reserve(), pdfAnnotationSiteIsCurrent(site) else { throw SelectedPDFInkError.stale }
        let before = scene
        guard let slot = before.blocks.firstIndex(where: { $0 == site.source }),
              before.blocks.filter({ $0.id == site.source.id }).count == 1,
              site.source.kind == .pdf, site.source.page == site.leaf, site.source.rotation == 0,
              site.source.pdfSizes?.indices.contains(site.leaf) == true,
              let layout = Documents.tutorPDFLayout(page: site.leaf, in: site.source),
              !layout.document.isEncrypted, Documents.permitsPDFExtraction(layout.document),
              layout.document.allowsCommenting,
              let leaf = layout.document.page(at: site.leaf), leaf.rotation == 0, leaf.annotations.isEmpty
        else { throw SelectedPDFInkError.unsupportedPlacement }

        let region = site.selectedWorld, scale = layout.toWorld
        let display = CGRect(origin: .zero, size: Documents.pageSize(leaf))
        let worldLeaf = display.applying(scale)
        let above = Array(before.blocks.dropFirst(slot + 1))
        let proposed = attempt.displayInk.strokes
        guard scale.b == 0, scale.c == 0, scale.a > 0, scale.d > 0,
              Self.permitsPDFAnnotationRegion(region, leaf: worldLeaf, viewport: site.viewport, sheets: before.pages),
              // Reject unknown partial shadows instead of crediting one point.
              !above.contains(where: { ($0.kind == .pdf && $0.pdfSizes != nil) ||
                  !$0.canvasBounds.isFiniteArea || $0.canvasBounds.intersects(region) }),
              !before.drawing.strokes.contains(where: { !$0.renderBounds.isFiniteArea || $0.renderBounds.intersects(region) }),
              (1...64).contains(proposed.count), proposed.allSatisfy(Self.isShortPDFPen)
        else { throw SelectedPDFInkError.unsupportedPlacement }

        // Stored page-local ink and live canvas ink are distinct; neither may
        // overlap the selected extra ink. Do not gather/restore the old drawing.
        let padding = region.insetBy(dx: 8 * scale.a, dy: 8 * scale.d)
        let worldInk = attempt.displayInk.transformed(using: scale)
        guard padding.isFiniteArea, worldInk.strokes.count == proposed.count,
              worldInk.strokes.allSatisfy({ $0.renderBounds.isFiniteArea && padding.contains($0.renderBounds) })
        else { throw SelectedPDFInkError.unsupportedPlacement }
        let priorPageInk: PKDrawing
        if let parked = site.source.pageInk?[site.leaf] {
            guard let old = try? PKDrawing(data: parked),
                  !old.strokes.contains(where: { !$0.renderBounds.isFiniteArea ||
                      $0.renderBounds.applying(scale).intersects(region) })
            else { throw SelectedPDFInkError.unsupportedPlacement }
            priorPageInk = old
        } else { priorPageInk = PKDrawing() }
        var detached = worldInk
        var probe = site.source
        probe.pageInk = nil
        guard (try? Documents.collectPageInk(&probe, drawing: &detached, above: above)) == true,
              detached.strokes.isEmpty,
              let checkedBytes = probe.pageInk?[site.leaf], probe.pageInk?.count == 1,
              let checkedInk = try? PKDrawing(data: checkedBytes), checkedInk.strokes.count == proposed.count
        else { throw SelectedPDFInkError.unsupportedPlacement }

        // Keep the new mark exactly once, in the physical PDF leaf's
        // existing pageInk lane. The native tile already renders that lane.
        // Don't touch the live PencilKit drawing (which can normalize assigned
        // strokes) or also insert a copy into the world-ink lane.
        var replacement = site.source
        replacement.setReaderMarkup(PKDrawing(strokes: priorPageInk.strokes + checkedInk.strokes).dataRepresentation(),
                                    at: site.leaf)
        guard replacement.valid else { throw SelectedPDFInkError.unsupportedPlacement }
        var staged = before
        staged.blocks[slot] = replacement
        // The final exact comparison follows the possibly reentrant gate.
        guard attempt.stillOwned(), pdfAnnotationSiteIsCurrent(site),
              blocks == before.blocks, pages == before.pages, history.isUndoRegistrationEnabled
        else { throw SelectedPDFInkError.stale }

        let commit: NotebookChangeSet.Commit
        do { commit = try writeCheckpoint(staged, scope: .all) }
        catch is BoardStore.SaveConflict { throw SelectedPDFInkError.checkpointConflict }
        catch { throw SelectedPDFInkError.commitUnconfirmed }
        // The writer reads metadata after publication; uncertainty must not
        // publish into PencilKit, advance the history, or automatically retry.
        guard commit.after?.base != nil else { throw SelectedPDFInkError.commitUnconfirmed }

        // Publish only after the serialized writer returned its exact receipt.
        // Change just the PDF block's annotation bytes, never its document
        // bytes, layout, position, current page or the old world strokes.
        publishPDFInkSwap(from: before.blocks, to: staged.blocks, drawing: before.drawing,
                          sheets: before.pages, id: site.source.id)
        prepareSynchronousCheckpoint()
        acceptSynchronousCheckpoint(commit)
        return commit
    }

    // Pure shared geometry: preview and transaction use the exact same
    // physical leaf, world border, viewport and existing paper owner.
    static func permitsPDFAnnotationRegion(_ region: CGRect, leaf: CGRect,
                                           viewport: CGRect, sheets: NotePages?) -> Bool {
        region.isFiniteArea && leaf.isFiniteArea && viewport.isFiniteArea &&
            leaf.insetBy(dx: 1, dy: 1).contains(region) && viewport.contains(region) &&
            (sheets == nil || sheets?.ownedSheetIndex(for: region) != nil)
    }

    var pdfAnnotationCanvasIsIdle: Bool {
        ready && !openingReadOnly && !committingNotebookEdit && !isFocused && !typingOnCanvas &&
            !inkBusy && !hasUnreportedInk && !voice.locked && recordingDraft == nil && !zoomingBoard &&
            moving == nil && transformSource == nil && !canvas.isTracking && !canvas.isDragging &&
            !canvas.isDecelerating && !canvas.isZooming && canvas.drawingGestureRecognizer.state == .possible
    }

    private func pdfAnnotationSiteIsCurrent(_ site: CanvasPDFAnnotationAttempt.Site) -> Bool {
        pdfAnnotationCanvasIsIdle && status == .saved && savedContentRevision == site.revision &&
            contentRevision == site.revision && site.editor == ObjectIdentifier(self) &&
            store.url.isFileURL && !store.practiceLayout && store.bookID == site.notebook &&
            store.url.standardizedFileURL == site.checkpointURL &&
            visible == site.viewport && canvas.zoomScale == site.zoom &&
            blocks.first(where: { $0.id == site.source.id }) == site.source &&
            drawing.strokes.count == site.beforeInk.strokes.count &&
            BoardStore.hasPrefix(drawing.strokes, site.beforeInk)
    }

    // PencilKit stores opacity in its packed path representation. Resolve the
    // exact native value of an opaque 4 pt control point on this OS instead
    // of comparing a decoded point to an unencoded floating-point literal.
    private static let opaquePDFPenSample: PKStrokePoint = {
        let controls = [CGFloat.zero, 1].map { x in
            PKStrokePoint(location: CGPoint(x: x, y: 0), timeOffset: Double(x) / 60,
                          size: CGSize(width: 4, height: 4), opacity: 1, force: 1,
                          azimuth: .pi / 5, altitude: .pi / 2)
        }
        return PKStrokePath(controlPoints: controls, creationDate: .distantPast)[0]
    }()

    private static func isShortPDFPen(_ stroke: PKStroke) -> Bool {
        guard stroke.mask == nil, stroke.transform == .identity, stroke.ink.inkType == .pen,
              stroke.ink.color.cgColor.alpha == 1, (2...128).contains(stroke.path.count)
        else { return false }
        return stroke.path.allSatisfy { p in
            p.location.x.isFinite && p.location.y.isFinite && p.size == opaquePDFPenSample.size &&
                p.opacity == opaquePDFPenSample.opacity && p.timeOffset.isFinite && p.force.isFinite &&
                p.azimuth.isFinite && p.altitude.isFinite
        }
    }

    private func publishPDFInkSwap(from old: [BoardBlock], to next: [BoardBlock], drawing oldInk: PKDrawing,
                                   sheets: NotePages?, id: String) {
        let owner = ObjectIdentifier(history)
        publishNotebookEdit(UUID()) {
            blockIndex = nil
            invalidateDocumentLayout(id)
            replaceBlockList(next)
            history.registerUndo(withTarget: self) { target in
                guard target.pdfAnnotationCanvasIsIdle, ObjectIdentifier(target.history) == owner,
                      target.pages == sheets, target.drawing.strokes.count == oldInk.strokes.count,
                      BoardStore.hasPrefix(target.drawing.strokes, oldInk),
                      old.count == next.count, target.blocks.count == next.count,
                      next.contains(where: { $0.id == id })
                else { return }
                let live = target.blocks
                var expected = next
                var inverse = old
                // Like CanvasController.change, keep the reading cursor of
                // each identical continuous PDF in its exact slot. Tracking
                // the viewport in some other PDF also isn't an edit.
                for slot in live.indices {
                    let current = live[slot], before = old[slot], after = next[slot]
                    guard current.continuousPDF, before.continuousPDF, after.continuousPDF,
                          current.id == before.id, current.id == after.id,
                          current.mode == before.mode, current.mode == after.mode,
                          current.data == before.data, current.data == after.data,
                          current.pdfSizes?.indices.contains(current.page) == true,
                          before.pdfSizes?.indices.contains(current.page) == true,
                          after.pdfSizes?.indices.contains(current.page) == true
                    else { continue }
                    expected[slot].page = current.page
                    inverse[slot].page = current.page
                }
                // Everything except these browsing cursors still matches:
                // origins, layer order, layouts, and all prior leaf ink.
                guard live == expected else { return }
                target.publishPDFInkSwap(from: live, to: inverse, drawing: oldInk, sheets: sheets, id: id)
            }
        }
    }
}

private extension CGRect {
    var isFiniteArea: Bool {
        !isNull && !isEmpty && minX.isFinite && minY.isFinite && maxX.isFinite && maxY.isFinite
    }
}

import PencilKit
import SwiftUI
import PDFKit

@MainActor
final class CanvasReaderSession {
    fileprivate var snapshot: BoardBlock?
    fileprivate private(set) var source: BoardBlock?
    fileprivate private(set) var revision: Int?

    fileprivate func begin(_ snapshot: BoardBlock, source: BoardBlock?, revision: Int) {
        self.snapshot = snapshot
        self.source = source
        self.revision = revision
    }

    fileprivate func accept(_ replacement: BoardBlock, page: BoardBlock, ink: Data?, revision: Int) {
        snapshot?.page = page.page
        snapshot?.mode = page.mode
        snapshot?.setReaderMarkup(ink, at: page.page)
        source = replacement
        self.revision = revision
    }

    fileprivate func end() {
        snapshot = nil
        source = nil
        revision = nil
    }
}

// String equality folds canonical Unicode spellings. EPUB's note capacity
// is defined by its actual UTF-16 units, so an equivalent shorter spelling
// is a real edit and cannot be treated as an untouched note.
private func sameEPUBPageNoteUnits(_ left: BoardBlock, _ right: BoardBlock) -> Bool {
    guard left.kind == .epub, right.kind == .epub else { return true }
    guard left.notes.count == right.notes.count else { return false }
    return left.notes.allSatisfy { entry in
        guard let current = right.notes[entry.key] else { return false }
        return entry.value.utf16.elementsEqual(current.utf16)
    }
}

extension CanvasController {
    func beginReading(_ input: BoardBlock) throws -> BoardBlock {
        guard !inkBusy else { throw CocoaError(.userCancelled) }
        captureNativeChanges()
        var current = input
        var drawing = self.drawing
        let above = Documents.blocksAbove(current.id, in: blocks)
        try Documents.collectPageInk(&current, drawing: &drawing, above: above)
        reader.begin(current, source: blocks.first { $0.id == input.id }, revision: contentRevision)

        return current
    }

    /// Prepare just this page's annotations without publishing an undoable edit.
    /// Commit its actual page and position alongside the ink.
    func commitReaderMarkup(from page: BoardBlock, ink: Data?) throws {
        guard ready, !committingNotebookEdit, !typingOnCanvas, !inkBusy, !hasUnreportedInk,
              reader.revision == contentRevision, let source = reader.source,
              source.id == page.id, source.kind == page.kind, source.supportsMarkup,
              source.data == page.data, source.text == page.text,
              (0..<Documents.pageCount(source)).contains(page.page),
              let readerSnapshot = reader.snapshot, readerSnapshot.id == page.id,
              readerSnapshot.markupInk?[page.page] == page.markupInk?[page.page],
              let current = blocks.first(where: { $0.id == source.id }), current == source
        else { throw ReaderMarkupCommitError.stale }

        var pageState = current
        var detached = drawing
        let above = Documents.blocksAbove(current.id, in: blocks)
        try Documents.collectPageInk(&pageState, drawing: &detached, above: above)
        pageState.page = page.page
        pageState.mode = page.mode
        if pageState.kind == .pdf {
            if current.mode != page.mode { pageState.rotation = 0 }
            pageState.updatePDFFrame()
        }
        if let pages { pageState = pages.fitted(pageState) }

        var replacement = pageState
        var nextDrawing = detached
        replacement.setReaderMarkup(ink, at: page.page)
        try Documents.restorePageInk(&replacement, drawing: &nextDrawing)
        guard replacement.valid else { throw DocumentError.invalid }

        // Stage the undo baseline on the destination page without changing
        // history or moving the canvas until the checkpoint has succeeded.
        let navigates = current.page != page.page && current.mode == page.mode
        let continuous = navigates && current.continuousPDF && current.frame == replacement.frame
        var anchored = pageState
        var anchoredDrawing = detached
        if navigates && !continuous {
            try Documents.restorePageInk(&anchored, drawing: &anchoredDrawing)
            guard anchored.valid else { throw DocumentError.invalid }
        }

        var snapshot = scene
        guard let slot = snapshot.blocks.firstIndex(where: { $0.id == source.id }),
              let liveSlot = blocks.firstIndex(where: { $0.id == source.id }),
              snapshot.blocks[slot] == source else { throw ReaderMarkupCommitError.stale }
        snapshot.blocks[slot] = replacement
        snapshot.drawing = focus?.merging(nextDrawing) ?? nextDrawing
        let destination = replacement.pdfSizes.map { _ in
            FilePanelLayout.destination(item: replacement, viewport: canvas.bounds.size)
        }
        if let destination {
            snapshot.zoom = min(Board.magnification.upperBound, max(canvas.minimumZoomScale, destination.scale))
            snapshot.center = destination.center
        }

        // The synchronous checkpoint shares the serial writer and journal CAS
        // with ordinary Save. No canvas or reader edit can escape a rejected write.
        let checkpoint: NotebookChangeSet.Commit
        do { checkpoint = try writeCheckpoint(snapshot, scope: .all) }
        catch { throw ReaderMarkupCommitError.write(SaveFailure(error)) }
        if continuous {
            // As with normal PDF scrolling, this changes position, not undo.
            setDocumentPage(page.page, at: liveSlot)
            changed(.readingPage)
        } else if navigates {
            change(source.id, to: anchored, drawing: anchoredDrawing, navigation: true, inlineCheckpoint: false, fitOnPage: false)
        }
        change(source.id, to: replacement, drawing: nextDrawing, navigation: false, inlineCheckpoint: false, fitOnPage: false)
        if let destination {
            setZoom(snapshot.zoom)
            go(to: destination.center, animated: false)
        }
        prepareSynchronousCheckpoint()
        acceptSynchronousCheckpoint(checkpoint)
        reader.accept(replacement, page: page, ink: ink, revision: contentRevision)

    }

    func endReading(_ input: BoardBlock) {
        guard input.supportsMarkup else { apply(input, centerNew: false); return }
        guard var before = blocks.first(where: { $0.id == input.id }) else { return }
        var current = input
        do {
            // The reader owns page-local ink. Commit navigation first so the
            // inverse of a note or markup edit always targets the visible page.
            if before.mode == input.mode, before.page != input.page {
                before.page = input.page
                apply(before, centerNew: false)
                guard let visible = blocks.first(where: { $0.id == input.id }), visible.page == input.page else { return }
                before = visible
            }
            var baseline = reader.snapshot
            baseline?.page = input.page
            if baseline != input || baseline.map({ !sameEPUBPageNoteUnits($0, input) }) == true {
                var drawing = self.drawing
                let above = Documents.blocksAbove(before.id, in: blocks)
                try Documents.collectPageInk(&before, drawing: &drawing, above: above)
                if current.kind == .pdf {
                    if current.mode != before.mode { current.rotation = 0 }
                    current.updatePDFFrame()
                }
                try Documents.restorePageInk(&current, drawing: &drawing)
                guard current.valid else { issue = String(localized: "无法保存超出限制的对象", table: "Canvas"); return }
                change(current.id, to: current, drawing: drawing)
                reader.snapshot = input
            } else { current = before }
            if current.pdfSizes != nil {
                let destination = FilePanelLayout.destination(item: current, viewport: canvas.bounds.size)
                setZoom(destination.scale)
                go(to: destination.center, animated: false)
            }
        } catch { issue = error.localizedDescription }
    }

    func finishReading(_ input: BoardBlock) {
        defer { reader.end() }

        // Closing a stale reader may apply navigation, notes and the source
        // object. It must not restore a replaced or deleted attachment.
        guard let source = reader.source, source.id == input.id,
              let current = blocks.first(where: { $0.id == source.id }),
              current == source, sameEPUBPageNoteUnits(current, source)
        else { return }
        endReading(input)
    }
}

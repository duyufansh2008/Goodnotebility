import PencilKit
import SwiftUI
import PDFKit

private struct PageEditLimit: LocalizedError {
    var errorDescription: String? { String(localized: "页数或对象数量超过上限。", table: "Canvas") }
}

@MainActor
final class CanvasPageGeometry {
    // A short page at a scroll end cannot always reach the centre of a tall
    // split window. Keep an explicit selection through resizing until the
    // student scrolls or zooms, even if the page initially fit in the centre.
    fileprivate struct EdgePageSelection {
        let index: Int
        let id: UUID
        let reserve: Bool
        let y: CGFloat
        let zoom: CGFloat
        let size: CGSize

        func belongs(to pages: NotePages) -> Bool {
            guard index < pages.count else { return false }
            if reserve { return index == pages.sheets.count && pages.sheets.last?.id == id }
            return pages.sheets.indices.contains(index) && pages.sheets[index].id == id
        }
    }
    fileprivate var edgePageSelection: EdgePageSelection?
    // Pure geometry for the currently installed vector masks; no page content or bitmap.
    fileprivate struct PageClip: Equatable {
        let rows: ClosedRange<Int>
        let zoom: CGFloat
        let offset: CGPoint
    }
    fileprivate var appliedPageClip: PageClip?
    fileprivate let paperMask = CAShapeLayer()
    fileprivate let objectMask = CAShapeLayer()
    fileprivate var checkingBounds = false
    fileprivate var lastPageStrokeCount: Int?

    func replace(_ oldValue: NotePages?, with pages: NotePages?) {
        if edgePageSelection != nil {
            let samePages = oldValue?.sheets.elementsEqual(pages?.sheets ?? [], by: { $0.id == $1.id }) == true
            if !samePages { edgePageSelection = nil }
        }
        appliedPageClip = nil
    }

    func clearAnchor() { edgePageSelection = nil }
    func beginContact(_ count: Int) { lastPageStrokeCount = count }
    var isCheckingBounds: Bool { checkingBounds }
}

extension CanvasController {
    var currentPaper: Paper {
        Paper(pattern: pages?.pattern(currentPage) ?? paper.pattern, tone: paper.tone)
    }

    var topSpace: CGFloat {
        max(112, min(142, canvas.bounds.height * 0.132))
    }

    func resizePages() {
        let old = pageViewport
        let new = canvas.bounds.size
        let scale = canvas.zoomScale
        var center = CGPoint(x: (canvas.contentOffset.x + old.width / 2) / scale,
                             y: (canvas.contentOffset.y + old.height / 2) / scale)
        var atStart = canvas.contentOffset.y <= -canvas.contentInset.top + 1
        if let anchor = pageLayoutState.edgePageSelection, let pages, anchor.belongs(to: pages) {
            // Keep the reading offset within a page. Only replace a centre
            // that clamping put on a different sheet in the old window.
            atStart = atStart && anchor.index == 0
            if pages.index(center.y) != anchor.index { center.y = pages.frame(anchor.index).midY }
        }
        pageViewport = new
        let fit = NotePages.fit(new)
        let adjusted = max(fit, scale / NotePages.fit(old) * fit)
        applyingViewport = true
        canvas.minimumZoomScale = fit
        applyingViewport = false
        applyZoom(adjusted, anchor: atStart ? CGPoint(x: center.x, y: 0) : center,
                  at: CGPoint(x: new.width / 2, y: atStart ? topSpace : new.height / 2))
    }

    func constrainPages() {
        guard let pages, !applyingViewport, !canvas.bounds.isEmpty else { return }
        applyingViewport = true
        defer { applyingViewport = false }
        updateMargins()
        let inset = canvas.contentInset
        let x = min(max(-inset.left, canvas.contentOffset.x),
                    canvas.contentSize.width - canvas.bounds.width + inset.right)
        let y = max(-inset.top, min(canvas.contentOffset.y,
                                    canvas.contentSize.height - canvas.bounds.height + inset.bottom))
        let requestedOffset = CGPoint(x: x, y: y)
        if canvas.contentOffset != requestedOffset { canvas.contentOffset = requestedOffset }
        var page = pages.index(visible.midY)
        if let anchor = pageLayoutState.edgePageSelection {
            let pixel = 1 / max(1, canvas.traitCollection.displayScale)
            let resized = canvas.bounds.size != anchor.size
            let stationary = canvas.zoomScale == anchor.zoom && abs(canvas.contentOffset.y - anchor.y) <= pixel
            // UIKit can deliver a scroll callback after changing the bounds
            // but before resizePages has applied the new fit and offset.
            let awaitingFit = pageViewport != canvas.bounds.size
            if anchor.belongs(to: pages), resized || stationary,
               awaitingFit || visible.intersects(pages.frame(anchor.index)) {
                page = anchor.index
                if resized && !awaitingFit {
                    pageLayoutState.edgePageSelection = .init(index: page, id: anchor.id, reserve: anchor.reserve,
                        y: canvas.contentOffset.y, zoom: canvas.zoomScale, size: canvas.bounds.size)
                }
            } else { pageLayoutState.edgePageSelection = nil }
        }
        if currentPage != page { publishPage(page) }
        // UIScrollView may align the requested offset to display pixels. Keep
        // the cache and both masks in the same viewport as the visible paper.
        let clip = CanvasPageGeometry.PageClip(rows: pages.visible(visible), zoom: canvas.zoomScale, offset: canvas.contentOffset)
        // Layout, selection and scroll callbacks can repeat the exact same viewport.
        // Always constrain scrolling and publish the current page before considering reuse.
        if clip == pageLayoutState.appliedPageClip, canvas.layer.mask === pageLayoutState.paperMask, objects.layer.mask === pageLayoutState.objectMask,
           pageLayoutState.paperMask.frame == canvas.bounds, pageLayoutState.objectMask.frame == objects.bounds,
           pageLayoutState.paperMask.path != nil, pageLayoutState.objectMask.path != nil { return }
        let shape = CGMutablePath()
        for i in clip.rows {
            shape.addRect(pages.frame(i).applying(CGAffineTransform(scaleX: clip.zoom, y: clip.zoom))
                .offsetBy(dx: -clip.offset.x, dy: -clip.offset.y))
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pageLayoutState.paperMask.frame = canvas.bounds
        pageLayoutState.objectMask.frame = objects.bounds
        pageLayoutState.paperMask.path = shape
        pageLayoutState.objectMask.path = shape
        if canvas.layer.mask !== pageLayoutState.paperMask { canvas.layer.mask = pageLayoutState.paperMask }
        if objects.layer.mask !== pageLayoutState.objectMask { objects.layer.mask = pageLayoutState.objectMask }
        CATransaction.commit()
        pageLayoutState.appliedPageClip = clip
    }

    @discardableResult
    func showPage(_ index: Int, explicit: Bool = false) -> Bool {
        guard let pages, index >= 0, index < pages.count, !inkBusy else { return false }
        let z = canvas.zoomScale, page = pages.frame(index), half = canvas.bounds.height / 2
        var top = page.minY * z - (index == 0 ? topSpace : 72)
        if explicit, pages.index((top + half) / z) != index {
            top = page.midY * z - half
        }
        pageLayoutState.edgePageSelection = nil
        canvas.setContentOffset(CGPoint(x: canvas.contentOffset.x, y: top), animated: false)
        positionObjects()
        if explicit, !canvas.bounds.isEmpty, visible.intersects(page) {
            let reserve = index == pages.sheets.count
            guard let id = reserve ? pages.sheets.last?.id : pages.sheets[index].id else { return false }
            pageLayoutState.edgePageSelection = .init(index: index, id: id, reserve: reserve, y: canvas.contentOffset.y,
                                      zoom: z, size: canvas.bounds.size)
            if currentPage != index { publishPage(index) }
        }
        return currentPage == index
    }

    enum PageListAction {
        case insertAfter(UUID?) // nil means the current page, including the trailing writing surface
        case insertBefore(UUID)
        case moveTo(UUID, position: Int, replacing: UUID)
        case move(UUID, by: Int, across: UUID)
        case delete(UUID)

        func indices(in sheets: [NotePages.Sheet], current: Int) -> (source: Int, target: Int)? {
            guard !sheets.isEmpty else { return nil }
            switch self {
            case let .insertAfter(id):
                guard sheets.count < NotePages.limit else { return nil }
                let source: Int
                if let id {
                    guard let i = sheets.firstIndex(where: { $0.id == id }) else { return nil }
                    source = i
                } else {
                    source = min(max(0, current), sheets.count - 1)
                }
                return (source, source + 1)
            case let .insertBefore(id):
                guard sheets.count < NotePages.limit, let i = sheets.firstIndex(where: { $0.id == id }) else { return nil }
                return (i, i)
            case let .moveTo(id, target, expected):
                guard sheets.indices.contains(target), sheets[target].id == expected, id != expected,
                      let i = sheets.firstIndex(where: { $0.id == id }) else { return nil }
                return (i, target)
            case let .move(id, delta, adjacent):
                guard delta == -1 || delta == 1, let i = sheets.firstIndex(where: { $0.id == id }),
                      sheets.indices.contains(i + delta), sheets[i + delta].id == adjacent else { return nil }
                return (i, i + delta)
            case let .delete(id):
                guard sheets.count > 1, let i = sheets.firstIndex(where: { $0.id == id }) else { return nil }
                return (i, min(i, sheets.count - 2))
            }
        }
    }

    /// Resolve a menu action against today's sheets, not the SwiftUI row's old
    /// index. A refused menu action must not commit a draft or its IME composition.
    func applyPageListAction(_ action: PageListAction) -> Bool {
        guard canEditPages, !committingNotebookEdit, let before = pages else { return false }
        let inserting: Bool
        switch action {
        case .insertAfter, .insertBefore: inserting = true
        default: inserting = false
        }
        if inserting, before.sheets.count >= NotePages.limit {
            issue = PageEditLimit().localizedDescription
            return false
        }
        if inlineText != nil {
            guard textEditor?.markedTextRange == nil,
                  action.indices(in: before.sheets, current: currentPage) != nil else { return false }
            finishCanvasText()
        }
        // A completed text edit may have materialized the trailing virtual sheet.
        guard canEditPages, !committingNotebookEdit, let pages,
              let (source, target) = action.indices(in: pages.sheets, current: currentPage) else { return false }
        var sheets = pages.sheets
        switch action {
        case .moveTo:
            let moved = sheets.remove(at: source)
            sheets.insert(moved, at: target)
        case .insertAfter, .insertBefore: sheets.insert(.init(pattern: sheets[source].pattern), at: target)
        case .move: sheets.swapAt(source, target)
        case .delete: sheets.remove(at: source)
        }
        // commitPages checks again after native ink capture and creates one undo transaction.
        do { return try commitPages(sheets, focus: target, additions: [], replacing: pages, explicitFocus: true) }
        catch { issue = error.localizedDescription; return false }
    }

    func fitPages() {
        guard pages != nil else { setZoom(1); return }
        let index = currentPage
        setZoom(NotePages.fit(canvas.bounds.size))
        showPage(index)
    }

    func promoteReserve() {
        guard var next = pages, next.sheets.count < NotePages.limit else { return }
        next.sheets.append(.init(pattern: next.pattern(next.sheets.count)))
        setPageLayout(next)
        constrainPages()
        changed(.content(scope: .all))
    }

    func promoteReserveIfNeeded() {
        guard let pages, pages.count > pages.sheets.count else { return }
        let spare = pages.frame(pages.sheets.count)
        if canvas.drawing.strokes.contains(where: { spare.intersects($0.renderBounds) }) { promoteReserve() }
    }

    func settlePageInk() {
        guard let pages else { return }
        let first = pageLayoutState.lastPageStrokeCount ?? observedDrawing.strokes.count
        let incoming = canvas.drawing.strokes
        pageLayoutState.checkingBounds = true
        defer { pageLayoutState.checkingBounds = false }
        let hadContact = pageLayoutState.lastPageStrokeCount != nil
        pageLayoutState.lastPageStrokeCount = nil
        guard incoming.count > first else {
            // Native lasso (and native redo) may translate a stroke without
            // appending one. A virtual sheet with ink must become a real sheet.
            if hasUnreportedInk || (hadContact && instrument == .lasso) { promoteReserveIfNeeded() }
            return
        }
        // Interior strokes stay entirely on PencilKit's normal path.
        let tail = incoming.dropFirst(first)
        if tail.contains(where: { !pages.frame(pages.index($0.renderBounds.midY)).contains($0.renderBounds) }) {
            rememberNativeInk(canvas)
            let source = drawing.strokes
            let changedInk = Array(source.prefix(first)) + source.dropFirst(first).compactMap { pages.bounded($0) }
            install(PKDrawing(strokes: changedInk))
            changed(.ink(appendable: false))
            updateHistory()
        }
        let spare = pages.frame(pages.sheets.count)
        if canvas.drawing.strokes.dropFirst(first).contains(where: { spare.intersects($0.renderBounds) }) {
            promoteReserve()
        }
        if showPageTools { showPageTools = false }
    }

    var canEditPages: Bool {
        ready && !isFocused && !inkBusy && !voice.locked && !zoomingBoard && moving == nil && transformSource == nil
    }

    func installPages(_ state: Board, replacing previous: Board) {
        // The caller already captured the live board before its synchronous edit.
        // On undo/redo, snapshot at replay time, not when this closure is created.
        history.registerUndo(withTarget: self) { target in
            target.installPages(previous, replacing: target.scene)
        }
        pageLayoutState.lastPageStrokeCount = nil
        setPageLayout(state.pages)
        installGroups(state.inkGroups)
        setContents(state.blocks, drawing: state.drawing)
        go(to: state.center, animated: false)
        showPageTools = state.drawing.strokes.isEmpty && state.blocks.isEmpty
        changed(.content(scope: .all))
        updateHistory()
    }

    var canInsertPendingPDFPages: Bool { canEditPages && !typingOnCanvas && !committingNotebookEdit }

    // The unmaterialized last sheet means “after the last real sheet”.
    var pdfInsertionPage: UUID? {
        guard let sheets = pages?.sheets, !sheets.isEmpty else { return nil }
        return sheets[min(max(0, currentPage), sheets.count - 1)].id
    }

    func containsPDFInsertionPage(_ id: UUID) -> Bool {
        pages?.sheets.contains(where: { $0.id == id }) == true
    }

    @discardableResult
    func editPages(_ updated: [NotePages.Sheet], focus index: Int, additions: [BoardBlock] = []) -> Bool {
        finishCanvasText()
        guard canEditPages, let pages else { return false }
        do { return try commitPages(updated, focus: index, additions: additions, replacing: pages) }
        catch { issue = error.localizedDescription; return false }
    }

    // A stale plan can be retried. A page limit must reach the importer as
    // an error so it doesn't ask the student to pick the same file again.
    private func commitPages(_ updated: [NotePages.Sheet], focus index: Int, additions: [BoardBlock],
                             replacing pages: NotePages, explicitFocus: Bool = false) throws -> Bool {
        guard !updated.isEmpty, updated.count <= NotePages.limit, blocks.count + additions.count <= 10_000,
              Set(updated.map(\.id)).count == updated.count else { throw PageEditLimit() }
        captureNativeChanges()
        // Native capture can materialize an additional sheet after the plan
        // was made. The caller must retry instead of overwriting live work.
        guard pages == self.pages, canEditPages, !hasUnreportedInk else { return false }
        let before = scene
        guard var next = pages.reordered(before, into: updated) else { throw PageEditLimit() }
        next.blocks.append(contentsOf: additions)
        next.center.y = pages.frame(index).minY + (canvas.bounds.height / 2 - 72) / canvas.zoomScale
        installPages(next, replacing: before)
        showPage(index, explicit: explicitFocus)
        return true
    }

    @discardableResult
    func insertPages(_ files: [BoardBlock], after destination: UUID? = nil) throws -> Bool {
        guard pages != nil, canEditPages, !files.isEmpty else { throw DocumentError.invalid }
        // Inline text can materialize the virtual trailing sheet. Plan insertions
        // only after that final edit so a newly created sheet cannot be lost.
        finishCanvasText()
        guard canEditPages, let pages else { return false }
        let previousIndex: Int
        if let destination {
            guard let index = pages.sheets.firstIndex(where: { $0.id == destination }) else { return false }
            previousIndex = index
        } else {
            previousIndex = currentPage
        }
        var sheets = pages.sheets
        if sheets.count == 1, blocks.isEmpty, drawing.strokes.isEmpty { sheets.removeAll() }
        let position = min(previousIndex + 1, sheets.count)
        guard sheets.count + files.count <= NotePages.limit, blocks.count + files.count <= 10_000 else {
            throw PageEditLimit()
        }
        sheets.insert(contentsOf: files.map { _ in NotePages.Sheet() }, at: position)
        var placed = files
        for i in placed.indices {
            let box = pages.frame(position + i)
            placed[i].center(at: CGPoint(x: box.midX, y: box.midY))
        }
        guard try commitPages(sheets, focus: position, additions: placed, replacing: pages) else { return false }
        instrument = .pen
        return true
    }
}

import PencilKit
import SwiftUI
import PDFKit

extension CanvasController {
    func trackPDFPage(interrupted: Bool = false) {
        // A spread's gutter resolves to its left page. Don't replace the
        // reader's explicit right-page selection during an interruption.
        guard let item = hit(boardCenter, reading: true), item.continuousPDF,
              !interrupted || item.mode == "single",
              let index = blocks.firstIndex(where: { $0.id == item.id }), blocks[index].page != item.page else { return }
        setDocumentPage(item.page, at: index)
        if selected == item.id { positionObjects() }
        changed(.readingPage)
    }

    /// For a new placement, membership (not the selected ID) acknowledges that the canvas accepted it.
    /// A rejected edit must never consume the caller's ready-to-place preview.
    func placeStagedBlock(_ block: BoardBlock, centerNew: Bool) -> Bool {
        apply(block, centerNew: centerNew)
        // New objects are normally appended. Keep the general membership check for other layouts.
        guard blocks.last?.id == block.id || blocks.contains(where: { $0.id == block.id }) else {
            if issue == nil {
                issue = block.kind == .pdf
                    ? String(localized: "PDF 还未放入笔记。请完成当前操作后再试。", table: "Documents")
                    : String(localized: "内容还未放入笔记。请完成当前操作后再试。", table: "Documents")
            }
            return false
        }
        return true
    }

    func apply(_ incoming: BoardBlock, centerNew: Bool = true) {
        if let focus, incoming.id != focus.id,
           focus.original.blocks.contains(where: { $0.id == incoming.id }) { return }
        if incoming.supportsMarkup {
            guard !inkBusy else { return }
            captureNativeChanges()
        }
        var block = incoming
        let existing = blocks.first { $0.id == block.id }
        if block.kind == .pdf {
            if block.pdfSizes == nil {
                do { block.pdfSizes = try Documents.pageSizes(Documents.document(block.data)) }
                catch { issue = error.localizedDescription; return }
            }
            if let existing, block.mode == existing.mode, block.page == existing.page,
               block.mode == "flip", existing.frame.width != block.frame.width {
                let center = CGPoint(x: block.frame.midX, y: block.frame.midY)
                let gap: CGFloat = (block.pdfSizes?.count ?? 0) > block.page - block.page % 2 + 1 ? 2 : 0
                let ratio = (block.frame.width - gap) / (existing.frame.width - gap)
                block.pdfSizes = block.pdfSizes?.map { CGSize(width: $0.width * ratio, height: $0.height * ratio) }
                block.updatePDFFrame()
                block.center(at: center)
            } else { block.updatePDFFrame() }
        }
        if centerNew && existing == nil { block.center(at: boardCenter) }
        if let pages { block = pages.fitted(block) }
        guard block.valid else { issue = String(localized: "内容超过画板支持的范围", table: "Canvas"); return }
        if block.continuousPDF, let current = existing, current.mode == block.mode,
           current.frame == block.frame, current.page != block.page,
           let index = blocks.firstIndex(where: { $0.id == block.id }) {
            // Navigation doesn't move any ink or consume undo history in a continuous layout.
            setDocumentPage(block.page, at: index)
            changed(.readingPage)
        } else if let current = existing, current.continuousPDF, current.mode != block.mode,
                  let index = blocks.firstIndex(where: { $0.id == block.id }),
                  let reflowed = Documents.reflowPDF(from: current, to: block, drawing: drawing,
                                                     above: Array(blocks.dropFirst(index + 1))) {
            change(block.id, to: block, drawing: reflowed)
        } else if block.supportsMarkup, let current = existing {
            var old = current
            var drawing = self.drawing
            do {
                if block.frame != current.frame || block.rotation != current.rotation ||
                    block.page != current.page || block.mode != current.mode {
                    let above = Documents.blocksAbove(old.id, in: blocks)
                    try Documents.collectPageInk(&old, drawing: &drawing, above: above)
                    block.markupInk = old.markupInk
                    try Documents.restorePageInk(&block, drawing: &drawing)
                    let navigation = current.page != incoming.page && current.mode == incoming.mode
                        && current.data == incoming.data && current.rotation == incoming.rotation
                    change(block.id, to: block, drawing: drawing, navigation: navigation)
                } else {
                    change(block.id, to: block)
                }
            } catch { issue = error.localizedDescription; return }
        } else if block.pdfSizes != nil, block.pageInk != nil {
            var drawing = self.drawing
            do { try Documents.restorePageInk(&block, drawing: &drawing) }
            catch { issue = error.localizedDescription; return }
            change(block.id, to: block, drawing: drawing)
        } else {
            change(block.id, to: block)
        }
        instrument = .move
        selected = block.id
        if block.pdfSizes != nil {
            // Page-only navigation already selects the block; file panels fall
            // back to that selection when no PDF preference exists yet. Writing
            // the same or first passive selection back would count as a tool
            // preference change and force a full checkpoint while reading.
            if let current = tools.selectedPDF, current != block.id { tools.selectedPDF = block.id }
            if let existing, existing.page != block.page || existing.mode != block.mode {
                go(to: block.focusCenter, animated: false)
            }
        }
    }
}

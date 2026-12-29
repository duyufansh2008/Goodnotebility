import PencilKit

/// A flip-mode PDF parks invisible ink inside the original page. Keep an
/// equivalent fingerprint in page coordinates, without retaining the PDF
/// or any of the student's strokes.
struct LivePaperInk {
    let file: String
    let page: Int
    let record: TutorWritingReceipt

    @MainActor static func project(_ stroke:PKStroke, receipt:TutorWritingReceipt, in board:Board) -> Self? {
        for var file in board.blocks.reversed() where file.kind == .pdf && file.mode == "flip" &&
            file.canvasBounds.intersects(stroke.renderBounds) {
            var drawing = PKDrawing(strokes:[stroke])
            file.markupInk = nil
            let above = Documents.blocksAbove(file.id,in:board.blocks)
            guard (try? Documents.collectPageInk(&file,drawing:&drawing,above:above)) == true,
                  let (index,data) = file.markupInk?.first, let local = try? PKDrawing(data:data),
                  let item = try? TutorWritingReceipt(question:receipt.question,page:receipt.page,location:receipt.location,
                                                      blocks:[],strokes:local.strokes) else { continue }
            return Self(file:file.id,page:index,record:item)
        }
        return nil
    }

    @MainActor func remove(from board:inout Board) throws -> Bool {
        guard let i = board.blocks.firstIndex(where:{ $0.id == file && $0.kind == .pdf }) else { return false }
        var block = board.blocks[i]
        if var ink = block.markupInk, let data = ink[page] {
            var contents = Board.notebook()
            contents.drawing = try PKDrawing(data:data)
            let (remaining,matched) = TutorWritingReceipt.removing([record],from:contents)
            guard !matched.isEmpty else { return false }
            ink[page] = remaining.drawing.strokes.isEmpty ? nil : remaining.drawing.dataRepresentation()
            block.markupInk = ink.isEmpty ? nil : ink
            board.blocks[i] = block
            return true
        }

        // Flipping back may round the world transform during restoration.
        // Replay the same page transform and still require an exact match.
        guard let data = record.inkData, block.mode == "flip" else { return false }
        block.markupInk = [page:data]
        var visible = PKDrawing()
        guard try Documents.restorePageInk(&block,drawing:&visible) else { return false }
        let restored = try TutorWritingReceipt(question:record.question,page:record.page,location:record.location,
                                                blocks:[],strokes:visible.strokes)
        let (remaining,matched) = TutorWritingReceipt.removing([restored],from:board)
        guard !matched.isEmpty else { return false }
        board = remaining
        return true
    }
}

extension LiveSession {
    /// Keep related text, figures and circles independently retractable.
    func remember(_ receipt:TutorWritingReceipt,in board:Board) {
        let ids = Set(receipt.ids), keys = Set(receipt.keys)
        let blocks = board.blocks.filter { ids.contains($0.id) }
        let strokes = board.drawing.strokes.filter { keys.contains($0.groupKey) }
        guard strokes.count == receipt.keys.count, blocks.count == receipt.ids.count else {
            receipts.append(receipt)
            return
        }
        var parts = [TutorWritingReceipt]()
        var projected = [String:LivePaperInk]()
        do {
            for block in blocks {
                parts.append(try TutorWritingReceipt(question:UUID().uuidString,page:receipt.page,
                                                     location:block.frame,blocks:[block],strokes:[]))
            }
            for stroke in strokes {
                let item = try TutorWritingReceipt(question:UUID().uuidString,page:receipt.page,
                                                   location:stroke.renderBounds,blocks:[],strokes:[stroke])
                projected[item.id] = LivePaperInk.project(stroke,receipt:item,in:board)
                parts.append(item)
            }
        } catch { receipts.append(receipt); return }
        paperInk.merge(projected) { _,new in new }
        receipts.append(contentsOf:parts)
    }

    func removingWriting(from board:Board,only ids:Set<String>? = nil) throws -> (Board,Int) {
        let receipts = self.receipts.filter { ids?.contains($0.id) ?? true }
        let (stripped,removed) = TutorWritingReceipt.removing(receipts,from:board)
        let handled = Set(removed.map(\.id))
        var next = stripped
        var count = removed.count
        for (id,projected) in paperInk where !handled.contains(id) && (ids?.contains(id) ?? true) {
            if try projected.remove(from:&next) { count += 1 }
        }
        return (next,count)
    }
}

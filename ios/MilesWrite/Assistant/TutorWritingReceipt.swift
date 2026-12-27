import Foundation
import PencilKit
import UIKit
import CryptoKit

/// The private conversation keeps only IDs, generated ink and object digests.
/// No original document, provider credentials, permission or executable plan.
struct TutorWritingReceipt: Codable, Equatable, Identifiable {
    var id: String { TutorWritingProgress.key(page,question) }
    var label: String { number.map { "\($0) · \(question)" } ?? question }
    let number: Int?
    let question: String
    let page: String
    let location: CGRect
    let ids: [String]
    let keys: [String]
    let digest: Data
    let inkData: Data?

    private static func fingerprint(_ blocks: [BoardBlock]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return Data(SHA256.hash(data:try encoder.encode(blocks)))
    }

    init(question:String, page:String, location:CGRect, blocks:[BoardBlock], strokes:[PKStroke], number:Int? = nil) throws {
        self.number = number
        self.question = question
        self.page = page
        self.location = location
        ids = blocks.map(\.id)
        keys = strokes.map(\.groupKey)
        digest = try Self.fingerprint(blocks)
        inkData = strokes.isEmpty ? nil : PKDrawing(strokes:strokes).dataRepresentation()
    }

    func intact(in scene:Board) -> Bool {
        let objects = Set(ids), ink = Set(keys)
        let blocks = scene.blocks.filter { objects.contains($0.id) }
        let strokes = scene.drawing.strokes.filter { ink.contains($0.groupKey) }
        guard !objects.isEmpty || !ink.isEmpty, ids == blocks.map(\.id), keys == strokes.map(\.groupKey),
              keys.count == ink.count, keys.allSatisfy({ scene.inkGroups[$0] == nil }) else { return false }
        guard (try? Self.fingerprint(blocks)) == digest else { return false }
        if strokes.isEmpty { return inkData == nil }
        // A newly constructed PKDrawing has its own ID. Compare strokes, including
        // transform, masks and ink, using the same normalization on both sides.
        guard let inkData, let original = try? PKDrawing(data:inkData), original.strokes.count == strokes.count,
              let canonical = try? PKDrawing(data:PKDrawing(strokes:strokes).dataRepresentation()) else { return false }
        return BoardStore.hasPrefix(canonical.strokes,original)
    }

    /// A selective undo is itself a normal editor operation. Never rewind the
    /// document snapshot over the student's later ink, moved labels or pages.
    static func removing(_ records:[Self], from current:Board) -> (Board, [Self]) {
        let safe = records.filter { $0.intact(in:current) }
        let objects = Set(safe.flatMap(\.ids)), ink = Set(safe.flatMap(\.keys))
        var updated = current
        updated.blocks.removeAll { objects.contains($0.id) }
        if !ink.isEmpty { updated.drawing = PKDrawing(strokes:current.drawing.strokes.filter { !ink.contains($0.groupKey) }) }
        return (updated,safe)
    }
}

struct TutorWritingProgress: Codable {
    let signature: Data
    var reportID: UUID?
    var written = [TutorWritingReceipt]()
    var omitted = Set<String>()
    var checked = Set<String>()
    var complete = false

    static func key(_ page: String, _ question: String) -> String { page + ":" + question }

    init(plan:TutorWritingPlan, pages:[TutorWritingLeaf], local:Bool) {
        let identity = plan.policy.identity
        let parts = [identity.workspace,identity.book.uuidString,identity.thread.uuidString,
                     plan.route.providerID,plan.input.question,plan.previousID?.uuidString ?? "",local ? "local":"online"] + pages.map(\.id).sorted()
        signature = Data(SHA256.hash(data:Data(parts.joined(separator:"\u{0}").utf8)))
    }

    mutating func forget(_ removed:[TutorWritingReceipt]) {
        for record in removed { omitted.insert(Self.key(record.page,record.question)) }
        written.removeAll { removed.contains($0) }
    }

    func includes(_ page:String, _ question:String) -> Bool {
        omitted.contains(Self.key(page,question)) || written.contains { $0.page == page && $0.question == question }
    }
}

extension CanvasController {
    var acceptsTutorWriting: Bool {
        canEditPages && !typingOnCanvas && !committingNotebookEdit && !hasUnreportedInk &&
        canvas.drawingGestureRecognizer.state == .possible && !canvas.isDragging && !canvas.isDecelerating &&
        inkSelection == nil && status != .failed && editorOwnerGeneration != nil
    }

    func appendWriting(_ edit:TutorWritingEdit, question:String, leaf:TutorWritingLeaf) throws -> TutorWritingReceipt {
        guard acceptsTutorWriting else { throw TutorError() }
        try applyNotebookEdit(adding:edit.blocks,appending:edit.ink)
        // Fitting to paged paper and conversion from the active ink origin
        // may change coordinates. Fingerprint the actual committed tail.
        return try TutorWritingReceipt(question:question,page:leaf.id,location:edit.bounds,
            blocks:Array(blocks.suffix(edit.blocks.count)),strokes:Array(drawing.strokes.suffix(edit.ink.count)),
            number:leaf.source == nil ? nil:leaf.number)
    }

    func revealWriting(_ receipt:TutorWritingReceipt) throws {
        guard acceptsTutorWriting, receipt.intact(in:scene) else {
            throw TutorError("批注已更改，请核对",table:"Assistant")
        }
        let rect = receipt.location
        let zoom = min(canvas.zoomScale,max(canvas.minimumZoomScale,
            min(view.bounds.width*0.82/max(1,rect.width),view.bounds.height*0.68/max(1,rect.height))))
        applyZoom(zoom,anchor:CGPoint(x:rect.midX,y:rect.midY),at:CGPoint(x:view.bounds.midX,y:view.bounds.midY))
    }

    func retractWriting(_ records:[TutorWritingReceipt]) throws -> [TutorWritingReceipt] {
        guard acceptsTutorWriting else { throw TutorError() }
        let current = scene
        let (updated,safe) = TutorWritingReceipt.removing(records,from:current)
        if !safe.isEmpty { installPages(updated,replacing:current) }
        return safe
    }
}

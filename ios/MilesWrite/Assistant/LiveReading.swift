import PencilKit
import SwiftUI

/// One frozen world rectangle drives the disclosure, raster and coordinate mapping.
struct LiveReading {
    let area: CGRect
    let key: String
    let label: String
    var sheet: Int?
    var expanded: Bool { key != "screen" }

    @MainActor static func plan(view: CGRect, pages: NotePages?, current: Int, blocks: [BoardBlock],
                                selected: String?, screenOnly: Bool) -> Self {
        let screen = Self(area:view,key:"screen",label:String(localized:"仅当前画面",table:"Assistant"))
        guard !screenOnly, CanvasController.canCapture(view) else { return screen }
        if let pages, pages.sheets.indices.contains(current) {
            let frame = pages.frame(current)
            guard frame.intersects(view) else { return screen }
            return Self(area:frame,key:"paper-\(pages.sheets[current].id)",
                        label:String(localized:"整张笔记纸 · 第 \(current+1) 页",table:"Assistant"),sheet:current)
        }
        guard pages == nil else { return screen }
        let files = blocks.filter { $0.kind == .pdf && $0.canvasBounds.intersects(view) }
        let chosen = files.first { $0.id == selected } ?? (files.count == 1 ? files.first : nil)
        if let file = chosen, file.rotation == 0, let leaves = try? TutorWritingLeaf.pdf(file,all:[file]) {
            let center = CGPoint(x:view.midX,y:view.midY)
            let visible = leaves.filter { $0.area.intersects(view) }
            if let target = visible.first(where:{ $0.area.contains(center) }) ?? (visible.count == 1 ? visible.first : nil),
               CanvasController.canCapture(target.area),
               !blocks.contains(where: { $0.id != file.id && ($0.kind == .pdf || $0.kind == .image) &&
                   $0.canvasBounds.intersects(target.area) }) {
                return Self(area:target.area,key:"pdf-\(target.id)",
                            label:TutorSources.displayName(file) + " · " + String(localized:"PDF 第 \(target.number) 页及页上批注",table:"Assistant"))
            }
        }
        guard files.isEmpty else { return screen }
        let area = view.insetBy(dx:-view.width * 0.22,dy:-view.height * 0.22)
        // Bound expansion to related content already intersecting this view.
        guard !blocks.contains(where:{ !$0.canvasBounds.intersects(view) && $0.canvasBounds.intersects(area) }) else { return screen }
        return Self(area:area,key:"near-\(area)",label:String(localized:"画面及四周各 22% 的白板",table:"Assistant"))
    }

    @MainActor func sanitized(_ source: Board) throws -> Board {
        guard expanded, CanvasController.canCapture(area),
              TutorSources.permitsCanvasCapture(source.blocks,in:area) else {
            throw TutorError("不能读取这片区域，请改用当前画面或选择其他资料。",table:"Assistant")
        }
        var scene = source
        scene.blocks = source.blocks.filter {
            $0.canvasBounds.intersects(area) && $0.liveMemo == nil && $0.exerciseCode == nil &&
                [.pdf,.text,.sheet,.image].contains($0.kind)
        }
        scene.drawing = PKDrawing(strokes:source.drawing.strokes.filter { $0.renderBounds.intersects(area) })
        return scene
    }

    @MainActor func image(on board: CanvasController) throws -> UIImage {
        if !expanded {
            guard let image = board.tutorSnapshot() else { throw TutorError() }
            return image
        }
        let scene = try sanitized(board.scene)
        let renderer = NoteRenderer(scene,pages:scene.pages ?? NotePages())
        return try renderer.liveImage(in:area,sheet:sheet)
    }
}

import PencilKit
import SwiftUI

/// Only the preview tracks the drag and the current camera. A chosen point
/// belongs to the paper, so resizing a window cannot reinterpret it as a pixel
/// in the new window. Until the first tap the default follows the viewport.
struct AttachmentPlacement: View {
    let board: CanvasController
    let item: BoardBlock
    let layout: DeskLayout
    let size: CGSize
    let showsActions: Bool
    let cancel: () -> Void
    let confirm: (CGPoint?) -> Void

    @State private var target: CGPoint?
    @State private var viewport: CGRect?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let visible = viewport ?? board.visible
        let zoom = board.canvas.zoomScale
        let preview = Self.preview(item, target: target, viewport: visible, pages: board.pages)
        let offscreen = target != nil && !visible.intersects(preview.frame)
        let center = CGPoint(x: (preview.frame.midX - visible.minX) * zoom,
                             y: (preview.frame.midY - visible.minY) * zoom)
        ZStack(alignment: .topLeading) {
            Color.clear.contentShape(Rectangle()).gesture(DragGesture(minimumDistance: 0).onChanged {
                target = Self.location($0.location, size: size, viewport: board.visible, zoom: board.canvas.zoomScale)
            })
            BlockLayer(item: preview, selected: true)
                .scaleEffect(zoom).opacity(0.68).position(center).allowsHitTesting(false)
                .accessibilityHidden(true)
            if showsActions {
                actions(offscreen: offscreen)
                    .frame(maxWidth: layout.workWidth)
                    .frame(width: layout.workWidth, height: max(1, layout.work.height - 58),
                           alignment: .bottom)
                    .offset(x: layout.work.minX, y: layout.work.minY)
            }
        }
        .frame(width: size.width, height: size.height).clipped()
        // A Pencil shortcut can open the palette mid-drag. Keep the paper
        // point, but give the foreground panel and its dismissal tap priority.
        .opacity(showsActions ? 1 : 0)
        .allowsHitTesting(showsActions)
        .onReceive(board.viewportChanges) { viewport = board.visible }
        .onChange(of: size) { _, _ in viewport = board.visible }
    }

    static func location(_ point: CGPoint, size: CGSize, viewport: CGRect, zoom: CGFloat) -> CGPoint {
        CGPoint(x: viewport.minX + min(size.width, max(0, point.x)) / zoom,
                y: viewport.minY + min(size.height, max(0, point.y)) / zoom)
    }

    static func preview(_ item: BoardBlock, target: CGPoint?, viewport: CGRect, pages: NotePages?) -> BoardBlock {
        var copy = item
        copy.center(at: target ?? CGPoint(x: viewport.midX, y: viewport.midY))
        return pages?.fitted(copy) ?? copy
    }

    private func actions(offscreen: Bool) -> some View {
        let row = layout.workWidth >= 460 && !typeSize.isAccessibilitySize
        let stack = row ? AnyLayout(HStackLayout(spacing: 16)) : AnyLayout(VStackLayout(spacing: 4))
        return stack {
            VStack(alignment: row ? .leading : .center, spacing: 2) {
                Text(verbatim: item.title).font(.subheadline.weight(.semibold))
                    .lineLimit(1).truncationMode(.middle)
                if offscreen {
                    Text("预览已移出画面", tableName: "Documents")
                } else {
                    Text("轻点或拖动来调整位置", tableName: "Documents")
                }
            }
            .font(.footnote).foregroundStyle(.secondary)
            .frame(maxWidth: row ? 230 : 320)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { buttons(offscreen: offscreen) }.fixedSize()
                VStack(spacing: 4) { buttons(offscreen: offscreen) }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 6).deskGlass(radius: 18)
    }

    @ViewBuilder private func buttons(offscreen: Bool) -> some View {
        Button(role: .cancel, action: cancel) {
            Text("取消").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }.accessibilityIdentifier("placement-cancel")
        if offscreen {
            Button { target = nil } label: {
                Text("移到画面中央", tableName: "Documents").frame(minHeight: 44)
            }
            .accessibilityIdentifier("placement-recenter")
            .buttonStyle(.borderedProminent)
        } else {
            Button {
                let current = Self.preview(item, target: target, viewport: board.visible, pages: board.pages)
                guard target == nil || board.visible.intersects(current.frame) else {
                    viewport = board.visible
                    return
                }
                confirm(target)
            } label: {
                Text("放在这里").frame(minHeight: 44)
            }
            .accessibilityIdentifier("placement-confirm")
            .buttonStyle(.borderedProminent)
        }
    }
}

import SwiftUI

/// Measured only in window points. The dock's work area already excludes the
/// tool rail, keyboard, Stage Manager edges and camera cutout.
extension DeskLayout {
    func tutorPanel(wide: Bool) -> CGRect {
        let narrow = work.width < 720
        let width = narrow ? work.width : min(work.width, wide
            ? min(920,max(620,work.width*0.72))
            : min(680,max(496,work.width*0.46)))
        let reserve = work.height < 500 ? 0.0 : 60.0
        let height = max(1,work.height-reserve*2)
        let left = edge == .right ? work.maxX-width : work.minX
        return CGRect(x:left,y:work.minY+reserve,width:width,height:height)
    }
}

struct TutorFrame<Content: View>: View {
    let layout: DeskLayout
    let collapsed: Bool
    let wide: Bool
    @ViewBuilder var content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let box = layout.tutorPanel(wide:wide)
        content()
            .frame(width:box.width,height:box.height)
            .clipShape(RoundedRectangle(cornerRadius:26,style:.continuous))
            .shadow(color:.black.opacity(0.12),radius:14,y:4)
            // Keep restored controls under the first tap while the panel fades in.
            .opacity(collapsed ? 0 : 1)
            .allowsHitTesting(!collapsed)
            .accessibilityHidden(collapsed)
            .position(x:box.midX,y:box.midY)
            .animation(reduced ? nil : .easeOut(duration:0.16),value:wide)
            .animation(reduced ? nil : .easeOut(duration:0.14),value:collapsed)
    }
}

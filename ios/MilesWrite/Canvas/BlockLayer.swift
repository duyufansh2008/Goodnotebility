import SwiftUI

struct BlockLayer: View {
    let item: BoardBlock
    let selected: Bool
    var body: some View {
        Group {
            if item.kind == .text || item.kind == .sheet { BlockContent(block: item) }
            else { DocumentView(block: item) }
        }
        .frame(width: item.frame.width, height: item.frame.height)
        .clipped()
        .overlay {
            if selected {
                Rectangle().stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [7, 4]))
            }
        }
    }
}

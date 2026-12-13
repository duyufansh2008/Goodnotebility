import SwiftUI

struct BlockLayer: View {
    let item: BoardBlock
    let selected: Bool
    var voice: RecordingSession?
    var body: some View {
        Group {
            if item.kind == .recording, let voice { RecordingBlock(item: item, voice: voice) }
            else if item.kind == .text || item.kind == .sheet { BlockContent(block: item) }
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

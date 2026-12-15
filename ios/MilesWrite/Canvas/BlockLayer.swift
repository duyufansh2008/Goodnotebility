import SwiftUI

struct BlockLayer: View {
    let item: BoardBlock
    let selected: Bool
    var voice: RecordingSession?
    var question: TutorMistake?
    var scope: String?
    var dimmed = false
    var body: some View {
        Group {
            if let question {
                QuestionTile(card: question, scope: scope).opacity(dimmed ? 0.28 : 1)
            } else if item.kind == .recording, let voice { RecordingBlock(item: item, voice: voice) }
            else if item.kind == .text || item.kind == .sheet { BlockContent(block: item) }
            else if let graph = item.mathGraph { GraphPicture(graph:graph) }
            else if let diagram = item.diagram {
                DiagramLayer(diagram: diagram).accessibilityLabel(item.title)
            } else { DocumentView(block: item) }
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

// Keep labels and paths in a common coordinate system at every scale.
// The backing PNG is only needed for export and older clients.
private struct DiagramLayer: View {
    let diagram: TutorDiagram

    var body: some View {
        SwiftUI.Canvas { context, size in
            context.scaleBy(x: size.width / 640, y: size.height / 400)
            for line in diagram.lines {
                var path = Path()
                for point in line.points where point.count == 2 {
                    let position = CGPoint(x: point[0], y: point[1])
                    if path.isEmpty { path.move(to: position) } else { path.addLine(to: position) }
                }
                context.stroke(path, with: .color(Color(uiColor: line.color.tutorColor ?? .black)), lineWidth: 2)
            }
            for label in diagram.labels {
                let text = Text(verbatim: label.text).font(.system(size: 15)).foregroundColor(.black)
                let resolved = context.resolve(text)
                let width = resolved.measure(in: CGSize(width: 640, height: 400)).width
                let origin = CGPoint(x: max(3, min(637 - width, label.x)), y: max(0, min(380, label.y - 10)))
                context.draw(resolved, at: origin, anchor: .topLeading)
            }
        }
        .background(.white)
        .accessibilityElement(children: .ignore)
    }
}

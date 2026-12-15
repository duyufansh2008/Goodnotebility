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
            else if let graph = item.mathGraph {
                BoardGraphImage(graph: graph, size: item.frame.size)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: graph.accessibleTitle))
            }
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

// Board objects are scaled by their UIKit host. Keep an entire, bounded
// backing image through every transform, including the first zoom frame.
// The live editor and vector export still draw from the original graph.
struct BoardGraphImage: UIViewRepresentable {
    let graph: MathGraph
    let size: CGSize
    @Environment(\.colorScheme) private var scheme

    final class Surface: UIImageView {
        private var source: MathGraph?
        private var renderedSize = CGSize.zero
        private var darkPaper = false

        func display(_ graph: MathGraph, frameSize: CGSize, dark: Bool) {
            let pixels = graph.outputSize(CGRect(origin: .zero, size: frameSize))
            guard source != graph || renderedSize != pixels || dark != darkPaper else { return }
            let layout = CGSize(width: max(1, pixels.width / 2), height: max(1, pixels.height / 2))
            let next = GraphDrawing(graph: graph, size: layout, dark: dark).preview(scale: 2)
            UIView.performWithoutAnimation {
                self.image = next
            }
            source = graph
            renderedSize = pixels
            darkPaper = dark
        }
    }

    func makeUIView(context: Context) -> Surface {
        let view = Surface(frame: .zero)
        view.contentMode = .scaleToFill
        view.isUserInteractionEnabled = false
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return view
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: Surface, context: Context) -> CGSize? { size }
    func updateUIView(_ view: Surface, context: Context) {
        view.display(graph, frameSize: size, dark: scheme == .dark)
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

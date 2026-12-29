import SwiftUI
import UniformTypeIdentifiers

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
            else if item.liveMemo != nil { LiveMemoTab(item:item) }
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
struct DiagramLayer: View {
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

struct LiveMemoTab: View {
    let item: BoardBlock
    var body: some View {
        HStack(spacing:6) {
            Image(systemName:"note.text")
            if item.frame.width > 90 {
                Text(verbatim:item.text).font(.system(size:item.size)).lineLimit(2)
                    .frame(maxWidth:.infinity,alignment:.leading)
            }
        }.padding(.leading,8).padding(.trailing,item.frame.width > 90 ? 44 : 8)
            .frame(maxWidth:.infinity,maxHeight:.infinity)
            .foregroundStyle(Color(white:0.16))
            .background(Color(red:1,green:0.93,blue:0.63),in:RoundedRectangle(cornerRadius:10))
    }
}

private struct LiveMemoReader: View {
    @ObservedObject var board: CanvasController
    @ObservedObject var account: CloudAccount
    let item: BoardBlock
    @State private var copied = false
    @Environment(\.scenePhase) private var phase

    var body: some View {
        VStack(spacing:10) {
            HStack {
                Image(systemName:"note.text")
                Text("便签",tableName:"Assistant").font(.headline)
                Spacer()
                Button {
                    guard phase == .active, UIApplication.shared.isProtectedDataAvailable, !account.workspaceLocked,
                          board.ready, board.expandedMemoID == item.id, board.blocks.contains(item) else { return }
                    UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier:item.text]],options:[.localOnly:true])
                    copied = true
                } label: {
                    Image(systemName:copied ? "checkmark" : "doc.on.doc").frame(width:44,height:44)
                }
                .accessibilityLabel("复制")
                Button { board.expandedMemoID = nil } label: {
                    Image(systemName:"xmark").frame(width:44,height:44).contentShape(Rectangle())
                }.accessibilityLabel(Text("收起便签",tableName:"Assistant"))
            }
            Divider()
            ScrollView {
                VStack(alignment:.leading,spacing:14) {
                    LiveMemoContent(content:.init(item),plot:nil,board:board,memoID:item.id)
                    Text("导出纸页时只显示收起的便签。要分享全文，请复制文字。",tableName:"Assistant")
                        .font(.footnote).foregroundStyle(.secondary)
                }.frame(maxWidth:.infinity,alignment:.leading)
            }
        }
        .modifier(LiveMemoPaper())
        .accessibilityIdentifier("paper-live-memo")
        .privacySensitive()
        .onChange(of:item.text) { _,_ in copied = false }
    }
}

extension WritingDesk {
    private var openLiveNote: BoardBlock? {
        guard phase == .active, !account.workspaceLocked, board.ready, !showLibrary, !reading,
              !showSettings, !showQuestions, panel == nil, graphLaunch == nil,
              let id = board.expandedMemoID, let item = board.blocks.first(where:{ $0.id == id }),
              let tag = item.liveMemo else { return nil }
        if let doc = tag.document, let page = tag.page {
            guard let file = board.blocks.first(where:{ $0.id == doc && $0.kind == .pdf }),
                  Documents.spreadRange(file.page,count:Documents.pageCount(file),mode:file.mode).contains(page) else { return nil }
        }
        return item
    }

    @ViewBuilder var expandedLiveMemo: some View {
        if let item = openLiveNote {
            GeometryReader { geometry in
                let wide = geometry.size.width > 640
                let left = wide && item.frame.midX > board.visible.midX
                let margin: CGFloat = wide && toolbarEdge == (left ? ToolbarEdge.left : .right) ? 78 : 12
                let reserved: CGFloat = live?.active == true ? 192 : 72
                LiveMemoReader(board:board,account:account,item:item)
                    .id(item.id)
                    .frame(width:max(0,min(380,geometry.size.width-margin-12)),
                           height:max(0,min(490,geometry.size.height-reserved-74)))
                    .padding(.horizontal,margin).padding(.top,66)
                    .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:left ? .topLeading : .topTrailing)
                    .transition(.opacity)
            }
        }
    }
}

import SwiftUI
import PencilKit
import Observation

extension WritingDesk {
    var webHome: some View {
        Group {
            if !showingIntro {
                PersonalShelf(library: library, account: account, open: { item in
                    guard saveCurrent() else { throw CocoaError(.fileWriteUnknown) }
                    if item.id != book.id { try library.open(item) }
                    showLibrary = false
                }, create: {
                    try create(.notebook(), Board.noteTitle())
                    showLibrary = false
                }, createWhiteboard: {
                    try create(Board())
                    showLibrary = false
                }, remove: { item in
                    guard !account.workspaceLocked, !item.archived else { throw CloudFailure.identity }
                    if item.id == book.id && !saveCurrent() { throw CocoaError(.fileWriteUnknown) }
                    try library.archive(item)
                }, intro: {
                    showingIntro = true
                }, settings: { accountPage in
                    accountSettings = accountPage
                    showSettings = true
                }, search: { panel = .search }, questions: { openFullQuestions { showQuestions = true } })
            } else {
                PublicHome(account: account, start: {
                    showingIntro = false
                    showLibrary = false
                }, back: { showingIntro = false })
            }
        }
        .interactiveDismissDisabled()
        .statusBarHidden(true)
    }
}

private struct HomeBrand: View {
    var personal = false
    var compact = false
    var wordmarkSize: CGFloat = 18

    var body: some View {
        HStack(spacing: 9) {
            Image("Brand").resizable().accessibilityHidden(true)
                .frame(width: personal ? 32 : 30, height: personal ? 32 : 30)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            Text(verbatim: "Goodnotebility")
                .font(personal ? .system(size: compact ? 18 : 21, weight: .semibold) : .custom("Georgia-Italic", size: wordmarkSize))
                .tracking(personal ? -0.8 : 1)
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct PublicHome: View {
    @ObservedObject var account: CloudAccount
    let start: () -> Void
    let back: () -> Void
    private let copy = HomeCopy.active
    private let muted = Color(UIColor(inkHex: "#bccae1"))
    private let mint = Color(UIColor(inkHex: "#a7f2d7"))
    private let night = Color(UIColor(inkHex: "#101b31"))
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var entered = false

    var body: some View {
        GeometryReader { frame in
            let width = min(1280, frame.size.width)
            let inset = max(22, min(72, width * 0.05))
            let compact = width <= 790
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        HomeBrand(compact: compact, wordmarkSize: min(24, max(18, width * 0.02)))
                        Spacer()
                        Button(action: back) {
                            Label(copy.boards, systemImage: "books.vertical")
                                .padding(.horizontal, 16).frame(minHeight: 44).deskMaterial()
                        }
                        .buttonStyle(.plain).accessibilityIdentifier("home-shelf")
                    }.frame(minHeight: compact ? 65 : 82)
                    if compact {
                        VStack(alignment: .leading, spacing: 24) {
                            intro(width: width, height: frame.size.height, compact: true)
                            HomeDemo(copy: copy, compact: width <= 550).frame(height: min(419, max(316, frame.size.height * 0.47)) + 2)
                        }.padding(.top, 24)
                    } else {
                        let gap = max(28, min(80, width * 0.05))
                        HStack(spacing: gap) {
                            intro(width: width, height: frame.size.height, compact: false).frame(width: (width - 2 * inset - gap) * 0.39, alignment: .leading)
                            HomeDemo(copy: copy, compact: false).frame(height: min(510, max(336, frame.size.height * 0.53)) + 2)
                        }.padding(.top, max(28, min(78, frame.size.height * 0.06)))
                    }
                    details(compact: width <= 550, width: width)
                        .padding(.top, min(110, max(48, frame.size.height * 0.10)))
                }
                .frame(width: max(1, width - 2 * inset), alignment: .leading)
                .padding(.bottom, 56)
                .frame(maxWidth: .infinity)
            }
            .background(alignment: .top) {
                ZStack {
                    night
                    ZStack {
                        RadialGradient(colors: [Color(UIColor(inkHex: "#22365a")), .clear],
                                       center: UnitPoint(x: 0.14, y: 0.09), startRadius: 0, endRadius: width * 0.51)
                        RadialGradient(colors: [Color(UIColor(inkHex: "#224c77")), .clear],
                                       center: UnitPoint(x: 0.84, y: 0.36), startRadius: 0, endRadius: width * 0.55)
                        RadialGradient(colors: [Color(UIColor(inkHex: "#578bac")).opacity(0.50),
                                               Color(UIColor(inkHex: "#335879")).opacity(0.21), .clear],
                                       center: UnitPoint(x: 0.69, y: 0.31), startRadius: 0, endRadius: width * 0.61)
                            .opacity(entered || reduced ? 1 : 0.35)
                            .offset(x: entered || reduced ? 0 : -width * 0.07)
                            .animation(reduced ? nil : .timingCurve(0.2, 0.62, 0.2, 1, duration: 2.2), value: entered)
                    }
                    .frame(height: min(880, frame.size.height * 1.17))
                    .frame(maxHeight: .infinity, alignment: .top)
                }.ignoresSafeArea()
            }
        }
        .foregroundStyle(Color(UIColor(inkHex: "#eaf0fa")))
        .preferredColorScheme(.dark)
        .ignoresSafeArea(.container, edges: .bottom)
        .onAppear { entered = true }
    }

    private func intro(width: CGFloat, height: CGFloat, compact: Bool) -> some View {
        let headline = compact ? max(54, min(83, width * 0.11)) : max(51, min(92, width * 0.061))
        let leadSpacing = min(35, max(18, height * 0.038))
        return VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: "Goodnotebility")
                .font(.custom("Georgia", size: headline)).tracking(-headline * 0.007)
                .foregroundStyle(Color(UIColor(inkHex: "#f9f6f0")))
                .lineLimit(1).minimumScaleFactor(0.65).accessibilityAddTraits(.isHeader)
                .offset(y: reduced || entered ? 0 : 14)
                .animation(reduced ? nil : .timingCurve(0.19, 0.74, 0.25, 1, duration: 0.78), value: entered)
            Text(copy.headline)
                .font(.custom("Georgia", size: max(23, min(41, width * 0.03)))).tracking(-0.7)
                .foregroundStyle(mint).padding(.top, 14)
            Text(copy.intro)
                .font(.system(size: max(16, min(19, width * 0.014)))).tracking(0.24).lineSpacing(7.4)
                .foregroundStyle(muted).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: compact ? 445 : 347, alignment: .leading)
                .padding(.top, compact ? 14 : leadSpacing)
                .padding(.bottom, compact ? 18 : leadSpacing)
                .offset(y: reduced || entered ? 0 : 14)
                .animation(reduced ? nil : .easeOut(duration: 0.78).delay(0.11), value: entered)
            Text(copy.cta).font(.system(size: 16, weight: .semibold)).padding(.bottom, 10)
            if account.subject.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { accessButtons }.fixedSize()
                    VStack(alignment: .leading, spacing: 8) { accessButtons }
                }
            } else {
                Button(action: back) { pill(copy.openWorkspace, primary: true) }
            }
            if !account.message.isEmpty {
                Text(account.message).font(.footnote).foregroundStyle(muted).padding(.top, 8)
            }
            policyLinks.padding(.top, 10)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var accessButtons: some View {
        if account.offersSignIn {
            if account.appleAvailable {
                NativeAppleButton { window in
                    Task {
                        await account.perform { try await account.apple(anchor: window) }
                        if account.usesApple, !account.workspaceLocked { back() }
                    }
                }.frame(width: 207, height: 48).disabled(account.working).accessibilityIdentifier("home-apple")
            }
            Button {
                Task {
                    await account.perform { try await account.google() }
                    if !account.subject.isEmpty { back() }
                }
            } label: {
                if account.working { ProgressView().frame(width: 165, height: 48) }
                else { pill(copy.google, primary: true) }
            }
            .accessibilityIdentifier("home-google")
            .disabled(account.working)
        }
        Button(action: start) { pill(copy.tryWriting, primary: !account.offersSignIn) }
            .accessibilityIdentifier("home-start")
            .disabled(account.working)
    }

    private func pill(_ text: String, primary: Bool) -> some View {
        Text(text)
            .font(.system(size: 16, weight: .semibold)).tracking(0.2)
            .padding(.horizontal, 24).frame(minWidth: primary ? 207 : 108, minHeight: 48)
            .foregroundStyle(primary ? Color(UIColor(inkHex: "#142c39")) : .white)
            .background(primary ? mint : Color(UIColor(inkHex: "#243854")), in: Capsule())
    }

    private var policyLinks: some View {
        HStack(spacing: 20) {
            Link(destination: URL(string: "https://miles.bar/write/Privacy")!) { Text(copy.privacy).underline() }
            Link(destination: URL(string: "https://miles.bar/write/Privacy/public")!) { Text(copy.terms).underline() }
        }.font(.system(size: 14)).foregroundStyle(muted)
    }

    private func details(compact: Bool, width: CGFloat) -> some View {
        let gap = min(36, max(15, width * 0.03))
        let heading = max(32, min(58, width * 0.04))
        let pad = min(65, max(30, width * 0.05))
        let height = compact ? 104 : min(150, max(99, width * 0.13))
        let columns = Array(repeating: GridItem(.flexible(), spacing: gap, alignment: .topLeading), count: compact ? 1 : 3)
        return VStack(alignment: .leading, spacing: 0) {
            Rectangle().fill(Color(UIColor(inkHex: "#6d89aa")).opacity(0.33)).frame(height: 1)
            Text(copy.featureTitle).font(.custom("Georgia", size: heading)).tracking(-0.04 * heading)
                .foregroundStyle(Color(UIColor(inkHex: "#f9f6f0")))
                .padding(.top, pad).padding(.bottom, min(34, max(18, width * 0.03)))
            LazyVGrid(columns: columns, alignment: .leading, spacing: 25) {
                ForEach(copy.cards.indices, id: \.self) { i in
                    HomeFigure(index: i, title: copy.cards[i].0, summary: copy.cards[i].1,
                               artHeight: height, viewport: width)
                }
            }
            .padding(.bottom, pad)
            Rectangle().fill(Color(UIColor(inkHex: "#6d89aa")).opacity(0.33)).frame(height: 1)
            VStack(alignment: .leading, spacing: 8) {
                if account.offersSignIn {
                    Text(copy.useTitle).font(.system(size: 18, weight: .semibold))
                    Text(copy.googleUse).lineSpacing(6).foregroundStyle(muted).padding(.bottom, 16)
                }
                Text(copy.tutorTitle).font(.system(size: 18, weight: .semibold))
                Text(copy.tutorUse).lineSpacing(6).foregroundStyle(muted)
            }.font(.system(size: 16)).padding(.top, 30).frame(maxWidth: 760, alignment: .leading)
        }
    }
}

private struct HomeFigure: View {
    let index: Int
    let title: String
    let summary: String
    let artHeight: CGFloat
    let viewport: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var appeared = false

    private var progress: CGFloat { appeared || reduced ? 1 : 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                HomeDots(step: 15, color: Color(UIColor(inkHex: "#9eb8d6")).opacity(0.36))
                GeometryReader { frame in
                    let w = frame.size.width, h = frame.size.height
                    ZStack {
                        switch index {
                        case 0: strokes.frame(width: w * 0.72, height: h * 0.52)
                        case 1: paper(width: w * 0.42, height: h * 0.78)
                        default: answer
                        }
                    }.frame(width: w, height: h)
                }
            }
            .frame(maxWidth: .infinity).frame(height: artHeight)
            .background(Color(UIColor(inkHex: "#172843")))
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color(UIColor(inkHex: "#83aed8")).opacity(0.31)))
            Text(title).font(.system(size: 18, weight: .semibold)).padding(.top, 17)
            Text(summary).font(.system(size: 15.2)).lineSpacing(6.5).lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(Color(UIColor(inkHex: "#bccae1"))).padding(.top, 6)
        }
        .offset(y: (1 - progress) * 14)
        .animation(reduced ? nil : .timingCurve(0.19, 0.74, 0.25, 1, duration: 0.62).delay(Double(index) * 0.075), value: appeared)
        .onAppear { appeared = true }
    }

    private var strokes: some View {
        SwiftUI.Canvas { context, size in
            let colors = ["#c0f3ff", "#a7f2d7", "#8bb4f3"]
            let x: [CGFloat] = [0, 0.16, 0.34]
            let y: [CGFloat] = [0.04, 0.32, 0.65]
            let width: [CGFloat] = [0.62, 0.84, 0.74]
            let weights: [CGFloat] = [1, 5, 3]
            for i in 0...2 {
                let rect = CGRect(x: x[i] * size.width, y: y[i] * size.height,
                                  width: width[i] * size.width, height: size.height * 0.65)
                let base = Path(ellipseIn: rect)
                let shade = Color(UIColor(inkHex: colors[i]))
                context.stroke(base, with: .color(shade.opacity(0.38)), lineWidth: 0.45)
                var arc = Path()
                arc.move(to: CGPoint(x: rect.minX, y: rect.midY))
                arc.addCurve(to: CGPoint(x: rect.maxX, y: rect.midY),
                             control1: CGPoint(x: rect.minX + 3, y: rect.minY - rect.height * 0.13),
                             control2: CGPoint(x: rect.maxX - 3, y: rect.minY - rect.height * 0.13))
                context.stroke(arc, with: .color(shade), lineWidth: weights[i])
            }
        }
        .mask(alignment: .leading) { Rectangle().scaleEffect(x: progress, anchor: .leading).padding(.trailing, -16).padding(.bottom, -20) }
        .rotationEffect(.degrees(-9))
        .animation(reduced ? nil : .easeOut(duration: 0.72).delay(0.16), value: appeared)
    }

    private func paper(width w: CGFloat, height h: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 5)
        return ZStack(alignment: .topLeading) {
            shape.fill(Color(UIColor(inkHex: "#7293b2"))).offset(x: 13, y: 12)
            shape.fill(Color(UIColor(inkHex: "#e9f3fd")))
            ForEach(0..<3, id: \.self) { i in
                Rectangle().fill(Color(UIColor(inkHex: "#7d9dbb")))
                    .frame(width: w * (i == 2 ? 0.49 : 0.67), height: 2)
                    .offset(x: 0.16 * w, y: (0.26 + 0.17 * CGFloat(i)) * h)
            }
            Capsule().fill(Color(UIColor(inkHex: "#60d9ba")).opacity(0.45))
                .frame(width: w * 0.79, height: 12)
                .scaleEffect(x: progress, anchor: .leading)
                .rotationEffect(.degrees(-4))
                .offset(x: 0.12 * w, y: h * 0.36)
                .animation(reduced ? nil : .easeOut(duration: 0.66).delay(0.32), value: appeared)
        }.frame(width: w, height: h).rotationEffect(.degrees(-10))
    }

    private var answer: some View {
        let mint = Color(UIColor(inkHex: "#a7f2d7"))
        let size = min(39, max(25, 0.035 * viewport))
        return Text(verbatim: "y = ax²")
            .font(.custom("Georgia-Italic", size: size)).tracking(0.8)
            .padding(.horizontal, 22).frame(height: size + 20)
            .foregroundStyle(Color(UIColor(inkHex: "#caf5e7")))
            .background(Color(UIColor(inkHex: "#224259")), in: RoundedRectangle(cornerRadius: 11))
            .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(mint.opacity(0.71)))
            .overlay(alignment: .bottomLeading) {
                Path { p in
                    p.move(to: .zero)
                    p.addLine(to: CGPoint(x: 15, y: 0))
                    p.addLine(to: CGPoint(x: 0, y: 8))
                    p.closeSubpath()
                }.fill(mint).frame(width: 15, height: 8).offset(x: 26, y: 7)
            }
            .offset(y: (1 - progress) * 14)
            .animation(reduced ? nil : .easeOut(duration: 0.56).delay(0.30), value: appeared)
    }
}

private struct HomeDots: View {
    let step: CGFloat
    let color: Color
    var body: some View {
        SwiftUI.Canvas { context, size in
            for x in stride(from: step / 2, through: size.width, by: step) {
                for y in stride(from: step / 2, through: size.height, by: step) {
                    context.fill(Path(ellipseIn: CGRect(x: x-0.85, y: y-0.85, width: 1.7, height: 1.7)), with: .color(color))
                }
            }
        }
        .allowsHitTesting(false)
    }
}

private struct HomeDemo: View {
    let copy: HomeCopy
    let compact: Bool
    private let tools = ["pencil", "eraser", "marker", "text", "select"]
    private let names = ["铅笔", "橡皮擦", "荧光笔", "文字", "套索"]
    @State private var index = 0
    @State private var canvas = PKCanvasView()
    @State private var undo = false
    @State private var redo = false
    @State private var title = ""
    @State private var subtitle = ""
    @State private var editing = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var revealed = false

    var body: some View {
        let dark = Color(UIColor(inkHex: "#263d57"))
        let shape = RoundedRectangle(cornerRadius: compact ? 21 : 26)
        return ZStack {
            Color(UIColor(inkHex: "#f6f7f9"))
            HomeDots(step: 24, color: Color(UIColor(inkHex: "#c9cdd3")))
            GeometryReader { frame in
                let narrow = frame.size.width < 460
                let left: CGFloat = narrow ? 22 : 42
                let inner = max(110, min(480, frame.size.width - left - 82))
                Text(title).font(.system(size: narrow ? 22 : 30))
                    .foregroundStyle(Color(UIColor(inkHex: "#122844")))
                    .frame(width: inner + 28, alignment: .leading)
                    .offset(x: left, y: 30)
                Text(subtitle).font(.system(size: 14))
                    .foregroundStyle(Color(UIColor(inkHex: "#325473")))
                    .frame(width: inner + 30, alignment: .leading)
                    .offset(x: left, y: narrow ? 73 : 88)
                HomeDemoCanvas(canvas: canvas, index: index, size: frame.size, undo: $undo, redo: $redo)
            }
            if index == 3 {
                Button { editing = true } label: { Color.clear.contentShape(Rectangle()) }
                    .accessibilityLabel("编辑文字")
            }
            VStack(spacing: 0) {
                ForEach(Array(tools.enumerated()), id: \.element) { i, tool in
                    Button {
                        index = i
                        if i == 3 { editing = true }
                    } label: {
                        DeskIcon(tool, size: 23)
                            .foregroundStyle(index == i ? Color(UIColor(inkHex: "#174e9b")) : dark)
                            .frame(width: 48, height: 48)
                            .background { if index == i { Lens() } }
                            .contentShape(Circle())
                    }.accessibilityLabel(Text(LocalizedStringKey(names[i]))).accessibilityAddTraits(index == i ? .isSelected : [])
                }
            }
            .padding(4).deskMaterial()
            .frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 9)
            HStack(spacing: 0) {
                Button { canvas.undoManager?.undo() } label: { DeskIcon("undo", size: 20).frame(width: 44, height: 44) }
                    .accessibilityLabel("撤销").disabled(!undo)
                Button { canvas.undoManager?.redo() } label: {
                    DeskIcon("redo", size: 20).frame(width: 44, height: 44)
                }.accessibilityLabel("重做").disabled(!redo)
            }
            .padding(2).deskMaterial().foregroundStyle(dark)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .padding(.leading, 14).padding(.bottom, 10)
        }
        .buttonStyle(.plain)
        .environment(\.colorScheme, .light)
        .overlay {
            if !reduced {
                GeometryReader { frame in
                    let width = frame.size.width * 1.32
                    let paper = Color(UIColor(inkHex: "#f6f7f9"))
                    LinearGradient(stops: [
                        .init(color: .clear, location: 0),
                        .init(color: Color(UIColor(inkHex: "#a8e6e8")), location: 0.16),
                        .init(color: paper, location: 0.36), .init(color: paper, location: 1)
                    ], startPoint: UnitPoint(x: 0, y: 0.38), endPoint: UnitPoint(x: 1, y: 0.62))
                    .frame(width: width)
                    .offset(x: width * (revealed ? 1.04 : -0.18))
                    .animation(.timingCurve(0.24, 0.62, 0.27, 1, duration: 1.06).delay(0.14), value: revealed)
                }.allowsHitTesting(false)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color(UIColor(inkHex: "#91bece")).opacity(0.44)).allowsHitTesting(false))
        .shadow(color: Color(UIColor(inkHex: "#040b1f")).opacity(0.44), radius: 32, y: 24)
        .onAppear {
            if !revealed {
                title = copy.paperTitle
                subtitle = copy.paperNote
                revealed = true
            }
        }
        .alert("编辑文字", isPresented: $editing) {
            TextField("标题", text: $title)
            TextField("说明", text: $subtitle)
            Button("完成") { index = 0 }
        }
    }
}

private struct HomeDemoCanvas: UIViewRepresentable {
    let canvas: PKCanvasView
    let index: Int
    let size: CGSize
    @Binding var undo: Bool
    @Binding var redo: Bool

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        let parent: HomeDemoCanvas
        var current = -1
        var seeded = false
        init(_ parent: HomeDemoCanvas) { self.parent = parent }
        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            canvasView.accessibilityValue = String(canvasView.drawing.strokes.count)
            DispatchQueue.main.async { [weak self] in
                self?.parent.undo = canvasView.undoManager?.canUndo ?? false
                self?.parent.redo = canvasView.undoManager?.canRedo ?? false
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> PKCanvasView {
        canvas.drawingPolicy = .anyInput
        canvas.isScrollEnabled = false
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.contentInsetAdjustmentBehavior = .never
        canvas.delegate = context.coordinator
        canvas.overrideUserInterfaceStyle = .light
        canvas.isAccessibilityElement = true
        canvas.accessibilityIdentifier = "home-demo"
        canvas.accessibilityLabel = HomeCopy.active.demo
        return canvas
    }

    func updateUIView(_ canvas: PKCanvasView, context: Context) {
        if !context.coordinator.seeded, size.width > 1, size.height > 1 {
            context.coordinator.seeded = true
            canvas.drawing = Self.seed(size)
            canvas.accessibilityValue = String(canvas.drawing.strokes.count)
        }
        guard context.coordinator.current != index else { return }
        context.coordinator.current = index
        switch index {
        case 1: canvas.tool = PKEraserTool(.bitmap)
        case 2: canvas.tool = PKInkingTool(.marker, color: UIColor(inkHex: "#6cd8b5"), width: 19)
        case 4: canvas.tool = PKLassoTool()
        default: canvas.tool = PKInkingTool(.pen, color: UIColor(inkHex: "#1853b8"), width: 3)
        }
    }

    private static func seed(_ size: CGSize) -> PKDrawing {
        // Same design coordinates as homeSample in src/app/home.ts. Keep the
        // example as editable ink, including the arrow and the highlighter.
        let left: CGFloat = size.width < 460 ? 22 : 42
        let inner = max(110, min(480, size.width - left - 82))
        let top = min(154, size.height * 0.36)
        let bottom = max(top + 50, size.height - 78)
        func plot(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: left + inner * x, y: top + (bottom - top) * y)
        }
        func segment(_ a: CGPoint, _ b: CGPoint, steps: Int) -> [CGPoint] {
            (0...steps).map { i in
                let t = CGFloat(i) / CGFloat(steps)
                return CGPoint(x: a.x + t * (b.x - a.x), y: a.y + t * (b.y - a.y))
            }
        }
        var strokes = [PKStroke]()
        func draw(_ points: [CGPoint], _ width: CGFloat, _ hex: String, marker: Bool = false) {
            let ink = PKInk(marker ? .marker : .pen, color: UIColor(inkHex: hex))
            let controls = points.enumerated().map { index, point in
                PKStrokePoint(location: point, timeOffset: Double(index) / 120,
                              size: CGSize(width: width, height: width),
                              opacity: marker ? 0.9 : 1, force: 0.55, azimuth: 0, altitude: .pi / 2)
            }
            strokes.append(PKStroke(ink: ink, path: PKStrokePath(controlPoints: controls, creationDate: Date())))
        }
        // Densify straight lines so PencilKit does not render just the two
        // tapered ends. The marker has a different nib size from a web pen.
        let axes = segment(plot(0, 0.02), plot(0, 1), steps: 64) + segment(plot(0, 1), plot(1, 1), steps: 64)
        draw(axes, 2, "#9aaab9")
        draw(segment(plot(0.47, 0.38), plot(0.86, 0.21), steps: 35), 26, "#70dfb8", marker: true)
        var curve: [CGPoint] = []
        for i in 0...84 {
            let t = CGFloat(i) / 84
            let wave = sin(t * 2.6 * .pi) * sin(t * .pi)
            curve.append(plot(0.045 + 0.91 * t, 0.80 - 0.68 * t + 0.23 * wave))
        }
        draw(curve, 5, "#1855b4")
        let tip = plot(0.79, 0.40)
        draw(segment(plot(0.74, 0.51), tip, steps: 16) + segment(tip, plot(0.84, 0.51), steps: 16), 3, "#225b9d")
        draw(segment(tip, plot(0.79, 0.71), steps: 24), 3, "#225b9d")
        return PKDrawing(strokes: strokes)
    }
}

// Ephemeral and owned by one editor scene, not by a particular canvas or notebook.
// The desk observes neither the selected category nor scrolling in its body.
@MainActor @Observable
final class ShelfNavigation {
    struct Scope: Equatable {
        let workspace: String
        let generation: UInt64
    }

    struct RemovalReceipt: Equatable {
        let operation = UUID()
        let scope: Scope
        let directory: URL
        let notebook: UUID
        let filename: String

        func archivedItem(in books: [Notebook]) -> Notebook? {
            books.first { $0.archived && $0.id == notebook && $0.filename == filename && $0.directory == directory }
        }
    }

    // One operation in one editor scene. No names, notebook contents or
    // persistent permission; surviving a canvas recreation is intentional.
    private(set) var recentRemoval: RemovalReceipt?

    func recordRemoval(_ archived: Notebook, in scope: Scope) {
        guard owner == scope, archived.archived else { return }
        recentRemoval = RemovalReceipt(scope: scope, directory: archived.directory,
                                      notebook: archived.id, filename: archived.filename)
    }

    func discardRemoval() {
        if recentRemoval != nil { recentRemoval = nil }
    }

    func invalidateRemoval(ifMissingFrom books: [Notebook]) {
        if let recentRemoval, recentRemoval.archivedItem(in: books) == nil { discardRemoval() }
    }

    func archivedItem(for receipt: RemovalReceipt, in scope: Scope?, directory: URL, books: [Notebook]) -> Notebook? {
        guard recentRemoval == receipt, owner == scope, scope == receipt.scope,
              directory == receipt.directory else { return nil }
        return receipt.archivedItem(in: books)
    }

    private var owner: Scope?
    private var category: String?
    private var notebook: UUID?
    private(set) var epoch: UInt64 = 0

    func transition(to scope: Scope?) {
        guard owner != scope else { return }
        discardRemoval()
        category = nil
        notebook = nil
        epoch &+= 1
        owner = scope
    }

    func filter(in scope: Scope?) -> String? {
        guard scope != nil, owner == scope else { return nil }
        return category
    }

    func select(_ value: String?, in scope: Scope?) {
        guard let scope else { return }
        transition(to: scope)
        guard category != value else { return }
        epoch &+= 1
        category = value
        notebook = nil
    }

    func anchor(in scope: Scope?, visible ids: Set<UUID>) -> UUID? {
        guard scope != nil, owner == scope, let notebook, ids.contains(notebook) else { return nil }
        return notebook
    }

    func scrolled(to id: UUID?, first: UUID?, visible ids: Set<UUID>, filter: String?, in scope: Scope?, epoch: UInt64) {
        // A nil callback while a grid is being removed is not a user navigation.
        guard epoch == self.epoch, let scope, let id, ids.contains(id),
              self.filter(in: scope) == filter else { return }
        transition(to: scope)
        // The top includes the existing heading/actions, not just the first tile.
        let next = id == first ? nil : id
        if notebook != next { notebook = next }
    }
}

struct ShelfNavigationHost: ViewModifier {
    let workspace: String
    let generation: UInt64
    let locked: Bool
    let showsShelf: Bool
    @Environment(\.scenePhase) private var phase
    @State private var navigation = ShelfNavigation()

    init(workspace: String, generation: UInt64, locked: Bool, showsShelf: Bool) {
        self.showsShelf = showsShelf
        self.workspace = workspace
        self.generation = generation
        self.locked = locked
    }

    func body(content: Content) -> some View {
        let scope = locked ? nil : ShelfNavigation.Scope(workspace: workspace, generation: generation)
        content.environment(navigation)
            .onChange(of: showsShelf) { _, shown in if !shown { navigation.discardRemoval() } }
            .onChange(of: phase) { _, next in if next != .active { navigation.discardRemoval() } }
            .onChange(of: scope, initial: true) { _, next in navigation.transition(to: next) }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
                navigation.transition(to: nil)
            }
    }
}

/// Read-only metadata for one rendering of the shelf, never cached across
/// notebook or workspace changes. Category counts never need grouped notebooks.
struct ShelfInventory {
    let categories: [String]
    let counts: [String: Int]
    let total: Int
    let visible: [Notebook]
    let visibleIDs: Set<UUID>

    init(_ books: [Notebook], selected: String?) {
        var categories = Set<String>()
        var counts = [String: Int]()
        var total = 0
        var visible = [Notebook]()
        var visibleIDs = Set<UUID>()
        for book in books where !book.archived {
            let label = book.category ?? ""
            if let category = book.category { categories.insert(category) }
            counts[label, default: 0] += 1
            total += 1
            if selected == nil || selected == label {
                visible.append(book)
                visibleIDs.insert(book.id)
            }
        }
        self.categories = categories.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        self.counts = counts
        self.total = total
        self.visible = visible
        self.visibleIDs = visibleIDs
    }

    static func canSelect(_ category: String, in books: [Notebook]) -> Bool {
        // Without an explicit category the shelf shows no category filters.
        var hasCategory = false
        var hasMatch = false
        for book in books where !book.archived {
            hasCategory = hasCategory || book.category != nil
            hasMatch = hasMatch || (book.category ?? "") == category
            if hasCategory && hasMatch { return true }
        }
        return false
    }
}

/// Distinguishes same-name filters without changing their persisted category keys.
struct ShelfCategoryLabels {
    struct Caption: Equatable {
        let name: String
        let source: String?
        var spokenName: String { source.map { "\(name), \($0)" } ?? name }
    }

    private let uncategorized: String
    private let copy: HomeCopy
    private let locale: Locale
    private let hasCollision: Bool

    init(_ inventory: ShelfInventory, uncategorized: String, copy: HomeCopy, locale: Locale) {
        self.uncategorized = uncategorized
        self.copy = copy
        self.locale = locale
        hasCollision = inventory.counts[""] != nil
            && inventory.categories.contains { Self.matches($0, uncategorized, locale: locale) }
    }

    func caption(for filter: String?, defaultName: String) -> Caption {
        guard let filter else { return Caption(name: defaultName, source: nil) }
        if filter.isEmpty {
            return Caption(name: uncategorized, source: hasCollision ? copy.shelfCategorySystem : nil)
        }
        let isCollision = hasCollision && Self.matches(filter, uncategorized, locale: locale)
        return Caption(name: filter, source: isCollision ? copy.shelfCategoryCustom : nil)
    }

    private static func matches(_ lhs: String, _ rhs: String, locale: Locale) -> Bool {
        lhs.compare(rhs, options: [.caseInsensitive, .widthInsensitive], locale: locale) == .orderedSame
    }
}

private struct PersonalShelf: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var supportsMultipleWindows
    @ObservedObject var library: Library
    @ObservedObject var account: CloudAccount
    let open: (Notebook) throws -> Void
    let create: () throws -> Void
    let createWhiteboard: () throws -> Void
    let remove: (Notebook) throws -> Void
    let intro: () -> Void
    let settings: (Bool) -> Void
    let search: () -> Void
    let questions: () -> Void
    @Environment(ShelfNavigation.self) private var navigation
    private var navigationScope: ShelfNavigation.Scope? {
        account.workspaceLocked ? nil : .init(workspace: library.workspace, generation: account.generation)
    }
    private var filter: String? {
        get { navigation.filter(in: navigationScope) }
        nonmutating set { navigation.select(newValue, in: navigationScope) }
    }
    private struct RemovalContext: Equatable {
        let scope: ShelfNavigation.Scope
        let directory: URL
    }
    private struct RemovalRequest {
        let context: RemovalContext
        let item: Notebook
    }
    private struct RemovedShelfRoute: Identifiable {
        let context: RemovalContext
        let id = UUID()
    }

    @State private var removing: RemovalRequest?
    @State private var removedShelf: RemovedShelfRoute?
    @State private var restoreFailure: String?
    @State private var renaming: Notebook?
    @State private var proposedName = ""
    @State private var categorizing: Notebook?
    @State private var categoryName = ""
    @State private var failure: String?
    @State private var localNotesAvailable = false
    private let copy = HomeCopy.active
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var shelfPhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.locale) private var shelfLocale
    private let buttonBlue = Color(UIColor(inkHex: "#155fc5"))
    private var accent: Color { adaptive("#155fc5", "#9ec3ff") }
    private var muted: Color { adaptive("#54647b", "#afbed3") }
    private func adaptive(_ light: String, _ dark: String) -> Color {
        Color(UIColor(inkHex: scheme == .dark ? dark : light))
    }

    var body: some View {
        editableShelf
            .alert("画板分类", isPresented: Binding(get: { categorizing != nil }, set: { if !$0 { categorizing = nil } }),
                   presenting: categorizing) { item in
                TextField("输入学科或用途", text: $categoryName)
                Button("保存") { assign(item, categoryName) }
                    .disabled(categoryName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || categoryName.count > 32)
                Button("取消", role: .cancel) {}
            }
            .alert("Goodnotebility", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("好") { failure = nil }
            } message: { Text(failure ?? "") }
    }

    private var editableShelf: some View {
        shelfLayout
            .onChange(of: removalContext) { _, _ in
                clearRemovalPresentation()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
                clearRemovalPresentation()
            }
            .sheet(item: $removedShelf, onDismiss: { restoreFailure = nil }) { route in
                removedNotebooks(route)
            }
            .alert("移除", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                   presenting: removing) { request in
                Button("移除", role: .destructive) {
                    guard let item = currentRemovalItem(request.item, in: request.context, archived: false) else { return }
                    do {
                        try remove(item)
                        if let archived = currentRemovalItem(item, in: request.context, archived: true) {
                            navigation.recordRemoval(archived, in: request.context.scope)
                            if UIAccessibility.isVoiceOverRunning {
                                UIAccessibility.post(notification: .announcement, argument: undoTitle(for: archived))
                            }
                        }
                    } catch { failure = error.localizedDescription }
                }
                Button("取消", role: .cancel) {}
            } message: { request in
                Text(verbatim: request.item.name + "\n" + settingText("可以在「最近移除」中恢复。"))
            }
            .alert("重命名画板", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
                   presenting: renaming) { item in
                TextField("名称", text: $proposedName)
                Button("保存") {
                    do { try library.rename(item, to: proposedName) }
                    catch { failure = error.localizedDescription }
                }.disabled(proposedName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || proposedName.count > 100)
                Button("取消", role: .cancel) {}
            } message: { _ in
                Text("画板名称最多 100 个字符")
            }
    }

    private var shelfLayout: some View {
        GeometryReader { frame in
            let width = frame.size.width
            let inventory = ShelfInventory(library.books, selected: filter)
            let categoryLabels = ShelfCategoryLabels(inventory, uncategorized: String(localized: "未分类", locale: shelfLocale),
                                                    copy: copy, locale: shelfLocale)
            // Long labels and narrow iPad windows use the same single-pane
            // navigation as iPhone. Selection is shared across both layouts.
            let showsSidebar = width >= 800 && !typeSize.isAccessibilitySize
            HStack(spacing: 0) {
                if showsSidebar {
                    sidebar(inventory, labels: categoryLabels)
                        .frame(width: min(270, max(216, width * 0.26)))
                    Divider()
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if !showsSidebar { header(compact: width <= 570) }
                        shelfHeading(compact: width <= 570, title: categoryLabels.caption(for: filter, defaultName: copy.boards))
                        if !account.workspaceLocked { TutorialShelfOffer() }
                        if !showsSidebar {
                            questionButton
                            if !inventory.categories.isEmpty { filters(inventory, labels: categoryLabels) }
                        }
                        if let context = removalContext,
                           library.books.contains(where: { $0.archived && $0.directory == context.directory }) {
                            Button {
                                removedShelf = RemovedShelfRoute(context: context)
                            } label: {
                                Label(settingText("最近移除"), systemImage: "archivebox")
                                    .frame(minHeight: 44).contentShape(Rectangle())
                            }
                            .foregroundStyle(accent)
                            .accessibilityIdentifier("library-recently-removed")
                        }
                        shelf(visible: inventory.visible, categories: inventory.categories, compact: width <= 570,
                              singleColumn: width < 320 || typeSize.isAccessibilitySize)
                    }
                    .padding(.horizontal, width <= 570 ? 16 : 24)
                    .padding(.top, width <= 570 ? 12 : 20)
                    .padding(.bottom, 48)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollPosition(id: scrollTarget(ids: inventory.visibleIDs, first: inventory.visible.first?.id), anchor: .top)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let receipt = navigation.recentRemoval, let context = removalContext,
               let archived = navigation.archivedItem(for: receipt, in: context.scope,
                                                       directory: context.directory, books: library.books) {
                Button {
                    undoRemoval(receipt)
                } label: {
                    Label {
                        Text(verbatim: undoTitle(for: archived))
                            .multilineTextAlignment(.leading)
                    } icon: { Image(systemName: "arrow.uturn.backward") }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .padding(.horizontal).contentShape(Rectangle())
                }
                .foregroundStyle(accent)
                .background(.regularMaterial)
                .accessibilityIdentifier("library-undo-removal-\(archived.id)")
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .task(id: library.workspace) {
            localNotesAvailable = account.inAccountWorkspace && (try? library.guestCandidates().isEmpty) == false
        }
        .onReceive(library.$books) { books in
            // Observe each publication, not just the final array in a render:
            // restore followed by a new removal must not revive the old undo.
            navigation.invalidateRemoval(ifMissingFrom: books)
        }
        .onChange(of: library.books, initial: true) { _, books in
            if let filter, !ShelfInventory.canSelect(filter, in: books) {
                self.filter = nil
            }
        }
    }

    private var removalContext: RemovalContext? {
        guard shelfPhase == .active, library.workspaceIsReadable,
              UIApplication.shared.isProtectedDataAvailable, let navigationScope else { return nil }
        return RemovalContext(scope: navigationScope, directory: library.current.directory)
    }

    private func clearRemovalPresentation() {
        removing = nil
        removedShelf = nil
        restoreFailure = nil
    }

    private func currentRemovalItem(_ shown: Notebook, in context: RemovalContext, archived: Bool) -> Notebook? {
        guard removalContext == context, shown.directory == context.directory else { return nil }
        return library.books.first {
            $0.id == shown.id && $0.filename == shown.filename && $0.directory == context.directory && $0.archived == archived
        }
    }

    private func undoTitle(for item: Notebook) -> String {
        String(format: settingText("撤销移除「%@」"), locale: .current,
               item.name.isEmpty ? settingText("未命名笔记") : item.name)
    }

    private func undoRemoval(_ receipt: ShelfNavigation.RemovalReceipt) {
        guard let context = removalContext,
              let item = navigation.archivedItem(for: receipt, in: context.scope,
                                                  directory: context.directory, books: library.books) else { return }
        do {
            try library.restoreToShelf(item)
            navigation.discardRemoval()
            if UIAccessibility.isVoiceOverRunning {
                UIAccessibility.post(notification: .announcement, argument: settingText("已恢复到画板列表"))
            }
        } catch { failure = error.localizedDescription }
    }

    private func removedNotebooks(_ route: RemovedShelfRoute) -> some View {
        // Never render a replacement workspace into a previously opened sheet.
        let archived = removalContext == route.context
            ? library.books.filter { $0.archived && $0.directory == route.context.directory } : []
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
        return NavigationStack {
            List(archived) { item in
                Button {
                    restoreRemoved(item, in: route)
                } label: {
                    layout {
                        Text(verbatim: item.name).frame(maxWidth: .infinity, alignment: .leading)
                        Text("恢复").foregroundStyle(accent)
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("恢复")
                .accessibilityValue(Text(verbatim: item.name))
                .accessibilityIdentifier("library-restore-\(item.id)")
            }
            .navigationTitle(settingText("最近移除"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { removedShelf = nil }
                        .accessibilityIdentifier("library-recovery-close")
                }
            }
            .alert("Goodnotebility", isPresented: Binding(get: { restoreFailure != nil }, set: { if !$0 { restoreFailure = nil } })) {
                Button("好") { restoreFailure = nil }
            } message: { Text(restoreFailure ?? "") }
        }
    }

    private func restoreRemoved(_ shown: Notebook, in route: RemovedShelfRoute) {
        guard removedShelf?.id == route.id,
              let item = currentRemovalItem(shown, in: route.context, archived: true) else { return }
        do {
            // Restore the shelf entry in one transaction, without entering the
            // editor, changing the filter or granting any access.
            try library.restoreToShelf(item)
            removedShelf = nil
            if UIAccessibility.isVoiceOverRunning {
                UIAccessibility.post(notification: .announcement, argument: settingText("已恢复到画板列表"))
            }
        } catch { restoreFailure = error.localizedDescription }
    }

    private func shelfHeading(compact: Bool, title: ShelfCategoryLabels.Caption) -> some View {
        let layout = typeSize.isAccessibilitySize || (compact && typeSize >= .xxLarge)
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(spacing: 12))
        return VStack(alignment: .leading, spacing: 6) {
            layout {
                categoryCaption(title, lines: nil)
                    .font(compact ? .title.bold() : .largeTitle.bold())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: title.spokenName))
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 8) {
                Button(action: newBook) {
                    HStack(spacing: 7) {
                        DeskIcon("plus", size: 20)
                        Text("新建笔记本").font(.subheadline.weight(.semibold))
                    }
                    .padding(.horizontal, compact ? 14 : 20).padding(.vertical, 6)
                    .frame(minHeight: 44).foregroundStyle(.white).background(buttonBlue, in: Capsule())
                }.layoutPriority(1).accessibilityIdentifier("library-create")
                    Menu {
                        Button("新建无限白板", systemImage: "rectangle.on.easel") {
                            do { try createWhiteboard() } catch { failure = error.localizedDescription }
                        }.accessibilityIdentifier("library-create-whiteboard")
                    } label: {
                        Image(systemName: "chevron.down").frame(minWidth: 44, minHeight: 44).deskMaterial()
                    }.accessibilityLabel("更多新建选项")
                     .accessibilityIdentifier("library-create-more")
                }
            }
            Button { settings(true) } label: {
                HStack(spacing: 7) {
                    Image(systemName: account.subject.isEmpty ? "person.crop.circle" : "person.crop.circle.badge.checkmark")
                    VStack(alignment: .leading, spacing: 3) {
                        Text(workspaceLabel)
                        if !account.backupMessage.isEmpty {
                            Text(account.backupMessage).font(.footnote)
                        }
                    }.multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    Image(systemName: "chevron.right").font(.caption2)
                }
                .font(.subheadline).foregroundStyle(muted)
                .frame(minHeight: 44).contentShape(Rectangle())
            }.accessibilityIdentifier("library-account")
            if account.inAccountWorkspace && !account.workspaceLocked && localNotesAvailable {
                Button("查看本机笔记", systemImage: "iphone") {
                    do { try account.changeWorkspace(guest: true) }
                    catch { failure = error.localizedDescription }
                }.buttonStyle(.bordered).frame(minHeight: 44)
                 .accessibilityHint("切换到本机笔记，不会上传")
            }
        }
    }

    private func categoryCaption(_ caption: ShelfCategoryLabels.Caption, lines: Int?) -> some View {
        HStack(spacing: 6) {
            Text(verbatim: caption.name).lineLimit(lines)
            if let source = caption.source {
                Text(verbatim: source)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.12), in: Capsule())
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityHidden(true)
            }
        }
    }

    private var questionButton: some View {
        Button(action: questions) { Label("题目本", systemImage: "book.pages").frame(minHeight: 44) }
            .font(.headline)
            .accessibilityIdentifier("library-questions")
    }

    private func sidebar(_ inventory: ShelfInventory, labels: ShelfCategoryLabels) -> some View {
        return ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                brandButton(compact: true)
                HStack(spacing: 8) { navigationButtons(compact: false) }
                questionButton
                Divider().padding(.vertical, 4)
                Text("画板分类").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                sidebarRow(nil, title: labels.caption(for: nil, defaultName: String(localized: "全部")), count: inventory.total)
                ForEach(inventory.categories, id: \.self) { category in
                    sidebarRow(category, title: labels.caption(for: category, defaultName: ""), count: inventory.counts[category] ?? 0)
                }
                if !inventory.categories.isEmpty, let count = inventory.counts[""] {
                    sidebarRow("", title: labels.caption(for: "", defaultName: ""), count: count)
                }
            }
            .padding(14)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
    }

    private func sidebarRow(_ value: String?, title: ShelfCategoryLabels.Caption, count: Int) -> some View {
        Button { filter = value } label: {
            HStack(spacing: 8) {
                Image(systemName: value == nil ? "square.grid.2x2" : "folder")
                    .foregroundStyle(accent).accessibilityHidden(true)
                categoryCaption(title, lines: 2)
                Spacer(minLength: 4)
                Text(count, format: .number).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10).frame(minHeight: 44)
            .background(filter == value ? accent.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .accessibilityLabel(Text(verbatim: title.spokenName))
        .accessibilityValue(Text(count, format: .number))
        .accessibilityAddTraits(filter == value ? .isSelected : [])
    }

    private func filters(_ inventory: ShelfInventory, labels: ShelfCategoryLabels) -> some View {
        return ScrollView(.horizontal) {
            HStack(spacing: 8) {
                filterButton(nil, labels.caption(for: nil, defaultName: String(localized: "全部")), inventory.total)
                ForEach(inventory.categories, id: \.self) { value in
                    filterButton(value, labels.caption(for: value, defaultName: ""), inventory.counts[value] ?? 0)
                }
                if let count = inventory.counts[""] {
                    filterButton("", labels.caption(for: "", defaultName: ""), count)
                }
            }.padding(.horizontal, 2)
        }.scrollIndicators(.hidden)
    }

    private func filterButton(_ value: String?, _ title: ShelfCategoryLabels.Caption, _ count: Int) -> some View {
        Button { filter = value } label: {
            HStack(spacing: 6) {
                categoryCaption(title, lines: 1).font(.subheadline.weight(.medium))
                Text(count, format: .number).font(.footnote.monospacedDigit())
            }
            .padding(.horizontal, 14).padding(.vertical, 6).frame(minHeight: 36)
            .foregroundStyle(filter == value ? accent : muted)
            .background(filter == value ? accent.opacity(0.11) : .clear, in: Capsule())
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(Text(verbatim: title.spokenName))
        .accessibilityValue(Text(count, format: .number))
        .accessibilityAddTraits(filter == value ? .isSelected : [])
    }

    private func assign(_ item: Notebook, _ label: String?) {
        do {
            try library.categorize(item, as: label)
            if filter != nil { filter = label?.trimmingCharacters(in: .whitespacesAndNewlines) }
        } catch { failure = error.localizedDescription }
    }

    private func categoryMenu(_ item: Notebook, categories: [String]) -> some View {
        Menu {
            if supportsMultipleWindows && UIDevice.current.userInterfaceIdiom == .pad {
                Button("在新窗口只读对照", systemImage: "rectangle.on.rectangle") {
                    let route = NotebookReferenceRoute(item.id, library: library, account: account)
                    guard route.resolve(in: library, account: account) != nil else { return }
                    openWindow(id: NotebookReferenceRoute.group, value: route)
                }
                .disabled(account.workspaceLocked)
            }
            Button("重命名", systemImage: "pencil") { proposedName = item.name; renaming = item }
            Divider()
            ForEach(categories, id: \.self) { label in
                Button { assign(item, label) } label: {
                    if item.category == label { Label(label, systemImage: "checkmark") }
                    else { Text(verbatim: label) }
                }
            }
            Button("新建分类", systemImage: "folder.badge.plus") { categoryName = ""; categorizing = item }
            if item.category != nil {
                Button("移出分类", systemImage: "folder.badge.minus") { assign(item, nil) }
            }
            Divider()
            Button("移除", systemImage: "archivebox", role: .destructive) {
                guard let context = removalContext,
                      let active = currentRemovalItem(item, in: context, archived: false) else { return }
                removing = RemovalRequest(context: context, item: active)
            }
            .disabled(removalContext == nil)
            .accessibilityIdentifier("library-delete-\(item.id)")
        } label: {
            Image(systemName: "ellipsis").font(.headline).foregroundStyle(muted)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("更多操作")
        .accessibilityValue(Text(verbatim: item.name))
        .accessibilityIdentifier("library-category-\(item.id)")
    }

    private func newBook() {
        do { try create() } catch { failure = error.localizedDescription }
    }

    private var workspaceLabel: String {
        if account.subject.isEmpty { return copy.local }
        if account.usesApple && !account.visitingGuest { return String(localized: "Apple 账户") }
        return account.visitingGuest ? copy.guest : copy.cloud
    }

    private func header(compact: Bool) -> some View {
        HStack(spacing: 10) {
            brandButton(compact: compact)
            Spacer()
            navigationButtons(compact: compact)
        }
    }

    private func brandButton(compact: Bool) -> some View {
        Button(action: intro) { HomeBrand(personal: true, compact: compact).frame(minHeight: 44) }
            .accessibilityIdentifier("library-intro").accessibilityLabel(copy.introMenu)
    }

    @ViewBuilder private func navigationButtons(compact: Bool) -> some View {
        Button(action: search) {
            HStack(spacing: 7) {
                DeskIcon("search", size: 21)
                if !compact && !typeSize.isAccessibilitySize { Text("搜索").font(.subheadline.weight(.medium)) }
            }.padding(.horizontal, compact ? 0 : 17)
                .frame(minWidth: 44, minHeight: 44).deskMaterial()
        }.accessibilityLabel("搜索").accessibilityIdentifier("library-search")
        Button { settings(false) } label: {
            DeskIcon("settings", size: 21).frame(width: 44, height: 44).deskMaterial()
        }.accessibilityLabel("设置").accessibilityIdentifier("library-settings")
    }

    private struct PreviewScope: Hashable {
        let workspace: String
        let directory: URL
        let generation: UInt64
        let enabled: Bool
    }

    // Capture the slice for this layout. Old callbacks cannot record a position
    // into another category/account, or resurrect it after the device locks.
    private func scrollTarget(ids: Set<UUID>, first: UUID?) -> Binding<UUID?> {
        let scope = navigationScope
        let category = filter
        let epoch = navigation.epoch
        return Binding {
            guard scope == navigationScope, epoch == navigation.epoch else { return nil }
            return navigation.anchor(in: scope, visible: ids)
        } set: { id in
            guard scope == navigationScope, shelfPhase == .active,
                  UIApplication.shared.isProtectedDataAvailable else { return }
            navigation.scrolled(to: id, first: first, visible: ids, filter: category, in: scope, epoch: epoch)
        }
    }

    private func shelf(visible: [Notebook], categories: [String], compact: Bool, singleColumn: Bool) -> some View {
        let columns = singleColumn ? [GridItem(.flexible())] : compact
            ? [GridItem(.flexible(), spacing: 16), GridItem(.flexible())]
            : [GridItem(.adaptive(minimum: 192), spacing: 18)]
        let scope = PreviewScope(workspace: library.workspace, directory: library.current.directory,
                                 generation: account.generation, enabled: !account.workspaceLocked && shelfPhase == .active)
        return ShelfPreviewGrid(directory: scope.enabled ? scope.directory : nil) { worker, revision in
            LazyVGrid(columns: columns, alignment: .leading, spacing: compact ? 14 : 20) {
                ForEach(visible) { item in
                    shelfItem(item, categories: categories,
                              worker: worker, revision: revision, scope: scope)
                }
            }
            .scrollTargetLayout()
        }.id(scope)
    }

    private func shelfItem(_ item: Notebook, categories: [String], worker: ShelfThumbnailWorker,
                           revision: UInt, scope: PreviewScope) -> some View {
        let current = item.id == library.current.id
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return ZStack(alignment: .bottomTrailing) {
            Button {
                do { try open(item) } catch { failure = error.localizedDescription }
            } label: {
                VStack(alignment: .leading, spacing: 0) {
                    Rectangle()
                        .fill(Color(uiColor: .tertiarySystemGroupedBackground))
                        .aspectRatio(1.05, contentMode: .fit)
                        .overlay {
                            Image(systemName: "doc")
                                .font(.largeTitle.weight(.light)).foregroundStyle(.tertiary)
                        }
                        .overlay {
                            if scope.enabled {
                                ShelfThumbnailTile(book: item, dark: scheme == .dark, worker: worker, revision: revision) {
                                    !account.workspaceLocked && account.generation == scope.generation &&
                                    library.workspace == scope.workspace && library.current.directory == item.directory &&
                                    library.books.contains { $0.id == item.id && !$0.archived }
                                }.id(scheme == .dark)
                            }
                        }
                        .clipped()
                        .accessibilityHidden(true)
                    Divider()
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: item.name).font(.headline)
                            .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                            .fixedSize(horizontal: false, vertical: true)
                        if current || item.category != nil {
                            HStack(spacing: 5) {
                                if current { Image(systemName: "bookmark.fill").foregroundStyle(accent) }
                                Text(verbatim: item.category ?? String(localized: "当前画板")).lineLimit(1)
                            }.font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.leading, 12).padding(.trailing, 48).padding(.vertical, 6)
                    .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                }
                .multilineTextAlignment(.leading).contentShape(Rectangle())
            }
            .accessibilityLabel(Text(verbatim: item.name))
            .accessibilityValue(Text(verbatim: item.category ?? ""))
            .accessibilityAddTraits(current ? .isSelected : [])
            .accessibilityIdentifier("library-board-\(item.id)")
            categoryMenu(item, categories: categories).padding(4)
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(shape)
        .overlay { shape.strokeBorder(Color(uiColor: .separator).opacity(0.35), lineWidth: 0.5).allowsHitTesting(false) }
    }
}

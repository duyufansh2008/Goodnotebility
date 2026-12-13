import SwiftUI
import PencilKit

extension WritingDesk {
    var webHome: some View {
        Group {
            if hasEntered {
                PersonalShelf(library: library, account: account, open: { item in
                    guard saveCurrent() else { throw CocoaError(.fileWriteUnknown) }
                    if item.id != book.id { try library.open(item) }
                    showLibrary = false
                }, create: {
                    try create(Board())
                    showLibrary = false
                }, settings: {
                    showLibrary = false
                    showSettings = true
                }, route: { target in
                    showLibrary = false
                    panel = target
                })
            } else {
                PublicHome(account: account, start: {
                    hasEntered = true
                    showLibrary = false
                }, loggedIn: { hasEntered = true })
            }
        }
        .interactiveDismissDisabled()
    }
}

private struct HomeBrand: View {
    var personal = false
    var compact = false

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(Color(UIColor(inkHex: "#f6f4ec")))
                DeskIcon("pencil", size: 18).foregroundStyle(Color(UIColor(inkHex: "#272a25")))
            }.frame(width: 31, height: 31)
            if personal {
                Text(verbatim: "Miles Write").font(.system(size: compact ? 18 : 21, weight: .semibold)).tracking(-0.8)
            } else {
                Text(verbatim: "Miles-write").font(.custom("Georgia-Italic", size: compact ? 18 : 23))
            }
        }
        .fixedSize().accessibilityElement(children: .combine)
    }
}

private struct PublicHome: View {
    @ObservedObject var account: CloudAccount
    let start: () -> Void
    let loggedIn: () -> Void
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
                    HomeBrand(compact: compact)
                        .frame(height: compact ? 64 : 82)
                    if compact {
                        VStack(alignment: .leading, spacing: 24) {
                            intro(width: width, compact: true)
                            HomeDemo(copy: copy, compact: true).frame(height: min(536, max(398, frame.size.height * 0.47)))
                        }.padding(.top, 24)
                    } else {
                        let gap = max(28, min(80, width * 0.05))
                        HStack(spacing: gap) {
                            intro(width: width, compact: false).frame(width: (width - 2 * inset - gap) * 0.39, alignment: .leading)
                            HomeDemo(copy: copy, compact: false).frame(height: min(558, max(436, frame.size.height * 0.53)))
                        }.padding(.top, max(28, min(78, frame.size.height * 0.06)))
                    }
                    details(compact: compact, width: width)
                        .padding(.top, compact ? 52 : min(110, max(48, frame.size.height * 0.10)))
                }
                .frame(width: max(1, width - 2 * inset), alignment: .leading)
                .padding(.bottom, 56)
                .frame(maxWidth: .infinity)
            }
            .background(alignment: .top) {
                ZStack {
                    night
                    RadialGradient(colors: [Color(UIColor(inkHex: "#213554")), .clear],
                                   center: UnitPoint(x: 0.12, y: 0.13), startRadius: 0, endRadius: width * 0.66)
                    RadialGradient(colors: [Color(UIColor(inkHex: "#385f82")), Color(UIColor(inkHex: "#243e5b")).opacity(0.65), .clear],
                                   center: UnitPoint(x: 0.73, y: 0.28), startRadius: 0,
                                   endRadius: max(width * 0.55, frame.size.height * 0.65))
                        .opacity(entered || reduced ? 1 : 0.3)
                        .animation(reduced ? nil : .easeOut(duration: 1.9), value: entered)
                }.ignoresSafeArea()
            }
        }
        .foregroundStyle(Color(UIColor(inkHex: "#eaf0fa")))
        .preferredColorScheme(.dark)
        .onAppear { entered = true }
    }

    private func intro(width: CGFloat, compact: Bool) -> some View {
        let headline = max(51, min(92, width * 0.061))
        return VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: "Miles-write")
                .font(.custom("Georgia", size: headline)).tracking(-headline * 0.068)
                .foregroundStyle(Color(UIColor(inkHex: "#f9f6f0")))
                .lineLimit(1).minimumScaleFactor(0.76).accessibilityAddTraits(.isHeader)
            Text(copy.headline)
                .font(.custom("Georgia", size: max(23, min(41, width * 0.03)))).tracking(-0.7)
                .foregroundStyle(mint).padding(.top, 14)
            Text(copy.intro)
                .font(.system(size: max(16, min(19, width * 0.014)))).lineSpacing(6)
                .foregroundStyle(muted).fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, compact ? 18 : 28)
            Text(copy.cta).font(.system(size: 16, weight: .semibold)).padding(.bottom, 10)
            if account.subject.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { accessButtons }.fixedSize()
                    VStack(alignment: .leading, spacing: 8) { accessButtons }
                }
            } else {
                Button(action: loggedIn) { pill(copy.openWorkspace, primary: true) }
            }
            if !account.message.isEmpty {
                Text(account.message).font(.footnote).foregroundStyle(muted).padding(.top, 8)
            }
            policyLinks.padding(.top, 10)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var accessButtons: some View {
        Button {
            Task {
                await account.perform { try await account.google() }
                if !account.subject.isEmpty { loggedIn() }
            }
        } label: {
            if account.working { ProgressView().frame(width: 165, height: 48) }
            else { pill(copy.google, primary: true) }
        }
        .accessibilityIdentifier("home-google")
        .disabled(account.working)
        Button(action: start) { pill(copy.tryWriting, primary: false) }
            .accessibilityIdentifier("home-start")
            .disabled(account.working)
    }

    private func pill(_ text: String, primary: Bool) -> some View {
        Text(text)
            .font(.system(size: 15, weight: .semibold)).padding(.horizontal, 24).frame(height: 48)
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
        let columns = Array(repeating: GridItem(.flexible(), spacing: 36, alignment: .topLeading), count: compact ? 1 : 3)
        return VStack(alignment: .leading, spacing: 28) {
            Rectangle().fill(.white.opacity(0.16)).frame(height: 1)
            Text(copy.featureTitle).font(.custom("Georgia", size: max(30, min(48, width * 0.04)))).padding(.top, 24)
            LazyVGrid(columns: columns, alignment: .leading, spacing: 28) {
                ForEach(copy.cards.indices, id: \.self) { i in
                    VStack(alignment: .leading, spacing: 12) {
                        HomeFigure(index: i)
                            .frame(maxWidth: .infinity).frame(height: 148)
                            .background(Color(UIColor(inkHex: "#192a45")), in: RoundedRectangle(cornerRadius: 13))
                            .overlay(RoundedRectangle(cornerRadius: 13).stroke(.white.opacity(0.13)))
                        Text(copy.cards[i].0).font(.title3.weight(.medium))
                        Text(copy.cards[i].1).lineSpacing(5).foregroundStyle(muted)
                    }
                }
            }
            Rectangle().fill(.white.opacity(0.16)).frame(height: 1).padding(.vertical, 15)
            Group {
                Text(copy.useTitle).font(.title2.weight(.medium))
                Text(copy.googleUse).lineSpacing(6).foregroundStyle(muted)
                Text(copy.tutorTitle).font(.title2.weight(.medium))
                Text(copy.tutorUse).lineSpacing(6).foregroundStyle(muted)
                policyLinks
            }.frame(maxWidth: 820, alignment: .leading)
        }
    }
}

private struct HomeFigure: View {
    let index: Int

    var body: some View {
        ZStack {
            HomeDots(step: 15, color: .white.opacity(0.18))
            switch index {
            case 0:
                SwiftUI.Canvas { context, size in
                    var p = Path()
                    p.move(to: CGPoint(x: 0.13 * size.width, y: 0.68 * size.height))
                    p.addCurve(to: CGPoint(x: 0.88 * size.width, y: 0.27 * size.height),
                               control1: CGPoint(x: 0.42 * size.width, y: -0.32 * size.height),
                               control2: CGPoint(x: 0.54 * size.width, y: 1.41 * size.height))
                    context.stroke(p, with: .color(Color(UIColor(inkHex: "#a7f2d7"))),
                                   style: StrokeStyle(lineWidth: 5, lineCap: .round))
                }
            case 1:
                ForEach(0..<2, id: \.self) { row in
                    RoundedRectangle(cornerRadius: 6).fill(.white.opacity(row == 0 ? 0.44 : 0.93))
                        .frame(width: 128, height: 96).overlay {
                            if row == 1 {
                                VStack(alignment: .leading, spacing: 8) {
                                    ForEach(0..<5, id: \.self) { i in
                                        Capsule().fill(i == 2 ? .mint : Color.gray.opacity(0.45))
                                            .frame(width: i == 4 ? 55 : 88, height: i == 2 ? 7 : 3)
                                    }
                                }
                            }
                        }
                        .rotationEffect(.degrees(row == 0 ? 5 : -9))
                }
            default:
                Text(verbatim: "y = ax²").font(.custom("Georgia-Italic", size: 42))
                    .padding(18).background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 18))
            }
        }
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

    var body: some View {
        let dark = Color(UIColor(inkHex: "#10294a"))
        return ZStack {
            Color(UIColor(inkHex: "#f6f7f9"))
            HomeDots(step: 24, color: Color(UIColor(inkHex: "#c9cdd3")))
            VStack(alignment: .leading, spacing: 16) {
                Text(title).font(.system(size: compact ? 22 : 30))
                    .foregroundStyle(dark)
                Text(subtitle).font(.system(size: 14))
                    .foregroundStyle(Color(UIColor(inkHex: "#305888")))
                Spacer()
            }
            .padding(.leading, compact ? 22 : 42).padding(.top, 34).padding(.trailing, 64)
            .frame(maxWidth: .infinity, alignment: .leading)
            HomeDemoCanvas(canvas: canvas, index: index, undo: $undo, redo: $redo)
                .accessibilityLabel(copy.demo)
            if index == 3 {
                Color.clear.contentShape(Rectangle()).onTapGesture { editing = true }
            }
            VStack(spacing: 0) {
                ForEach(tools.indices, id: \.self) { i in
                    Button {
                        index = i
                        if i == 3 { editing = true }
                    } label: {
                        DeskIcon(tools[i], size: 23)
                            .foregroundStyle(index == i ? Color(UIColor(inkHex: "#164b8a")) : dark)
                            .frame(width: 48, height: 48)
                            .background(index == i ? Color(UIColor(inkHex: "#cbdff1")).opacity(0.75) : .clear, in: Circle())
                            .contentShape(Circle())
                    }.accessibilityLabel(names[i]).accessibilityAddTraits(index == i ? .isSelected : [])
                }
            }
            .padding(4).deskMaterial()
            .frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 9)
            HStack(spacing: 0) {
                Button { canvas.undoManager?.undo() } label: { DeskIcon("undo", size: 20).frame(width: 44, height: 44) }
                    .accessibilityLabel("撤销").disabled(!undo)
                Button { canvas.undoManager?.redo() } label: {
                    DeskIcon("undo", size: 20).scaleEffect(x: -1).frame(width: 44, height: 44)
                }.accessibilityLabel("重做").disabled(!redo)
            }
            .padding(2).deskMaterial().foregroundStyle(dark)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .padding(.leading, 14).padding(.bottom, 10)
        }
        .buttonStyle(.plain)
        .environment(\.colorScheme, .light)
        .clipShape(RoundedRectangle(cornerRadius: compact ? 22 : 28))
        .shadow(color: .black.opacity(0.16), radius: 32, y: 16)
        .onAppear { title = copy.paperTitle; subtitle = copy.paperNote }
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
    @Binding var undo: Bool
    @Binding var redo: Bool

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        let parent: HomeDemoCanvas
        var current = -1
        var seeded = false
        init(_ parent: HomeDemoCanvas) { self.parent = parent }
        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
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
        canvas.accessibilityIdentifier = "home-demo"
        return canvas
    }

    func updateUIView(_ canvas: PKCanvasView, context: Context) {
        if !context.coordinator.seeded {
            DispatchQueue.main.async { [weak canvas, weak coordinator = context.coordinator] in
                guard let canvas, let coordinator, !coordinator.seeded, canvas.bounds.width > 0 else { return }
                coordinator.seeded = true
                canvas.drawing = Self.seed(canvas.bounds.size)
            }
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
        let pad: CGFloat = size.width < 450 ? 22 : 42
        let width = max(142, size.width - pad - (size.width < 450 ? 82 : 88))
        let top: CGFloat = size.height < 390 ? 130 : 158
        let h = max(70, size.height - top - 78)
        var strokes = [PKStroke]()
        func draw(_ points: [CGPoint], _ width: CGFloat, _ hex: String, marker: Bool = false) {
            let ink = PKInk(marker ? .marker : .pen, color: UIColor(inkHex: hex))
            let controls = points.enumerated().map { index, point in
                PKStrokePoint(location: CGPoint(x: pad + point.x, y: top + point.y),
                              timeOffset: Double(index) / 120, size: CGSize(width: width, height: width),
                              opacity: marker ? 0.65 : 1, force: 0.7, azimuth: 0, altitude: .pi / 2)
            }
            strokes.append(PKStroke(ink: ink, path: PKStrokePath(controlPoints: controls, creationDate: Date())))
        }
        draw([.zero, CGPoint(x: 0, y: h)], 2.2, "#9dadbf")
        draw([CGPoint(x: 0, y: h), CGPoint(x: width, y: h)], 2.2, "#9dadbf")
        draw([CGPoint(x: width * 0.48, y: h * 0.36), CGPoint(x: width * 0.84, y: h * 0.20)], 21, "#75dfbd", marker: true)
        var curve: [CGPoint] = []
        for i in 0...96 {
            let t = CGFloat(i) / 96
            let y = 0.48 + 0.42 * cos(t * .pi) - 0.11 * cos(t * .pi * 3.6)
            curve.append(CGPoint(x: width * (0.044 + t * 0.912), y: h * y))
        }
        draw(curve, 6, "#1853b8")
        let end = CGPoint(x: width * 0.79, y: h * 0.39)
        draw([CGPoint(x: end.x, y: h * 0.70), end], 3.8, "#215da8")
        for k: CGFloat in [-1, 1] {
            draw([CGPoint(x: end.x + k * width * 0.05, y: h * 0.50), end], 3.8, "#215da8")
        }
        return PKDrawing(strokes: strokes)
    }
}

private struct PersonalShelf: View {
    @ObservedObject var library: Library
    @ObservedObject var account: CloudAccount
    let open: (Notebook) throws -> Void
    let create: () throws -> Void
    let settings: () -> Void
    let route: (DeskPanel) -> Void
    @State private var failure: String?
    private let copy = HomeCopy.active
    private let accent = Color(UIColor(inkHex: "#155fc5"))
    private let palettes = [
        ["#4887dc", "#2156a5"], ["#368a82", "#195a57"], ["#bd7452", "#8b4732"],
        ["#816ac1", "#544197"], ["#496a94", "#243f69"], ["#ad6781", "#783953"]
    ]

    var body: some View {
        GeometryReader { frame in
            let compact = frame.size.width <= 570
            ScrollView {
                VStack(spacing: 0) {
                    header(compact: compact)
                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 9) {
                            Text(copy.boards)
                                .font(.system(size: compact ? 26 : max(29, min(42, frame.size.width * 0.04)), weight: .bold))
                                .tracking(-1).accessibilityAddTraits(.isHeader)
                            Text(account.backupMessage.isEmpty ? copy.local : account.backupMessage)
                                .font(.system(size: 14)).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Spacer(minLength: 5)
                        Button(action: newBook) {
                            HStack(spacing: 7) {
                                Image(systemName: "plus")
                                Text(copy.create)
                            }
                            .font(.system(size: compact ? 14 : 15, weight: .semibold))
                            .padding(.horizontal, compact ? 13 : 20).frame(minHeight: 44)
                            .foregroundStyle(.white).background(accent, in: Capsule())
                        }.fixedSize().accessibilityIdentifier("library-create")
                    }.padding(.top, compact ? 36 : min(88, max(40, frame.size.height * 0.08)))
                        .padding(.bottom, compact ? 22 : 28)
                    shelf(compact: compact)
                }
                .padding(.horizontal, compact ? 18 : max(22, min(74, frame.size.width * 0.05)))
                .padding(.vertical, 24)
                .frame(maxWidth: 1260)
                .frame(maxWidth: .infinity)
            }
        }
        .buttonStyle(.plain)
        .background(Color(UIColor.systemGroupedBackground).ignoresSafeArea())
        .alert("Miles Write", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("好") { failure = nil }
        } message: { Text(failure ?? "") }
    }

    private func newBook() {
        do { try create() } catch { failure = error.localizedDescription }
    }

    private func header(compact: Bool) -> some View {
        HStack(spacing: 10) {
            Menu {
                Button("更多画板选项", systemImage: "books.vertical") { route(.library) }
                Button("更新日志", systemImage: "clock") { route(.journal) }
                Button("账号与云端", systemImage: "person.crop.circle") { route(.account) }
                Button("文件", systemImage: "folder") { route(.assets) }
                Button("画布助教", systemImage: "bubble.left") { route(.assistant) }
            } label: { HomeBrand(personal: true, compact: compact) }
            Spacer(minLength: 0)
            Button { route(.search) } label: {
                HStack(spacing: 7) {
                    DeskIcon("search", size: 21)
                    if !compact { Text("搜索").font(.system(size: 15, weight: .medium)) }
                }.padding(.horizontal, compact ? 0 : 17)
                    .frame(minWidth: 44, minHeight: 44).deskMaterial()
            }.accessibilityLabel("搜索")
            Button(action: settings) {
                DeskIcon("settings", size: 21).frame(width: 44, height: 44).deskMaterial()
            }.accessibilityLabel("设置")
        }
    }

    private func shelf(compact: Bool) -> some View {
        let columns = compact ? [GridItem(.flexible(), spacing: 16), GridItem(.flexible())] : [GridItem(.adaptive(minimum: 204), spacing: 26)]
        return LazyVGrid(columns: columns, alignment: .leading, spacing: compact ? 27 : 36) {
            ForEach(library.books.filter { !$0.archived }) { item in
                let position = library.books.firstIndex(where: { $0.id == item.id }) ?? 0
                Button {
                    do { try open(item) } catch { failure = error.localizedDescription }
                } label: {
                    VStack(alignment: .leading, spacing: 13) {
                        HomeCover(colors: palettes[position % palettes.count], index: position, compact: compact)
                            .aspectRatio(1.46, contentMode: .fit)
                        Text(item.name).font(.system(size: compact ? 15 : 16, weight: .medium))
                            .lineLimit(1).padding(.leading, 3)
                    }
                    .contentShape(Rectangle())
                }
                .accessibilityIdentifier("library-board-\(item.id)")
            }
            Button(action: newBook) {
                VStack(alignment: .leading, spacing: 13) {
                    ZStack {
                        HomeDots(step: 15, color: Color(UIColor(inkHex: "#bfcadb")))
                        Image(systemName: "plus").font(.system(size: 23)).foregroundStyle(accent)
                            .frame(width: 38, height: 38).background(Color(UIColor.systemBackground), in: Circle())
                    }
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(.gray.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [5])))
                    .aspectRatio(1.46, contentMode: .fit)
                    Text(copy.blank).font(.system(size: compact ? 15 : 16, weight: .medium)).foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct HomeCover: View {
    let colors: [String]
    let index: Int
    let compact: Bool

    var body: some View {
        GeometryReader { frame in
            let w = frame.size.width
            let h = frame.size.height
            let edge = Color(UIColor(inkHex: colors[1]))
            let shape = UnevenRoundedRectangle(topLeadingRadius: 6, bottomLeadingRadius: 6,
                                               bottomTrailingRadius: 13, topTrailingRadius: 13)
            ZStack(alignment: .topLeading) {
                shape.fill(edge).offset(y: 5)
                shape.fill(.white).offset(y: 2)
                ZStack(alignment: .topLeading) {
                    LinearGradient(colors: [Color(UIColor(inkHex: colors[0])), edge],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    LinearGradient(stops: [
                        .init(color: .black.opacity(0.13), location: 0),
                        .init(color: .white.opacity(0.13), location: 0.018),
                        .init(color: .clear, location: 0.04),
                        .init(color: .black.opacity(0.13), location: 0.06),
                        .init(color: .white.opacity(0.13), location: 0.066),
                        .init(color: .clear, location: 0.08)
                    ], startPoint: .leading, endPoint: .trailing)
                    Path { path in
                        for line in 0...2 {
                            let y = (0.80 + CGFloat(line) * 0.07) * h
                            path.move(to: CGPoint(x: 0.14 * w, y: y))
                            path.addCurve(to: CGPoint(x: 1.03 * w, y: h * 0.3 + CGFloat(line) * 7),
                                          control1: CGPoint(x: 0.41 * w, y: y - 0.65 * h),
                                          control2: CGPoint(x: 0.66 * w, y: y + 0.17 * h))
                        }
                    }.stroke(.white.opacity(0.37), lineWidth: 1.4)
                    Text(String(format: "%02d", index + 1)).font(.custom("Georgia-Italic", size: compact ? 20 : 26))
                        .foregroundStyle(.white).padding(.leading, w * 0.13).padding(.top, h * 0.12)
                    Rectangle().fill(edge).frame(width: w * 0.04)
                        .overlay(LinearGradient(colors: [.black.opacity(0.2), .white.opacity(0.1), .black.opacity(0.22)],
                                                startPoint: .leading, endPoint: .trailing))
                        .shadow(color: .black.opacity(0.18), radius: 2, x: 1)
                        .offset(x: w * 0.87)
                }.clipShape(shape)
            }
            .shadow(color: Color(UIColor(inkHex: "#162e4c")).opacity(0.18), radius: 8, y: 6)
        }
    }
}

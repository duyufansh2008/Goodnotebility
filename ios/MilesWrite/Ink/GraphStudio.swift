import PencilKit
import CoreHaptics
import SwiftUI

// A gesture belongs to the surface on which it began, even if the fingers
// leave its bounds. Apple Pencil wins over additional palm contacts.
private struct GraphInput: UIViewRepresentable {
    var bounds: CGRect
    var target: GraphSnap.Target?
    var stroke: (CGPoint, UITouch.Phase) -> Void
    var zoom: (Bool, CGPoint, CGPoint, Double, UITouch.Phase) -> Void
    func makeUIView(context: Context) -> Surface { Surface(self) }
    func updateUIView(_ view: Surface, context: Context) {
        let previous = view.owner.target
        view.owner = self
        if let target, previous != target { view.aligned() }
    }
    final class Surface: UIView {
        var owner: GraphInput
        var touches = [UITouch]()
        var start = CGPoint.zero
        var distance = 1.0
        var inside = false
        var pinch = false
        private var lastFeedback = 0.0
        private var canvasFeedback: AnyObject?
        private let phoneFeedback = UISelectionFeedbackGenerator()
        func aligned() {
            let now = ProcessInfo.processInfo.systemUptime
            guard let touch = touches.first, touches.count == 1, now - lastFeedback > 0.15,
                  UserDefaults.standard.object(forKey: "pencilFeedback") as? Bool != false else { return }
            lastFeedback = now
            if touch.type == .pencil {
                if #available(iOS 17.5, *) {
                    if canvasFeedback == nil { canvasFeedback = UICanvasFeedbackGenerator(view: self) }
                    (canvasFeedback as? UICanvasFeedbackGenerator)?.alignmentOccurred(at: touch.location(in: self))
                }
            } else if CHHapticEngine.capabilitiesForHardware().supportsHaptics {
                phoneFeedback.selectionChanged()
            }
        }
        init(_ owner: GraphInput) {
            self.owner = owner
            super.init(frame: .zero)
            isMultipleTouchEnabled = true
            backgroundColor = .clear
        }
        required init?(coder: NSCoder) { nil }
        private func pair() -> (CGPoint, Double) {
            let a = touches[0].location(in: self)
            let b = touches[1].location(in: self)
            return (CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), max(1, hypot(a.x - b.x, a.y - b.y)))
        }
        override func touchesBegan(_ new: Set<UITouch>, with event: UIEvent?) {
            for touch in new.sorted(by: { $0.type == .pencil && $1.type != .pencil }) {
                if touches.first?.type == .pencil || pinch { return }
                if touch.type == .pencil, let finger = touches.first {
                    owner.stroke(finger.location(in: self), .cancelled)
                    touches = []
                }
                touches.append(touch)
                if touches.count == 1 { owner.stroke(touch.location(in: self), .began) }
                if touches.count == 2 {
                    owner.stroke(touch.location(in: self), .cancelled)
                    pinch = true
                    inside = touches.allSatisfy { owner.bounds.contains($0.location(in: self)) }
                    (start, distance) = pair()
                    owner.zoom(inside, start, start, 1, .began)
                }
            }
        }
        override func touchesMoved(_ moved: Set<UITouch>, with event: UIEvent?) {
            if pinch, touches.count == 2 {
                let (current, d) = pair()
                owner.zoom(inside, start, current, d / distance, .moved)
            } else if let t = touches.first, moved.contains(t) {
                owner.stroke(t.location(in: self), .moved)
            }
        }
        private func finish(_ ended: Set<UITouch>, _ phase: UITouch.Phase) {
            guard let t = touches.first, touches.contains(where: ended.contains) else { return }
            if pinch { owner.zoom(inside, start, start, 1, phase) } else { owner.stroke(t.location(in: self), phase) }
            pinch = false
            touches = []
        }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { finish(touches, .cancelled) }
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { finish(touches, .ended) }
    }
}

// PencilKit owns freehand capture. Convert each committed stroke once,
// retaining the original graph coordinates for fitting and later edits.
extension GraphViewport {
    func sketch(_ stroke: PKStroke, color: Int) -> GraphLayer? {
        let count = stroke.path.count
        guard count > 0, size.width > 0, size.height > 0 else { return nil }
        let n = min(2048, max(2, count))
        var points = [GraphPoint]()
        for i in 0..<n {
            let point = stroke.path[i * (count - 1) / (n - 1)].location.applying(stroke.transform)
            let p = math(CGPoint(x: min(max(0, point.x), size.width), y: min(max(0, point.y), size.height)))
            if let last = points.last, i != n - 1, last.distance(p) * scale < 1.3 { continue }
            points.append(p)
        }
        let item = GraphLayer(kind: .sketch, points: points, color: color)
        return item.valid ? item : nil
    }
}

private struct GraphSketchPad: UIViewRepresentable {
    var viewport: GraphViewport
    var color: Int
    var add: (GraphLayer) -> Void
    var navigate: (CGPoint, CGPoint, CGFloat, UITouch.Phase) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> PKCanvasView {
        let pad = PKCanvasView()
        pad.backgroundColor = .clear
        pad.isOpaque = false
        pad.overrideUserInterfaceStyle = .light
        pad.drawingPolicy = .anyInput
        pad.isScrollEnabled = false
        pad.delegate = context.coordinator
        let pinch = UIPinchGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pinch(_:)))
        pinch.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        pinch.cancelsTouchesInView = false
        pad.addGestureRecognizer(pinch)
        return pad
    }
    func updateUIView(_ pad: PKCanvasView, context: Context) {
        let coordinator = context.coordinator
        coordinator.owner = self
        if coordinator.active == nil, coordinator.applied != color {
            pad.tool = PKInkingTool(.monoline, color: GraphDrawing.ink(color, dark: false), width: 2)
            coordinator.applied = color
        }
    }

    @MainActor final class Coordinator: NSObject, PKCanvasViewDelegate {
        var owner: GraphSketchPad
        var active: GraphSketchPad?
        var applied: Int?
        private var origin = CGPoint.zero
        init(_ owner: GraphSketchPad) { self.owner = owner }
        func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
            active = owner
        }
        func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
            let source = active ?? owner
            active = nil
            consume(canvasView, source)
        }
        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            if active == nil { consume(canvasView, owner) }
        }
        private func consume(_ pad: PKCanvasView, _ source: GraphSketchPad) {
            let strokes = pad.drawing.strokes
            guard !strokes.isEmpty else { return }
            pad.drawing = PKDrawing()
            for stroke in strokes {
                if let item = source.viewport.sketch(stroke, color: source.color) { source.add(item) }
            }
        }
        @objc func pinch(_ gesture: UIPinchGestureRecognizer) {
            let p = gesture.location(in: gesture.view)
            switch gesture.state {
            case .began: origin = p; owner.navigate(p, p, 1, .began)
            case .changed: owner.navigate(origin, p, gesture.scale, .moved)
            case .ended: owner.navigate(origin, p, gesture.scale, .ended)
            case .failed, .cancelled: owner.navigate(origin, p, gesture.scale, .cancelled)
            default: break
            }
        }
    }
}

struct GraphStudio: View {
    let launch: GraphLaunch
    @ObservedObject var board: CanvasController
    @ObservedObject var account: CloudAccount
    let finish: (BoardBlock?) -> Void
    @State private var graph = MathGraph()
    @State private var undo = [MathGraph]()
    @State private var redo = [MathGraph]()
    @State private var world: CGRect?
    @State private var rectStart: CGPoint?
    @State private var rectEnd: CGPoint?
    @State private var frameStart: GraphFrameDrag?
    @State private var zoomStart: MathGraph?
    @State private var sliderStart: MathGraph?
    @State private var selected: UUID?
    @State private var editLayer: GraphLayer?
    @State private var tool = GraphTool.edit
    @State private var inkColor = GraphLayer.black
    @State private var choosingInk = false
    @State private var draft: GraphLayer?
    @State private var firstPoint: GraphPoint?
    @State private var contactStart: GraphPoint?
    @State private var handle: (Int, Int)?
    @State private var before: MathGraph?
    @State private var trace: GraphPoint?
    @AppStorage("graphSnapEnabled") private var snap = true
    @State private var snapping: GraphSnap?
    @State private var hit: GraphSnap.Hit?
    @State private var formula = ""
    @State private var input = ""
    @State private var formulaOpen = false
    @State private var axesOpen = false
    @State private var analysisOpen = false
    @State private var aiOpen = false
    @State private var layersOpen = false
    @State private var warning = ""
    @State private var transfer: CGPoint?
    @State private var other: BoardBlock?
    @State private var tick = 0
    @State private var initialized = false
    private var selectedLayer: GraphLayer? { graph.layers.first { $0.id == selected } }
    private var viewport: CGRect { board.visible }
    private var scale: CGFloat { board.canvas.zoomScale }

    var body: some View {
        GeometryReader { area in
            let size = area.size
            let box = displayBox(size)
            ZStack(alignment: .topLeading) {
                Color.black.opacity(0.09).ignoresSafeArea()
                if !box.isEmpty {
                    picture(box)
                }
                GraphInput(
                    bounds: box, target: hit?.target,
                    stroke: { point, phase in
                        stroke(point, phase, box: box, size: size)
                    },
                    zoom: { inside, a, b, factor, phase in
                        zoom(inside, a, b, factor, phase, box: box)
                    }
                ).frame(width: size.width, height: size.height)
                if tool == .sketch, world != nil, !box.isEmpty {
                    GraphSketchPad(viewport: GraphViewport(graph, box.size), color: inkColor,
                                   add: { _ = update($0) }, navigate: { a, b, factor, phase in
                        let start = CGPoint(x: box.minX + a.x, y: box.minY + a.y)
                        let current = CGPoint(x: box.minX + b.x, y: box.minY + b.y)
                        zoom(true, start, current, factor, phase, box: box)
                    })
                    .frame(width: box.width, height: box.height)
                    .offset(x: box.minX, y: box.minY)
                }
                if let target = other, let overlay = target.mathGraph {
                    let frame = target.frame
                    let projected = CGRect(
                        x: (frame.minX - viewport.minX) * scale, y: (frame.minY - viewport.minY) * scale,
                        width: frame.width * scale, height: frame.height * scale)
                    dropPreview(overlay, projected)
                }
                if world != nil {
                    handles(box, size: size)
                    VStack(spacing: 6) {
                        header
                        Spacer(minLength: 0)
                        if !warning.isEmpty {
                            Button {
                                warning = ""
                            } label: {
                                Text(verbatim: warning).font(.footnote).padding(8).deskMaterial()
                            }
                        }
                        if !formula.isEmpty { formulaBar(box, size: size) } else if !graph.parameters.isEmpty { sliders }
                        tools(availableWidth: size.width - 20)
                    }.padding(.top, 16).padding(.bottom, max(24, area.safeAreaInsets.bottom + 4)).padding(.horizontal, 10).frame(maxWidth: .infinity)
                } else {
                    placement(size)
                }
            }
            .coordinateSpace(name: "graph-studio")
            .onAppear {
                start(size)
                board.editingGraphID = launch.target?.id
            }
            .onDisappear {
                board.editingGraphID = nil
                if zoomStart != nil { board.endBoardZoom() }
            }
            .sheet(isPresented: $formulaOpen) {
                GraphFormulaSheet(text: input) {
                    formula = $0
                    input = $0
                    warning = ""
                }
            }
            .sheet(isPresented: $analysisOpen) {
                GraphAnalysisSheet(graph: graph, selected: selected, inkColor: inkColor) { change($0) }
            }
            .sheet(isPresented: $axesOpen) {
                GraphAxesSheet(graph: graph) { change($0) }
            }
            .sheet(isPresented: $aiOpen) {
                GraphTutorSheet(
                    account: account, graph: graph, image: tutorImage(box), captured: launch.captured,
                    inkColor: inkColor, ratio: box.width / max(1, box.height), apply: accept, prompt: launch.prompt)
            }
            .sheet(item: $editLayer) { item in GraphLayerSheet(item: item) { update($0) } }
            .sheet(isPresented: $layersOpen) { layers }
        }
        .buttonStyle(.plain)
        .ignoresSafeArea(.container)
    }

    private func start(_ size: CGSize) {
        guard !initialized else { return }
        initialized = true
        graph = launch.initial ?? launch.target?.mathGraph ?? MathGraph()
        // A search route validates this ID against the target snapshot. Never
        // replace a specific source with the last layer merely because it moved.
        selected = launch.sourceLayer ?? graph.layers.last?.id
        world = launch.target?.frame
        if world == nil && (launch.assistant || launch.initial != nil || !launch.formula.isEmpty) {
            placeDefault(size)
        }
        if !launch.formula.isEmpty {
            input = launch.formula
            if (try? GraphRule(input)) != nil { formula = input } else { formulaOpen = true }
        }
        if launch.assistant { aiOpen = true }
    }
    private func placeDefault(_ size: CGSize) {
        let width = min(620, max(150, size.width - 54), max(160, (size.height - 200) * 1.5))
        world = toWorld(
            CGRect(x: (size.width - width) / 2, y: (size.height - width / 1.5) / 2, width: width, height: width / 1.5))
    }
    private func toWorld(_ box: CGRect) -> CGRect {
        CGRect(
            x: viewport.minX + box.minX / scale, y: viewport.minY + box.minY / scale, width: box.width / scale,
            height: box.height / scale)
    }
    private func displayBox(_ size: CGSize) -> CGRect {
        _ = tick
        guard let world else {
            if let a = rectStart, let b = rectEnd {
                return CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y).standardized
            }
            return .zero
        }
        if let frameStart { return frameStart.displayed(world) }
        let box = CGRect(
            x: (world.minX - viewport.minX) * scale, y: (world.minY - viewport.minY) * scale,
            width: world.width * scale, height: world.height * scale)
        if box.width > size.width * 2 || box.height > size.height * 2 || !box.intersects(CGRect(origin: .zero, size: size))
        {
            let f = min((size.width - 50) / box.width, max(80, size.height - 200) / box.height)
            return CGRect(
                x: (size.width - box.width * f) / 2, y: (size.height - box.height * f) / 2, width: box.width * f,
                height: box.height * f)
        }
        return box
    }
    private func dropPreview(_ base: MathGraph, _ frame: CGRect) -> some View {
        var graph = base
        let item = GraphLayer(kind: .formula, text: formula, color: inkColor, dashed: true)
        graph.layers.append(item)
        graph.reconcile()
        return GraphPicture(graph: graph).frame(width: frame.width, height: frame.height)
            .overlay { Rectangle().stroke(Color.accentColor, lineWidth: 3) }
            .position(x: frame.midX, y: frame.midY).allowsHitTesting(false)
    }

    private func placement(_ size: CGSize) -> some View {
        VStack(spacing: 14) {
            Text("在纸上斜拖，拉出坐标系", tableName: "Canvas").font(.headline)
            HStack(spacing: 20) {
                Button("取消") { finish(nil) }
                Button("默认大小") { placeDefault(size) }
                Button("草图") {
                    placeDefault(size)
                    tool = .sketch
                    graph.grid = false
                }
                Button("供需图") {
                    placeDefault(size)
                    graph = .market
                }
            }.font(.subheadline.weight(.medium)).foregroundStyle(.tint)
        }
        .padding(.horizontal, 20).padding(.vertical, 14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
        .frame(maxWidth: .infinity).padding(.top, 22)
    }
    private func picture(_ box: CGRect) -> some View {
        var preview = draft
        if !formula.isEmpty && (transfer == nil || box.contains(transfer ?? .zero)) {
            preview = GraphLayer(kind: .formula, text: formula, color: inkColor, dashed: true)
        }
        var shown = graph
        if let preview, preview.kind == .formula {
            shown.layers.append(preview)
            shown.reconcile()
            shown.layers.removeLast()
        }
        return GraphPicture(graph: shown, selected: selected, trace: trace, draft: preview)
            .frame(width: box.width, height: box.height)
            .overlay(alignment: .topLeading) {
                if let hit {
                    let p = GraphViewport(graph, box.size).screen(hit.point)
                    Circle().strokeBorder(.white, lineWidth: 4)
                        .overlay { Circle().strokeBorder(Color.accentColor, lineWidth: 2) }
                        .frame(width: 21, height: 21).position(p).allowsHitTesting(false)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).stroke(Color.accentColor, lineWidth: 1.4) }
            .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
            .position(x: box.midX, y: box.midY)
    }
    @ViewBuilder private func handles(_ box: CGRect, size: CGSize) -> some View {
        Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
            .frame(width: 42, height: 42).deskMaterial().position(x: box.minX + 10, y: box.minY + 10)
            .gesture(frameDrag(box, false)).accessibilityLabel(Text("移动图框", tableName: "Canvas"))
        Image(systemName: "arrow.up.left.and.arrow.down.right")
            .frame(width: 42, height: 42).deskMaterial().position(x: box.maxX - 8, y: box.maxY - 8)
            .gesture(frameDrag(box, true)).accessibilityLabel(Text("调整图框大小", tableName: "Canvas"))
    }
    private func frameDrag(_ box: CGRect, _ resize: Bool) -> some Gesture {
        DragGesture(coordinateSpace: .named("graph-studio")).onChanged { g in
            if frameStart == nil, let world {
                frameStart = GraphFrameDrag(frame: world, preview: box, scale: scale)
            }
            guard let frameStart else { return }
            let rect = frameStart.updated(g.translation, resizing: resize)
            if max(rect.width, rect.height) <= 32768 { world = rect }
        }.onEnded { _ in frameStart = nil }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Button("取消") { finish(nil) }.frame(minWidth: 48, minHeight: 44)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    action("arrow.uturn.backward", "撤销") {
                        if let previous = undo.popLast() {
                            redo.append(graph)
                            graph = previous
                            clear()
                        }
                    }.disabled(undo.isEmpty)
                    action("arrow.uturn.forward", "重做") {
                        if let next = redo.popLast() {
                            undo.append(graph)
                            graph = next
                            clear()
                        }
                    }.disabled(redo.isEmpty)
                    action("scope", "回到原点") {
                        graph.center = .init(0, 0)
                        graph.width = 12
                        trace = nil
                    }
                    action("slider.horizontal.3", "坐标与参数") { axesOpen = true }
                    action("function", "作图分析") { analysisOpen = true }
                    action("square.3.layers.3d", "图层") { layersOpen = true }
                    action("square.grid.3x3", "吸附", active: snap) {
                        snap.toggle()
                        snapping = nil
                        hit = nil
                    }.accessibilityValue(snap ? Text("开启", tableName: "Canvas") : Text("关闭"))
                        .accessibilityIdentifier("graph-snap")
                    action("circle.grid.cross", "显示交点", active: graph.intersections) {
                        var next = graph
                        next.intersections.toggle()
                        change(next)
                    }
                    action("triangle", "动态三角形") {
                        if update(GraphTriangle.make(graph, color: inkColor)) { tool = .edit }
                    }
                    action("sparkles", "数学助教") { aiOpen = true }
                }
            }
            Button("完成") { commit() }.fontWeight(.semibold).foregroundStyle(.tint).frame(minWidth: 48, minHeight: 44)
                .accessibilityIdentifier("graph-done")
        }.padding(.horizontal, 10).frame(maxWidth: 540).frame(height: 50).deskMaterial()
    }
    private func action(_ symbol: String, _ label: LocalizedStringKey, active: Bool = false, _ run: @escaping () -> Void)
        -> some View
    {
        Button(action: run) {
            Image(systemName: symbol).frame(width: 44, height: 44).contentShape(Rectangle())
                .background(active ? Color.accentColor.opacity(0.16) : .clear, in: Circle())
                .foregroundStyle(active ? Color.accentColor : .primary)
        }.accessibilityLabel(Text(label))
    }
    private func tools(availableWidth: CGFloat) -> some View {
        VStack(spacing: 6) {
            if let hit {
                HStack(spacing: 7) {
                    Image(systemName: "scope")
                    Text(LocalizedStringKey(hit.target.rawValue))
                    Text(verbatim: hit.point.label).monospacedDigit()
                }.font(.caption.weight(.medium)).foregroundStyle(.tint).padding(9).deskMaterial()
            } else if tool == .sketch, let item = selectedLayer, item.kind == .sketch {
                HStack(spacing: 0) {
                    Button {
                        if let curve = item.smoothed(tolerance: graph.width / 240) {
                            var next = graph
                            if let i = next.layers.firstIndex(where: { $0.id == item.id }) {
                                next.layers[i].hidden = true
                                next.layers.append(curve)
                                if change(next) {
                                    selected = curve.id
                                    tool = .edit
                                }
                            }
                        }
                    } label: {
                        Label("平滑并保留草图", systemImage: "pencil.and.outline")
                            .padding(.horizontal, 10).frame(minHeight: 48).contentShape(Rectangle())
                    }
                    Button { aiOpen = true } label: {
                        Label("AI 整理草图", systemImage: "sparkles")
                            .padding(.horizontal, 10).frame(minHeight: 48).contentShape(Rectangle())
                    }
                }.font(.subheadline).deskMaterial()
            } else if tool == .trace, let trace, let item = selectedLayer, let f = GraphFunction(item, graph) {
                let t = f.rule.axis == .vertical ? trace.y : trace.x
                HStack {
                    Text(verbatim: "≈" + trace.label).font(.caption.monospacedDigit())
                    if let slope = f.derivative(t), let tangent = f.tangent(t, color: inkColor) {
                        Text(
                            verbatim: (f.rule.axis == .vertical ? "dx/dy ≈ " : "dy/dx ≈ ")
                                + graphNumber(slope, precision: 5)
                        ).font(.caption)
                        Button("画切线") {
                            update(tangent)
                            tool = .edit
                        }.foregroundStyle(.tint)
                    } else {
                        Text("斜率未确定", tableName: "Canvas").font(.caption)
                    }
                }.padding(10).deskMaterial()
            } else if firstPoint != nil {
                Text(tool == .parabola ? "再点抛物线上的另一点" : "再点直线上的另一点")
                    .font(.caption).padding(9).deskMaterial()
            } else if tool == .spline && draft != nil {
                Button("结束连线") { finishSpline() }.padding(9).deskMaterial()
            } else if tool == .parabola {
                Text("先定顶点，再点曲线上另一点", tableName: "Canvas").font(.caption).padding(9).deskMaterial()
            } else if tool == .trace {
                Text("沿曲线滑动查看坐标", tableName: "Canvas").font(.caption).padding(9).deskMaterial()
            } else if let layer = selectedLayer {
                Button {
                    editLayer = layer
                } label: {
                    HStack {
                        Circle().fill(Color(uiColor: GraphDrawing.ink(layer.color, dark: false))).frame(width: 9, height: 9)
                        Text(verbatim: summary(layer)).font(.subheadline.monospacedDigit()).lineLimit(1)
                        Image(systemName: "pencil")
                    }.padding(.horizontal, 14).frame(minHeight: 44).contentShape(Rectangle()).deskMaterial()
                }
            }
            toolGrid(availableWidth)
        }
    }

    // Never put a pan recognizer over a Pencil target. Wrap the twelve
    // buttons in compact windows and give the gaps to the nearest button.
    private func toolGrid(_ width: CGFloat) -> some View {
        let count = width >= 632 ? 12 : (width >= 296 ? 6 : 4)
        let columns = Array(repeating: GridItem(.flexible(), spacing: 0), count: count)
        return LazyVGrid(columns: columns, spacing: 0) {
            Button { choosingInk = true } label: {
                VStack(spacing: 3) {
                    Circle().fill(Color(uiColor: GraphDrawing.ink(inkColor, dark: false)))
                        .frame(width: 18, height: 18)
                        .overlay { Circle().strokeBorder(.white.opacity(0.5)) }
                    Text("颜色").font(.caption2)
                }
                .frame(maxWidth: .infinity, minHeight: 54)
                .contentShape(Rectangle())
            }
            .accessibilityIdentifier("graph-ink")
            .accessibilityValue(Text(GraphInkPalette.name(inkColor)))
            .popover(isPresented: $choosingInk) {
                VStack(spacing: 8) {
                    Text("新笔迹颜色", tableName: "Canvas").font(.headline)
                    GraphInkPalette(color: $inkColor) { choosingInk = false }
                }
                .frame(width: 200).padding(12)
                .presentationCompactAdaptation(.popover)
            }
            Button {
                input = formula
                formulaOpen = true
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: "function")
                    Text("公式", tableName: "Canvas").font(.caption2)
                }
                .frame(maxWidth: .infinity, minHeight: 54)
                .contentShape(Rectangle())
            }.accessibilityIdentifier("graph-formula")
            ForEach(GraphTool.allCases) { t in
                Button {
                    if t == .spline && tool == t {
                        finishSpline()
                    } else {
                        clear()
                        tool = t
                    }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: t.symbol)
                        Text(LocalizedStringKey(t.rawValue)).font(.caption2)
                    }
                    .frame(maxWidth: .infinity, minHeight: 54)
                    .background(tool == t ? Color.accentColor.opacity(0.16) : .clear,
                                in: RoundedRectangle(cornerRadius: 14))
                    .foregroundStyle(tool == t ? Color.accentColor : .primary)
                    .contentShape(Rectangle())
                }
                .accessibilityAddTraits(tool == t ? .isSelected : [])
            }
        }
        .lineLimit(1).minimumScaleFactor(0.72)
        .padding(.horizontal, 8).padding(.vertical, 2)
        .frame(maxWidth: min(CGFloat(count) * 58 + 16, width))
        .deskGlass(radius: 27)
    }

    private var sliders: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack {
                ForEach(graph.parameters.keys.sorted(), id: \.self) { name in
                    if let p = graph.parameters[name] {
                        HStack {
                            Button {
                                axesOpen = true
                            } label: {
                                Text(verbatim: "\(name) = \(graphNumber(p.value,precision:6))").monospacedDigit()
                            }
                            Slider(
                                value: Binding(
                                    get: { graph.parameters[name]?.value ?? p.value },
                                    set: { n in
                                        if sliderStart == nil { sliderStart = graph }
                                        graph.parameters[name]?.value = n
                                        trace = nil
                                    }), in: p.min...p.max, step: p.step,
                                onEditingChanged: { editing in
                                    if !editing, let old = sliderStart {
                                        remember(old)
                                        sliderStart = nil
                                    }
                                }
                            ).frame(width: 175).accessibilityLabel(Text(verbatim: name))
                        }.padding(.horizontal, 16).frame(height: 44).deskMaterial()
                    }
                }
            }
        }.frame(maxWidth: 560).frame(height: 46)
    }
    private var layers: some View {
        NavigationStack {
            List {
                ForEach(graph.layers) { item in
                    HStack {
                        Button {
                            var changed = item
                            changed.hidden.toggle()
                            update(changed)
                        } label: {
                            Image(systemName: item.hidden ? "eye.slash" : "eye").frame(width: 38, height: 40)
                        }
                        .accessibilityLabel(Text("显示或隐藏", tableName: "Canvas"))
                        Button {
                            selected = item.id
                            layersOpen = false
                        } label: {
                            Text(verbatim: summary(item)).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Button(role: .destructive) {
                            remove(item.id)
                        } label: {
                            Image(systemName: "trash").frame(width: 40, height: 40)
                        }
                        .accessibilityLabel("删除")
                    }.buttonStyle(.borderless)
                }
            }.navigationTitle("图层").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("完成") { layersOpen = false } }
        }
    }
    private func summary(_ item: GraphLayer) -> String {
        if item.title.isEmpty { return item.kind == .sketch ? String(localized: "草图") : String(localized: "过点曲线") }
        if item.kind == .formula && !item.label.isEmpty { return item.label + "  " + item.text }
        return item.title
    }

    private func formulaBar(_ box: CGRect, size: CGSize) -> some View {
        HStack(spacing: 6) {
            action("xmark", "取消") {
                formula = ""
                transfer = nil
                other = nil
            }
            Button {
                input = formula
                formulaOpen = true
            } label: {
                Text(verbatim: formula).font(.headline.monospaced()).lineLimit(1)
            }
            Image(systemName: "hand.draw").frame(width: 44, height: 44)
                .background(Color.accentColor.opacity(0.12), in: Circle())
                .gesture(
                    DragGesture(coordinateSpace: .named("graph-studio")).onChanged { g in
                        transfer = g.location
                        other = target(g.location, box)
                    }.onEnded { g in
                        if box.contains(g.location) {
                            addFormula()
                        } else if let item = target(g.location, box) {
                            sendFormula(to: item)
                        }
                        transfer = nil
                        other = nil
                    }
                ).accessibilityLabel(Text("拖入坐标系", tableName: "Canvas"))
            Button("加入此图") { addFormula() }.fontWeight(.semibold).foregroundStyle(.tint)
        }.padding(.horizontal, 14).frame(height: 50).deskMaterial()
            .overlay(alignment: .top) {
                if transfer != nil { Text(other?.title ?? formula).font(.caption).padding(8).deskMaterial().offset(y: -40) }
            }
    }
    private func target(_ p: CGPoint, _ box: CGRect) -> BoardBlock? {
        guard !box.contains(p) else { return nil }
        let point = CGPoint(x: viewport.minX + p.x / scale, y: viewport.minY + p.y / scale)
        guard let hit = board.hit(point), hit.id != launch.target?.id, hit.mathGraph != nil else { return nil }
        return hit
    }
    private func addFormula() {
        let item = GraphLayer(kind: .formula, text: formula, color: inkColor)
        guard item.valid else {
            warning = String(localized: "请检查公式。", table: "Canvas")
            return
        }
        if update(item) {
            formula = ""
            input = ""
            tool = .edit
        }
    }
    private func sendFormula(to item: BoardBlock) {
        guard var next = item.mathGraph, board.blocks.contains(item), !account.workspaceLocked else { return }
        next.layers.append(GraphLayer(kind: .formula, text: formula, color: inkColor))
        next.reconcile()
        do {
            let output = try next.block(item)
            let prior = board.instrument
            board.apply(output, centerNew: false)
            board.instrument = prior == .lasso ? .pen : prior
            formula = ""
            if launch.target == nil && graph.layers.isEmpty { finish(nil) }
        } catch { warning = error.localizedDescription }
    }
    private func clear() {
        snapping = nil
        hit = nil
        draft = nil
        firstPoint = nil
        contactStart = nil
        before = nil
        handle = nil
        trace = nil
        warning = ""
    }
    private func remember(_ old: MathGraph) {
        if old == graph { return }
        undo.append(old)
        if undo.count > 40 { undo.removeFirst() }
        redo = []
    }
    @discardableResult private func change(_ proposed: MathGraph) -> Bool {
        var next = proposed
        next.reconcile()
        guard next.valid else {
            warning = String(localized: "请检查公式、区间或控制点。")
            return false
        }
        let old = graph
        graph = next
        remember(old)
        if selectedLayer == nil { selected = graph.layers.last?.id }
        warning = ""
        trace = nil
        return true
    }
    @discardableResult private func update(_ item: GraphLayer) -> Bool {
        var next = graph
        if let i = next.layers.firstIndex(where: { $0.id == item.id }) {
            next.layers[i] = item
        } else {
            next.layers.append(item)
        }
        if change(next) {
            selected = item.id
            return true
        }
        return false
    }
    private func remove(_ id: UUID) {
        var next = graph
        next.layers.removeAll { $0.id == id }
        change(next)
    }
    private func finishSpline() {
        if let draft, draft.kind == .spline && draft.valid { update(draft) }
        clear()
    }
    private func commit() {
        guard let world, board.ready, !account.workspaceLocked else { return }
        if !formula.isEmpty {
            addFormula()
            if !formula.isEmpty { return }
        }
        if tool == .spline { finishSpline() }
        var block = launch.target ?? BoardBlock(kind: .image)
        if let original = launch.target, !board.blocks.contains(original) {
            warning = String(localized: "原图已更改，请重新打开。", table: "Canvas")
            return
        }
        block.frame = world
        do { finish(try graph.block(block)) } catch { warning = error.localizedDescription }
    }
    private func tutorImage(_ box: CGRect) -> UIImage? {
        if graph.layers.isEmpty, let image = launch.sketch { return image }
        guard !graph.layers.isEmpty else { return nil }
        return GraphDrawing(graph: graph, size: graph.outputSize(box)).preview()
    }
    private func accept(_ next: MathGraph, _ preserve: Bool) -> Bool {
        guard change(preserve ? next.preservingDrafts(from: graph) : next) else { return false }
        clear()
        selected = graph.layers.last(where: { !$0.hidden })?.id
        tool = .edit
        return true
    }
    private func zoom(_ inside: Bool, _ a: CGPoint, _ b: CGPoint, _ factor: Double, _ phase: UITouch.Phase, box: CGRect) {
        if phase == .began {
            zoomStart = graph
            if !inside { board.beginBoardZoom(at: a) }
        } else if phase == .moved {
            if inside, var new = zoomStart {
                new.navigate(
                    box.size, anchor: CGPoint(x: a.x - box.minX, y: a.y - box.minY),
                    to: CGPoint(x: b.x - box.minX, y: b.y - box.minY), factor: factor)
                graph = new
            } else {
                board.updateBoardZoom(scale: factor, at: b, touches: 2)
                tick &+= 1
            }
        } else {
            if !inside { board.endBoardZoom() }
            if phase == .cancelled, let zoomStart { graph = zoomStart }
            zoomStart = nil
        }
    }

    private func stroke(_ location: CGPoint, _ phase: UITouch.Phase, box: CGRect, size: CGSize) {
        if world == nil {
            if phase == .began { rectStart = location }
            rectEnd = location
            if phase == .ended || phase == .cancelled {
                if phase == .ended, let start = rectStart {
                    let frame = CGRect(x: start.x, y: start.y, width: location.x - start.x, height: location.y - start.y)
                        .standardized
                    if frame.width >= 100, frame.height >= 80 { world = toWorld(frame) }
                }
                rectStart = nil
                rectEnd = nil
            }
            return
        }
        if phase == .cancelled {
            if let old = before { graph = old }
            hit = nil
            snapping = nil
            before = nil
            handle = nil
            trace = nil
            if tool != .spline { draft = nil }
            return
        }
        let view = GraphViewport(graph, box.size)
        let raw = view.math(
            CGPoint(x: max(0, min(box.width, location.x - box.minX)), y: max(0, min(box.height, location.y - box.minY))))
        let pairTool = tool == .line || tool == .segment || tool == .parabola
        if phase == .began {
            guard box.contains(location) else { return }
            if tool != .trace { trace = nil }
            warning = ""
            before = graph
            contactStart = raw
            handle = nil
            if tool == .edit {
                for i in graph.layers.indices.reversed() where graph.layers[i].kind != .sketch && !graph.layers[i].hidden {
                    if let j = graph.layers[i].points.firstIndex(where: { $0.distance(raw) * view.scale < 17 }) {
                        handle = (i, j)
                        selected = graph.layers[i].id
                        break
                    }
                }
            }
            let eligible = pairTool || tool == .point || tool == .note || tool == .spline || handle != nil
            snapping = snap && eligible ? GraphSnap(graph, view: view, excluding: handle.map { graph.layers[$0.0].id }) : nil
        }
        guard before != nil else { return }
        var anchor = firstPoint ?? (pairTool ? draft?.points.first : nil)
        var kind: GraphLayer.Kind? = pairTool ? (tool == .line ? .line : tool == .segment ? .segment : .parabola) : nil
        if let (i, j) = handle {
            let layer = graph.layers[i]
            kind = layer.kind
            if layer.points.count == 2 { anchor = layer.points[1 - j] }
        }
        hit = snap ? snapping?.hit(raw, from: anchor, kind: kind) : nil
        let p = hit?.point ?? raw
        if phase == .began, pairTool, let kind {
            draft = GraphLayer(kind: kind, points: [firstPoint ?? p, p], color: inkColor)
        }
        defer {
            if phase == .ended {
                hit = nil
                snapping = nil
                before = nil
                handle = nil
            }
        }
        if tool == .point { trace = phase == .ended ? nil : p }
        if tool == .trace {
            read(p, view)
            return
        }
        if tool == .edit, let (i, j) = handle, let snapshot = before {
            if phase != .began && (phase == .moved || graph.layers != snapshot.layers) { graph.layers[i].points[j] = p }
            if phase == .ended {
                if graph.valid {
                    remember(snapshot)
                } else {
                    graph = snapshot
                    warning = String(localized: "请检查控制点。", table: "Canvas")
                }
            }
            return
        }
        if pairTool, var work = draft {
            work.points[1] = p
            draft = work
            trace = p
            if phase == .ended {
                let tap = (contactStart ?? raw).distance(raw) * view.scale < 5
                if firstPoint == nil && (tap || work.points[0].distance(p) * view.scale < 4) {
                    firstPoint = work.points[0]
                    trace = firstPoint
                } else if update(work) {
                    firstPoint = nil
                    trace = nil
                }
                draft = nil
            }
            return
        }
        guard phase == .ended else { return }
        switch tool {
        case .point: update(GraphLayer(kind: .point, points: [p], color: inkColor))
        case .note: editLayer = GraphLayer(kind: .note, points: [p], color: inkColor)
        case .spline:
            var work = draft ?? GraphLayer(kind: .spline, color: inkColor)
            if work.points.count < 128 { work.points.append(p) }
            draft = work
            trace = p
        case .erase, .edit:
            if let found = nearest(raw, view: view) {
                if tool == .erase { remove(found.id) } else { selected = found.id }
            }
        default: break
        }
    }
    private func nearest(_ p: GraphPoint, view: GraphViewport) -> GraphLayer? {
        graph.layers.reversed().first { layer in
            guard !layer.hidden else { return false }
            if let f = GraphFunction(layer, graph) { return f.hitsContour(p, in: view) }
            if layer.kind == .sketch || layer.kind == .spline {
                var points = layer.points.map(view.screen)
                if layer.triangle == true, let first = points.first { points.append(first) }
                let line = GraphDrawing(graph: graph, size: view.size)
                    .path(points, spline: layer.kind == .spline && layer.triangle != true)
                let target = line.copy(strokingWithWidth: 36, lineCap: .round, lineJoin: .round, miterLimit: 10)
                return target.contains(view.screen(p))
            }
            return layer.points.contains { $0.distance(p) * view.scale < 18 }
        }
    }
    private func read(_ p: GraphPoint, _ view: GraphViewport) {
        guard let layer = selectedLayer ?? nearest(p, view: view), let f = GraphFunction(layer, graph),
            f.rule.axis != .implicit
        else {
            warning = String(localized: "请先选择函数图层。", table: "Canvas")
            return
        }
        let t = f.rule.axis == .vertical ? p.y : p.x
        selected = layer.id
        let point = f.at(t)
        trace = point.valid ? point : nil
    }
}

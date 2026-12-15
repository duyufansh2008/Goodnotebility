import PencilKit
import SwiftUI

// A gesture belongs to the surface on which it began, even if the fingers
// leave its bounds. Apple Pencil wins over additional palm contacts.
private struct GraphInput: UIViewRepresentable {
    var bounds: CGRect
    var stroke: (CGPoint, UITouch.Phase) -> Void
    var zoom: (Bool, CGPoint, CGPoint, Double, UITouch.Phase) -> Void
    func makeUIView(context: Context) -> Surface { Surface(self) }
    func updateUIView(_ view: Surface, context: Context) { view.owner = self }
    final class Surface: UIView {
        var owner: GraphInput
        var touches = [UITouch]()
        var start = CGPoint.zero
        var distance = 1.0
        var inside = false
        var pinch = false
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
    @State private var frameStart: CGRect?
    @State private var zoomStart: MathGraph?
    @State private var sliderStart: MathGraph?
    @State private var selected: UUID?
    @State private var editLayer: GraphLayer?
    @State private var tool = GraphTool.edit
    @State private var draft: GraphLayer?
    @State private var firstPoint: GraphPoint?
    @State private var handle: (Int, Int)?
    @State private var before: MathGraph?
    @State private var trace: GraphPoint?
    @State private var snap = true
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
                    bounds: box,
                    stroke: { point, phase in
                        stroke(point, phase, box: box, size: size)
                    },
                    zoom: { inside, a, b, factor, phase in
                        zoom(inside, a, b, factor, phase, box: box)
                    }
                ).frame(width: size.width, height: size.height)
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
                        tools
                    }.padding(.vertical, 16).padding(.horizontal, 10).frame(maxWidth: .infinity)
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
                GraphAnalysisSheet(graph: graph, selected: selected) { change($0) }
            }
            .sheet(isPresented: $axesOpen) {
                GraphAxesSheet(graph: graph) { change($0) }
            }
            .sheet(isPresented: $aiOpen) {
                GraphTutorSheet(
                    account: account, graph: graph, image: tutorImage(box), apply: accept, prompt: launch.prompt)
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
        selected = graph.layers.last?.id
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
        let item = GraphLayer(kind: .formula, text: formula, color: graph.layers.count % 7, dashed: true)
        graph.layers.append(item)
        graph.reconcile()
        return GraphPicture(graph: graph).frame(width: frame.width, height: frame.height)
            .overlay { Rectangle().stroke(Color.accentColor, lineWidth: 3) }
            .position(x: frame.midX, y: frame.midY).allowsHitTesting(false)
    }

    private func placement(_ size: CGSize) -> some View {
        VStack(spacing: 14) {
            Text("在纸上斜拖，拉出坐标系").font(.headline)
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
            preview = GraphLayer(kind: .formula, text: formula, color: graph.layers.count % 7, dashed: true)
        }
        var shown = graph
        if let preview, preview.kind == .formula {
            shown.layers.append(preview)
            shown.reconcile()
            shown.layers.removeLast()
        }
        return GraphPicture(graph: shown, selected: selected, trace: trace, draft: preview)
            .frame(width: box.width, height: box.height)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).stroke(Color.accentColor, lineWidth: 1.4) }
            .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
            .position(x: box.midX, y: box.midY)
    }
    @ViewBuilder private func handles(_ box: CGRect, size: CGSize) -> some View {
        Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
            .frame(width: 42, height: 42).deskMaterial().position(x: box.minX + 10, y: box.minY + 10)
            .gesture(frameDrag(box, false)).accessibilityLabel("移动图框")
        Image(systemName: "arrow.up.left.and.arrow.down.right")
            .frame(width: 42, height: 42).deskMaterial().position(x: box.maxX - 8, y: box.maxY - 8)
            .gesture(frameDrag(box, true)).accessibilityLabel("调整图框大小")
    }
    private func frameDrag(_ box: CGRect, _ resize: Bool) -> some Gesture {
        DragGesture(coordinateSpace: .named("graph-studio")).onChanged { g in
            if frameStart == nil { frameStart = box }
            guard var next = frameStart else { return }
            if resize {
                let factor = max(
                    130 / max(1, next.width), max(96 / max(1, next.height), 1 + g.translation.width / next.width))
                next.size = CGSize(width: next.width * factor, height: next.height * factor)
            } else {
                next = next.offsetBy(dx: g.translation.width, dy: g.translation.height)
            }
            let rect = toWorld(next)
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
                    action("square.grid.3x3", "吸附", active: snap) { snap.toggle() }
                    action("circle.grid.cross", "显示交点", active: graph.intersections) {
                        var next = graph
                        next.intersections.toggle()
                        change(next)
                    }
                    action("triangle", "动态三角形") {
                        if update(GraphTriangle.make(graph)) { tool = .edit }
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
            Image(systemName: symbol).frame(width: 43, height: 43)
                .background(active ? Color.accentColor.opacity(0.16) : .clear, in: Circle())
                .foregroundStyle(active ? Color.accentColor : .primary)
        }.accessibilityLabel(Text(label))
    }
    private var tools: some View {
        VStack(spacing: 6) {
            if tool == .sketch, let item = selectedLayer, item.kind == .sketch {
                HStack(spacing: 16) {
                    Button("平滑并保留草图", systemImage: "pencil.and.outline") {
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
                    }
                    Button("AI 整理草图", systemImage: "sparkles") { aiOpen = true }
                }.font(.subheadline).padding(11).deskMaterial()
            } else if tool == .trace, let trace, let item = selectedLayer, let f = GraphFunction(item, graph) {
                let t = f.rule.axis == .vertical ? trace.y : trace.x
                HStack {
                    Text(verbatim: "≈" + trace.label).font(.caption.monospacedDigit())
                    if let slope = f.derivative(t), let tangent = f.tangent(t) {
                        Text(
                            verbatim: (f.rule.axis == .vertical ? "dx/dy ≈ " : "dy/dx ≈ ")
                                + graphNumber(slope, precision: 5)
                        ).font(.caption)
                        Button("画切线") {
                            update(tangent)
                            tool = .edit
                        }.foregroundStyle(.tint)
                    } else {
                        Text("斜率未确定").font(.caption)
                    }
                }.padding(10).deskMaterial()
            } else if firstPoint != nil || (tool == .spline && draft != nil) {
                Button("结束连线") { finishSpline() }.padding(9).deskMaterial()
            } else if tool == .parabola {
                Text("先定顶点，再点曲线上另一点").font(.caption).padding(9).deskMaterial()
            } else if tool == .trace {
                Text("沿曲线滑动查看坐标").font(.caption).padding(9).deskMaterial()
            } else if let layer = selectedLayer {
                Button {
                    editLayer = layer
                } label: {
                    HStack {
                        Circle().fill(Color(uiColor: GraphDrawing.ink(layer.color, dark: false))).frame(width: 9, height: 9)
                        Text(verbatim: summary(layer)).font(.subheadline.monospacedDigit()).lineLimit(1)
                        Image(systemName: "pencil")
                    }.padding(.horizontal, 14).frame(height: 35).deskMaterial()
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    Button {
                        input = formula
                        formulaOpen = true
                    } label: {
                        Label("公式", systemImage: "function").fontWeight(.semibold).frame(height: 44).padding(.horizontal, 8)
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
                            }.frame(minWidth: 49, minHeight: 49)
                                .background(
                                    tool == t ? Color.accentColor.opacity(0.16) : .clear,
                                    in: RoundedRectangle(cornerRadius: 12))
                        }
                    }
                }.padding(.horizontal, 10)
            }.frame(maxWidth: 680).frame(height: 56).deskMaterial()
        }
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
                        .accessibilityLabel("显示或隐藏")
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
                ).accessibilityLabel("拖入坐标系")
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
        let item = GraphLayer(kind: .formula, text: formula, color: graph.layers.count % 7)
        guard item.valid else {
            warning = String(localized: "请检查公式。")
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
        next.layers.append(GraphLayer(kind: .formula, text: formula, color: next.layers.count % 7))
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
        draft = nil
        firstPoint = nil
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
            warning = String(localized: "原图已更改，请重新打开。")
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
    private func accept(_ next: MathGraph, _ preserve: Bool) {
        var result = next
        if preserve {
            for var item in graph.layers where item.kind == .sketch || item.hidden {
                item.hidden = true
                result.layers.append(item)
            }
        }
        if change(result) {
            clear()
            tool = .edit
        }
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
            before = nil
            handle = nil
            trace = nil
            if tool != .spline { draft = nil }
            return
        }
        let view = GraphViewport(graph, box.size)
        let raw = view.math(
            CGPoint(x: max(0, min(box.width, location.x - box.minX)), y: max(0, min(box.height, location.y - box.minY))))
        let p = snap && tool != .sketch && tool != .trace ? view.snapped(raw, graph: graph) : raw
        let color = graph.layers.count % 7
        if phase == .began {
            guard box.contains(location) else { return }
            if tool != .trace { trace = nil }
            warning = ""
            before = graph
            handle = nil
            if tool == .sketch { draft = GraphLayer(kind: .sketch, points: [raw], color: color) }
            if [.line, .segment, .parabola].contains(tool) {
                let kind: GraphLayer.Kind = tool == .line ? .line : tool == .segment ? .segment : .parabola
                draft = GraphLayer(kind: kind, points: [firstPoint ?? p, p], color: color)
            }
            if tool == .edit {
                for i in graph.layers.indices.reversed() where graph.layers[i].kind != .sketch && !graph.layers[i].hidden {
                    if let j = graph.layers[i].points.firstIndex(where: { $0.distance(raw) * view.scale < 17 }) {
                        handle = (i, j)
                        selected = graph.layers[i].id
                        break
                    }
                }
            }
        }
        guard before != nil else { return }
        defer {
            if phase == .ended {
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
                    warning = String(localized: "请检查控制点。")
                }
            }
            return
        }
        if tool == .sketch, var work = draft {
            if let last = work.points.last, last.distance(raw) * view.scale >= 1.3, work.points.count < 2048 {
                work.points.append(raw)
                draft = work
            }
            if phase == .ended {
                if work.valid { update(work) }
                draft = nil
            }
            return
        }
        if [.line, .segment, .parabola].contains(tool), var work = draft {
            work.points[1] = p
            draft = work
            trace = p
            if phase == .ended {
                if work.points[0].distance(p) * view.scale < 4 && firstPoint == nil {
                    firstPoint = work.points[0]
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
        case .point: update(GraphLayer(kind: .point, points: [p], color: color))
        case .note: editLayer = GraphLayer(kind: .note, points: [p], color: color)
        case .spline:
            var work = draft ?? GraphLayer(kind: .spline, color: color)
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
            if let f = GraphFunction(layer, graph) {
                if layer.kind == .line || layer.kind == .segment {
                    guard let ends = f.paths(view).first else { return false }
                    return p.distance(toSegmentFrom: ends[0], to: ends[1]) * view.scale < 18
                }
                if f.rule.axis == .implicit {
                    let delta = 14 / view.scale
                    let values = [(-delta, 0.0), (delta, 0.0), (0.0, delta), (0.0, -delta)].map {
                        f.rule.tree.value(p.x + $0.0, p.y + $0.1, f.values, f.degrees)
                    }
                    return (values.min() ?? 1) <= 0 && (values.max() ?? -1) >= 0
                }
                return f.at(f.rule.axis == .vertical ? p.y : p.x).distance(p) * view.scale < 18
            }
            if layer.kind == .sketch || layer.kind == .spline {
                return zip(layer.points, layer.points.dropFirst()).contains {
                    p.distance(toSegmentFrom: $0.0, to: $0.1) * view.scale < 18
                }
            }
            return layer.points.contains { $0.distance(p) * view.scale < 18 }
        }
    }
    private func read(_ p: GraphPoint, _ view: GraphViewport) {
        guard let layer = selectedLayer ?? nearest(p, view: view), let f = GraphFunction(layer, graph),
            f.rule.axis != .implicit
        else {
            warning = String(localized: "请先选择函数图层。")
            return
        }
        let t = f.rule.axis == .vertical ? p.y : p.x
        selected = layer.id
        let point = f.at(t)
        trace = point.valid ? point : nil
    }
}

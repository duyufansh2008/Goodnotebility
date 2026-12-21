import PencilKit
import SwiftUI

enum GraphTool: String, CaseIterable, Identifiable {
    case edit = "调整"
    case point = "描点"
    case line = "直线"
    case segment = "线段"
    case parabola = "抛物线"
    case spline = "过点曲线"
    case sketch = "草图"
    case note = "标注"
    case trace = "读点"
    case erase = "擦除"
    var id: Self { self }
    var symbol: String {
        switch self {
        case .edit: return "cursorarrow.motionlines"
        case .point: return "smallcircle.filled.circle"
        case .line: return "arrow.up.right"
        case .segment: return "line.diagonal"
        case .parabola: return "point.bottomleft.forward.to.point.topright.scurvepath"
        case .spline: return "point.3.connected.trianglepath.dotted"
        case .sketch: return "pencil.tip"
        case .note: return "textformat"
        case .trace: return "scope"
        case .erase: return "eraser"
        }
    }
}

struct GraphFormulaPad: UIViewRepresentable {
    let canvas: PKCanvasView
    let erasing: Bool
    let edited: () -> Void

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        var edited: () -> Void
        init(_ edited: @escaping () -> Void) { self.edited = edited }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            canvasView.accessibilityValue = String(canvasView.drawing.strokes.count)
            edited()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(edited) }

    static func selectTool(on canvas: PKCanvasView, erasing: Bool) {
        if erasing {
            if !(canvas.tool is PKEraserTool) { canvas.tool = PKEraserTool(.bitmap, width: 16) }
        } else if !(canvas.tool is PKInkingTool) || (canvas.tool as? PKInkingTool)?.width != 3.5 {
            canvas.tool = PKInkingTool(.pen, color: .black, width: 3.5)
        }
    }

    func makeUIView(context: Context) -> PKCanvasView {
        canvas.drawingPolicy = .anyInput
        canvas.overrideUserInterfaceStyle = .light
        canvas.backgroundColor = .white
        canvas.tool = PKInkingTool(.pen, color: .black, width: 3.5)
        canvas.isScrollEnabled = false
        canvas.delegate = context.coordinator
        canvas.isAccessibilityElement = true
        canvas.accessibilityIdentifier = "formula-ink"
        canvas.accessibilityLabel = String(localized: "手写公式")
        canvas.accessibilityValue = String(canvas.drawing.strokes.count)
        return canvas
    }
    func updateUIView(_ uiView: PKCanvasView, context: Context) {
        context.coordinator.edited = edited
        Self.selectTool(on: uiView, erasing: erasing)
    }
}

struct GraphFormulaSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State var text: String
    let accept: (String) -> Void
    @State private var pad = PKCanvasView()
    @State private var erasing = false
    @State private var recognized = false
    @State private var notice = ""
    @State private var busy = false
    @State private var candidates = [String]()
    @State private var task: Task<Void, Never>?
    var body: some View {
        NavigationStack {
            Form {
                Section("手写公式") {
                    Picker("手写工具", selection: $erasing) {
                        Text("书写").tag(false)
                        Text("橡皮").tag(true)
                    }.pickerStyle(.segmented).disabled(busy).accessibilityIdentifier("formula-tools")
                    GraphFormulaPad(canvas: pad, erasing: erasing) {
                        if recognized {
                            recognized = false
                            candidates = []
                            notice = String(localized: "手写内容已修改，请重新识别或直接编辑下方公式。", table: "Canvas")
                        }
                    }
                    .frame(height: 138).clipShape(RoundedRectangle(cornerRadius: 10))
                    .allowsHitTesting(!busy)
                    HStack {
                        Button("本机识别") { recognize() }.disabled(busy)
                        if busy { ProgressView() }
                        Spacer()
                        Button("清空") {
                            recognized = false
                            erasing = false
                            pad.drawing = PKDrawing()
                            candidates = []
                            notice = ""
                        }.disabled(busy)
                    }.buttonStyle(.borderless)
                    if !notice.isEmpty { Text(verbatim: notice).font(.footnote).foregroundStyle(.secondary) }
                    ForEach(candidates, id: \.self) { option in Button(option) { text = option } }
                }
                Section {
                    TextField("y=x²+k", text: $text, axis: .vertical).font(.title3.monospaced())
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                    ScrollView(.horizontal) {
                        HStack {
                            ForEach(
                                ["x", "²", "^", "√(", "(", ")", "/", "−", "π", "sin(", "cos(", "tan(", "≤", "≥", "|", "k"],
                                id: \.self
                            ) { key in
                                Button(key) { text += key }.buttonStyle(.bordered)
                            }
                        }
                    }
                    if !text.isEmpty && text.utf8.count <= 240 {
                        TutorRichText(source: "$$" + InkMath.latex(text) + "$$", size: 21).frame(minHeight: 38)
                    }
                    Menu("常用公式") {
                        ForEach(
                            [
                                "y=ax²+bx+c", "y=sin(x)", "y=log(x)", "y=exp(x)", "y=1/x", "y≥2x−1",
                                "x²+y²=9", "x²/9+y²/4=1", "x²/9−y²/4=1", "P=8−Q", "P=2+Q",
                            ], id: \.self
                        ) { example in
                            Button(example) { text = example }
                        }
                    }
                } footer: {
                    Text("请核对负号、分数与上下标。支持参数 a、b、c、k、m、n、h。可在图层中设置分段区间。", tableName: "Canvas")
                }
            }
            .navigationTitle(Text("公式作图", tableName: "Canvas")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("预览") {
                        do {
                            _ = try GraphRule(text)
                            accept(text)
                            dismiss()
                        } catch { notice = error.localizedDescription }
                    }.disabled(text.isEmpty || busy)
                }
            }
            .onDisappear { task?.cancel() }
        }
    }

    private func recognize() {
        let ink = pad.drawing
        let originalText = text
        guard !ink.strokes.isEmpty, !ink.bounds.isEmpty else {
            notice = String(localized: "请重新书写或手动输入。")
            return
        }
        busy = true
        task = Task { @MainActor in
            defer { busy = false }
            do {
                let result = try await InkMath.recognize(ink)
                try Task.checkCancellation()
                guard !result.isEmpty else { throw GraphError("请重新书写或手动输入。") }
                guard ink == pad.drawing else { return }
                guard text == originalText else {
                    candidates = [result]
                    recognized = true
                    return
                }
                text = result
                recognized = true
                candidates = [
                    result.replacingOccurrences(of: #"x2(?![0-9.])"#, with: "x²", options: .regularExpression),
                    result.replacingOccurrences(of: "×", with: "x").replacingOccurrences(of: "\\times", with: "x"),
                ].filter { $0 != result }
                notice = String(localized: "请核对公式，识别有误时可以直接修改。", table: "Canvas")
            } catch { notice = error.localizedDescription }
        }
    }
}

struct GraphInkPalette: View {
    @Binding var color: Int
    var didChoose: () -> Void = {}

    private static let names: [LocalizedStringKey] = ["蓝色", "橙色", "青绿色", "玫红色", "紫色", "金色", "黑色"]
    static func name(_ index: Int) -> LocalizedStringKey {
        names.indices.contains(index) ? names[index] : names[GraphLayer.black]
    }

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 0)], spacing: 0) {
            ForEach([GraphLayer.black, 0, 1, 2, 3, 4, 5], id: \.self) { n in
                Button {
                    color = n
                    didChoose()
                } label: {
                    Circle().fill(Color(uiColor: GraphDrawing.ink(n, dark: false)))
                        .frame(width: 29, height: 29)
                        .overlay { Circle().strokeBorder(.white.opacity(0.35)) }
                        .overlay {
                            if color == n { Image(systemName: "checkmark").fontWeight(.bold).foregroundStyle(.white) }
                        }
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(Text(Self.name(n)))
                .accessibilityAddTraits(color == n ? .isSelected : [])
                .accessibilityIdentifier("graph-ink-\(n)")
            }
        }
    }
}

struct GraphLayerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State var item: GraphLayer
    let save: (GraphLayer) -> Void
    @State private var error = ""
    @State private var left = ""
    @State private var right = ""
    @State private var xs = [String]()
    @State private var ys = [String]()
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("名称或标注", text: $item.label)
                    if item.kind == .formula {
                        TextField("y=x²", text: $item.text, axis: .vertical).font(.body.monospaced())
                            .autocorrectionDisabled().textInputAutocapitalization(.never)
                    }
                    if item.kind == .line || item.kind == .segment {
                        Toggle(
                            "仅显示线段",
                            isOn: Binding(get: { item.kind == .segment }, set: { item.kind = $0 ? .segment : .line }))
                    }
                    if !item.equation.isEmpty {
                        Toggle("图上显示公式", isOn: Binding(
                            get: { item.showEquation == true }, set: { item.showEquation = $0 }))
                    }
                    if item.kind == .spline, item.triangle != true {
                        Toggle("显示采样点", isOn: Binding(
                            get: { item.showSamples == true }, set: { item.showSamples = $0 }))
                    }
                    Toggle("虚线", isOn: $item.dashed)
                    GraphInkPalette(color: $item.color)
                }
                if item.kind == .formula {
                    Section("定义域") {
                        HStack {
                            TextField("下界", text: $left)
                            Text("…")
                            TextField("上界", text: $right)
                        }
                        Toggle("左端点不取", isOn: $item.openLeft)
                        Toggle("右端点不取", isOn: $item.openRight)
                    }
                }
                if !xs.isEmpty && xs.count == ys.count {
                    Section("精确坐标") {
                        ForEach(xs.indices, id: \.self) { i in
                            HStack {
                                Text(String(i + 1)).foregroundStyle(.secondary)
                                TextField("x", text: $xs[i]).accessibilityLabel("x")
                                TextField("y", text: $ys[i]).accessibilityLabel("y")
                            }.textFieldStyle(.roundedBorder)
                        }
                    }
                }
                if !error.isEmpty { Text(verbatim: error).foregroundStyle(.red) }
            }
            .navigationTitle(Text("编辑图层", tableName: "Canvas")).navigationBarTitleDisplayMode(.inline)
            .onAppear {
                if let n = item.lower { left = graphNumber(n, precision: 17) }
                if let n = item.upper { right = graphNumber(n, precision: 17) }
                if item.kind != .sketch {
                    xs = item.points.map { $0.xInput ?? graphNumber($0.x, precision: 17) }
                    ys = item.points.map { $0.yInput ?? graphNumber($0.y, precision: 17) }
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("完成") { submit() } }
            }
        }
    }
    private func submit() {
        var copy = item
        copy.lower = GraphParser.scalar(left)
        copy.upper = GraphParser.scalar(right)
        guard (left.isEmpty || copy.lower != nil) && (right.isEmpty || copy.upper != nil) else {
            error = String(localized: "请检查区间。", table: "Canvas")
            return
        }
        for i in xs.indices {
            guard let x = GraphParser.scalar(xs[i]), let y = GraphParser.scalar(ys[i]) else {
                error = String(localized: "请输入数字或分数。", table: "Canvas")
                return
            }
            var p = GraphPoint(x, y)
            p.xInput = xs[i].contains("/") ? xs[i] : nil
            p.yInput = ys[i].contains("/") ? ys[i] : nil
            copy.points[i] = p
        }
        guard copy.valid else {
            error = String(localized: "请检查公式、区间或控制点。")
            return
        }
        save(copy)
        dismiss()
    }
}

struct GraphAxesSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State var graph: MathGraph
    let apply: (MathGraph) -> Void
    @State private var xTick = ""
    @State private var yTick = ""
    @State private var warning = ""
    var body: some View {
        NavigationStack {
            Form {
                Section("坐标轴与刻度") {
                    HStack {
                        TextField("x", text: $graph.xLabel)
                        TextField("自动刻度", text: $xTick)
                    }
                    HStack {
                        TextField("y", text: $graph.yLabel)
                        TextField("自动刻度", text: $yTick)
                    }
                    LabeledContent("中心 x") { TextField("0", value: $graph.center.x, format: .number) }
                    LabeledContent("中心 y") { TextField("0", value: $graph.center.y, format: .number) }
                    LabeledContent("横轴跨度") { TextField("12", value: $graph.width, format: .number) }
                    Toggle("网格", isOn: $graph.grid)
                    Toggle("π 刻度", isOn: $graph.piTicks)
                    Toggle("角度制", isOn: $graph.degrees)
                    Toggle("交点辅助线", isOn: $graph.guides)
                }
                ForEach(graph.parameters.keys.sorted(), id: \.self) { name in
                    if let binding = Binding($graph.parameters[name]) {
                        Section(name) {
                            LabeledContent("当前值") { TextField("1", value: binding.value, format: .number) }
                            LabeledContent("最小值") { TextField("−10", value: binding.min, format: .number) }
                            LabeledContent("最大值") { TextField("10", value: binding.max, format: .number) }
                            LabeledContent("步长") { TextField("0.1", value: binding.step, format: .number) }
                        }
                    }
                }
                if !warning.isEmpty { Text(verbatim: warning).foregroundStyle(.red) }
            }
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .navigationTitle("坐标与参数").navigationBarTitleDisplayMode(.inline)
            .onAppear {
                if let n = graph.tickX { xTick = graphNumber(n) }
                if let n = graph.tickY { yTick = graphNumber(n) }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        graph.tickX = GraphParser.scalar(xTick)
                        graph.tickY = GraphParser.scalar(yTick)
                        guard xTick.isEmpty || graph.tickX != nil, yTick.isEmpty || graph.tickY != nil, graph.valid else {
                            warning = String(localized: "请检查范围、刻度和参数。", table: "Canvas")
                            return
                        }
                        apply(graph)
                        dismiss()
                    }
                }
            }
        }
    }
}

struct GraphAnalysisSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State var graph: MathGraph
    let selected: UUID?
    let inkColor: Int
    let save: (MathGraph) -> Bool
    @State private var first: UUID?
    @State private var second: UUID?
    @State private var lower = "0"
    @State private var upper = "1"
    @State private var invalid = false
    private var layers: [GraphLayer] { graph.candidates }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    GraphPicture(graph: graph).aspectRatio(1.5,contentMode:.fit)
                    if invalid { Text("请检查公式、区间或控制点。").foregroundStyle(.red) }
                }
                if graph.xLabel.lowercased() == "q" && graph.yLabel.lowercased() == "p" {
                    market
                }
                if !layers.isEmpty {
                    Section("函数与交点") {
                        choose("主函数", $first)
                        if layers.count > 1 {
                            choose("对照函数", $second)
                            Button("只求这两条的交点") {
                                if let first, let second, first != second {
                                    graph.crossingPair = [first,second]
                                    graph.intersections = true
                                }
                            }.disabled(first == nil || second == nil || first == second)
                            Button("恢复自动求交") { graph.crossingPair = nil; graph.intersections = true }
                            Text("自动求交最多取前 8 条、显示 24 点。可在分析中指定两条。", tableName: "Canvas")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                if let item = layers.first(where: { $0.id == first }), let f = GraphFunction(item,graph),
                   f.rule.axis == .horizontal, let poly = StudyPolynomial(f.rule.tree,f.values,f.degrees) {
                    calculus(f,poly)
                } else {
                    Text("选择关于 x 的三次或以下多项式，查看导数、极值和定积分。", tableName: "Canvas")
                }
            }
            .navigationTitle("作图分析").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("应用") { if save(graph) { dismiss() } else { invalid = true } }
                }
            }
            .onAppear {
                first = graph.crossingPair?.first ?? layers.first(where: { $0.id == selected })?.id ?? layers.first?.id
                second = graph.crossingPair?.last ?? layers.first(where: { $0.id != first })?.id
            }
        }
    }
    private func choose(_ label: LocalizedStringKey, _ id: Binding<UUID?>) -> some View {
        Picker(label,selection:id) {
            Text("请选择").tag(nil as UUID?)
            ForEach(layers) { l in Text(verbatim:l.title + "   " + l.equation).tag(Optional(l.id)) }
        }
    }
    private var market: some View {
        Section("供需与单位税") {
            Toggle("显示剩余与税收",isOn:Binding(get:{ graph.unitTax != nil },set:{ graph.unitTax = $0 ? 0 : nil }))
            if let tax = graph.unitTax {
                let value = Binding<Double>(get:{ graph.unitTax ?? 0 },set:{ graph.unitTax = $0 })
                LabeledContent("单位税") { TextField("0",value:value,format:.number).multilineTextAlignment(.trailing) }
                Slider(value: value,in:0...max(6,min(1e8,tax)),step:0.1).accessibilityLabel("单位税")
                if let m = GraphMarket(graph,tax:tax) {
                    Group {
                        LabeledContent("成交量",value:graphNumber(m.quantity))
                        LabeledContent("买价 / 卖价",value:graphNumber(m.buyer)+" / "+graphNumber(m.seller))
                        LabeledContent("消费者剩余",value:graphNumber(m.consumer))
                        LabeledContent("生产者剩余",value:graphNumber(m.producer))
                        LabeledContent("税收",value:graphNumber(m.revenue))
                        LabeledContent("无谓损失",value:graphNumber(m.loss))
                    }.monospacedDigit()
                } else { Text("请检查线性供需关系、交易区间和税额。当前没有有效的正交易量。", tableName: "Canvas") }
            }
        }
    }
    private func calculus(_ f: GraphFunction,_ poly: StudyPolynomial) -> some View {
        Section("多项式分析") {
            Text(verbatim:"f′(x) = " + poly.derivative).font(.body.monospaced())
            Button("加入当前参数下的导函数") {
                guard let layer = f.derivativeLayer(poly, color: inkColor) else { return }
                graph.layers.append(layer)
                graph.reconcile()
            }.disabled(graph.layers.count >= 64 || graph.layers.filter { $0.kind == .formula }.count >= 16)
            let extrema = poly.extrema.filter { f.layer.includes($0.x.nextDown) && f.layer.includes($0.x.nextUp) }
            if extrema.isEmpty { Text("区间内没有严格极值点", tableName: "Canvas") }
            ForEach(extrema.indices, id:\.self) { i in
                let extremum = extrema[i]
                LabeledContent(extremum.minimum ? String(localized: "极小值点", table: "Canvas") : String(localized: "极大值点", table: "Canvas")) {
                    Text(verbatim:f.at(extremum.x).label)
                }
            }
            LabeledContent("积分下限") { TextField("0",text:$lower) }
            LabeledContent("积分上限") { TextField("1",text:$upper) }
            if let a = GraphParser.scalar(lower), let b = GraphParser.scalar(upper),
                f.layer.includes(a), f.layer.includes(b), let value = poly.integral(a,b) {
                Text(verbatim:"∫ f(x) dx " + value).font(.headline.monospacedDigit())
            } else { Text("积分区间须在定义域内。", tableName: "Canvas") }
        }
    }
}

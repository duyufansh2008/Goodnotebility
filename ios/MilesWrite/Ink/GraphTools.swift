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
    func makeUIView(context: Context) -> PKCanvasView {
        canvas.drawingPolicy = .anyInput
        canvas.overrideUserInterfaceStyle = .light
        canvas.backgroundColor = .white
        canvas.tool = PKInkingTool(.pen, color: .black, width: 3.5)
        canvas.isScrollEnabled = false
        return canvas
    }
    func updateUIView(_ uiView: PKCanvasView, context: Context) {}
}

struct GraphFormulaSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State var text: String
    let accept: (String) -> Void
    @State private var pad = PKCanvasView()
    @State private var notice = ""
    @State private var busy = false
    @State private var candidates = [String]()
    @State private var task: Task<Void, Never>?
    var body: some View {
        NavigationStack {
            Form {
                Section("手写公式") {
                    GraphFormulaPad(canvas: pad).frame(height: 138).clipShape(RoundedRectangle(cornerRadius: 10))
                    HStack {
                        Button("本机识别") { recognize() }.disabled(busy)
                        if busy { ProgressView() }
                        Spacer()
                        Button("清空") {
                            pad.drawing = PKDrawing()
                            candidates = []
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
                    Text("请核对负号、分数与上下标。支持参数 a、b、c、k、m、n、h。可在图层中设置分段区间。")
                }
            }
            .navigationTitle("公式作图").navigationBarTitleDisplayMode(.inline)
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
        busy = true
        task = Task { @MainActor in
            defer { busy = false }
            do {
                let result = try await InkMath.recognize(ink)
                try Task.checkCancellation()
                guard !result.isEmpty else { throw GraphError("请重新书写或手动输入。") }
                text = result
                candidates = [
                    result.replacingOccurrences(of: "x2", with: "x²"),
                    result.replacingOccurrences(of: "×", with: "x").replacingOccurrences(of: "\\times", with: "x"),
                ].filter { $0 != result }
                notice = String(localized: "请核对公式，识别有误时可以直接修改。")
            } catch { notice = error.localizedDescription }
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
                    Toggle("虚线", isOn: $item.dashed)
                    HStack {
                        ForEach(0..<7, id: \.self) { n in
                            Button {
                                item.color = n
                            } label: {
                                Circle().fill(Color(uiColor: GraphDrawing.ink(n, dark: false)))
                                    .frame(width: 26, height: 26)
                                    .overlay {
                                        if item.color == n { Image(systemName: "checkmark").foregroundStyle(.white) }
                                    }
                                    .padding(.vertical, 7)
                            }.accessibilityLabel(Text("颜色 \(n+1)")).buttonStyle(.borderless)
                        }
                    }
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
            .navigationTitle("编辑图层").navigationBarTitleDisplayMode(.inline)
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
            error = String(localized: "请检查区间。")
            return
        }
        for i in xs.indices {
            guard let x = GraphParser.scalar(xs[i]), let y = GraphParser.scalar(ys[i]) else {
                error = String(localized: "请输入数字或分数。")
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
                            warning = String(localized: "请检查范围、刻度和参数。")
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

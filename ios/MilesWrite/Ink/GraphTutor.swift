import PencilKit
import SwiftUI

struct GraphLaunch: Identifiable {
    let id = UUID()
    var target: BoardBlock?
    var formula = ""
    var sketch: UIImage?
    var captured: MathGraph?
    var prompt = ""
    var assistant = false
    var initial: MathGraph?
    var sourceLayer: UUID?
}

enum GraphTutor {
    static func requestsGraph(_ text: String, continuing: Bool) -> Bool {
        TutorIntent(text, continuing: continuing).route == .graph
    }

    /// A local, checked route for an exact equation if a provider returns prose.
    /// Never guess how to transform a previous graph or transcribe an image.
    static func literal(_ question: String) -> String? {
        let raw = question.lowercased().replacingOccurrences(of:" ",with:"")
            .replacingOccurrences(of:"²",with:"^2").replacingOccurrences(of:"³",with:"^3")
            .replacingOccurrences(of:"＝",with:"=").replacingOccurrences(of:"−",with:"-")
        guard raw.count <= 128, let prefix = raw.range(of:#"^(?:请|請)?(?:帮我|幫我|给我|給我)?(?:画出|畫出|画|畫|绘制|繪製|plot|draw|graph)(?:函数|函數)?"#,options:.regularExpression) else { return nil }
        let expression = String(raw[prefix.upperBound...]).trimmingCharacters(in:CharacterSet(charactersIn:"。！？!?"))
        guard expression.hasPrefix("y=") || expression.hasPrefix("f(x)=") || expression.hasPrefix("x="),
              (try? GraphRule(expression)) != nil,
              let data = try? JSONSerialization.data(withJSONObject:["series":[["equation":expression]]]) else { return nil }
        return String(decoding:data,as:UTF8.self)
    }

    static func context(_ graph: MathGraph) -> String {
        graph.tutorPayload().text
    }

    @MainActor static func request(
        account: CloudAccount, graph: MathGraph, image: UIImage?,
        prompt: String, history: [[String: String]], explain: Bool
    ) async throws -> String {
        let route = try TutorRoute(account: account)
        guard prompt.utf16.count <= 2000 else { throw TutorError("请缩短作图要求后重试。", table: "Canvas") }
        var body: TutorJSON = [
            "question": prompt, "nativeTutor": 2, "intent": explain ? "explain" : "graph",
            "language": Tutor.language, "history": Array(history.suffix(6)), "protocol": "chatkit",
            "threadId": UUID().uuidString.lowercased(), "pages": [String](), "canvasActions": true,
            "study": context(graph),
        ]
        if let image { body["image"] = try await Tutor.encodedCapture(image) } else { body["textOnly"] = true }
        let reply = try await Tutor.stream(account: account, route: route, body: body) { _ in }
        try route.check(account)
        if !explain, let spec = reply.proposal?["graph"] as? String { return spec }
        if !explain, reply.proposal == nil, let exact = literal(prompt) { return exact }
        guard reply.proposal == nil else { throw TutorError("请重试，助教未返回可编辑图形。", table: "Canvas") }
        return reply.answer
    }
}

// The lasso source is sampled locally. Keep the pen-up boundaries, transforms
// and only visible fragments. Never put pencil telemetry into the graph archive.
extension GraphSketch {
    static func selection(_ drawing: PKDrawing?) -> MathGraph? {
        guard let drawing, (1...48).contains(drawing.strokes.count) else { return nil }
        var strokes = [[CGPoint]]()
        for stroke in drawing.strokes where !stroke.path.isEmpty {
            let last = CGFloat(stroke.path.count - 1)
            guard last > 0 else { continue }
            let spans = stroke.visibleCenterline
            for range in spans {
                let lo = max(0, range.lowerBound), hi = min(last, range.upperBound)
                guard lo.isFinite, hi.isFinite, lo <= hi, strokes.count < 48 else { return nil }
                let intervals = max(1, min(511, Int(ceil(hi - lo))))
                var points = [CGPoint]()
                for i in 0...intervals {
                    let t = lo + (hi-lo) * CGFloat(i) / CGFloat(intervals)
                    let p = stroke.path.interpolatedPoint(at: min(last, t)).location.applying(stroke.transform)
                    guard p.x.isFinite, p.y.isFinite else { return nil }
                    if p != points.last { points.append(p) }
                }
                if !points.isEmpty { strokes.append(points) }
            }
        }
        let all = strokes.flatMap { $0 }
        guard all.count <= 10000, let x0 = all.map(\.x).min(), let x1 = all.map(\.x).max(),
              let y0 = all.map(\.y).min(), let y1 = all.map(\.y).max() else { return nil }
        // Leave a 10% inset on a 12 x 8 viewport. Use one scale for both axes.
        let unit = max((x1-x0)/9.6, (y1-y0)/6.4)
        guard unit > 1e-9, unit.isFinite else { return nil }
        var graph = MathGraph()
        graph.layers = strokes.map { stroke in
            let points = stroke.map { GraphPoint(($0.x - (x0+x1)/2)/unit, ((y0+y1)/2 - $0.y)/unit) }
            return GraphLayer(kind: points.count == 1 ? .point : .sketch, points: points)
        }
        return graph.valid && graph.layers.contains(where: { $0.kind == .sketch }) ? graph : nil
    }
}

private enum SketchMode: String, CaseIterable {
    case recognize = "识别图形", trace = "沿稿描点", ask = "助教对话"
}

private struct SketchReview: View {
    let source: MathGraph
    let mode: SketchMode
    let fromLasso: Bool
    let ratio: CGFloat
    let accept: (MathGraph) -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var choice: UUID?
    @State private var density = 24
    @State private var overlay = false
    @State private var result: GraphSketch.Preview?
    @State private var notice = ""
    private var sketches: [GraphLayer] { source.layers.filter { !$0.hidden && $0.kind == .sketch } }

    var body: some View {
        Section {
            if sketches.count > 1 {
                Picker("整理范围", selection: $choice) {
                    Text("全部草图").tag(UUID?.none)
                    ForEach(Array(sketches.enumerated()), id: \.element.id) { index, item in
                        Text("第 \(index + 1) 笔").tag(Optional(item.id))
                    }
                }
            }
            if mode == .trace {
                Picker("每笔采样点数", selection: $density) {
                    ForEach([12,24,48], id: \.self) { n in Text(verbatim: String(n)).tag(n) }
                }.pickerStyle(.segmented)
            }
            if let result {
                let visible = overlay ? result.overlay() : result.graph
                GraphPicture(graph: visible)
                    .aspectRatio(ratio, contentMode: .fit)
                    .frame(maxHeight: 330).frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .accessibilityIdentifier("graph-sketch-preview")
                    #if DEBUG && targetEnvironment(simulator)
                    .accessibilityValue(Text(verbatim: String(result.graph.layers.first {
                        !$0.hidden && $0.kind == .spline
                    }?.points.count ?? 0)))
                    #endif
                Toggle("叠加虚线原稿", isOn: $overlay)
                if mode == .recognize {
                    ForEach(result.fits, id: \.layer.id) { fit in detail(fit) }
                }
                if result.skipped > 0 {
                    Text("已原样保留 \(result.skipped) 笔可能是标注或无法确定的笔迹。").font(.footnote)
                }
                Button("采用并保留原稿", systemImage: "checkmark.circle.fill") {
                    if accept(result.graph) { dismiss() }
                    else { notice = String(localized: "请检查图形范围、公式和点数。") }
                }.accessibilityIdentifier("graph-sketch-apply")
            } else {
                GraphPicture(graph: source).aspectRatio(ratio, contentMode: .fit).frame(maxHeight: 280)
            }
            if !notice.isEmpty { Text(verbatim: notice).foregroundStyle(.secondary) }
        } footer: {
            VStack(alignment: .leading, spacing: 5) {
                if mode == .trace {
                    Text("沿笔画等距描点。采用后可用「调整」逐点拖动。", tableName: "Canvas")
                } else {
                    Text("默认整理全部草图。自动拉直线条，拟合抛物线、圆和椭圆。点「整理范围」可单独处理一笔。", tableName: "Canvas")
                }
                if fromLasso { Text("圈选笔迹按等比放入新坐标系，刻度为估计值。画板原稿不变。", tableName: "Canvas") }
                Text("仅在本机处理。原稿保留在「图层」中，可随时显示或撤销。", tableName: "Canvas")
            }
        }
        .onAppear { refresh() }
        .onChange(of: choice) { refresh() }
        .onChange(of: density) { refresh() }
        .onChange(of: mode) { refresh() }
    }

    private func detail(_ fit: GraphSketch.Fit) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(LocalizedStringKey(fit.shape.rawValue)).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            Text(verbatim: fit.layer.displayedEquation).font(.body.monospaced())
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            if let center = fit.center, let radii = fit.radii {
                HStack {
                    Text("中心", tableName: "Canvas")
                    Text(verbatim: center.label)
                    if fit.shape == .circle {
                        Text("半径", tableName: "Canvas")
                        Text(verbatim: graphNumber(radii.x))
                    } else {
                        Text("半轴", tableName: "Canvas")
                        Text(verbatim: radii.label)
                    }
                }.font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
    }

    private func refresh() {
        notice = ""
        do { result = try GraphSketch.preview(source, only: choice, count: mode == .trace ? density : nil) }
        catch { result = nil; notice = error.localizedDescription }
    }
}

struct GraphTutorSheet: View {
    @ObservedObject var account: CloudAccount
    let graph: MathGraph
    let image: UIImage?
    let captured: MathGraph?
    let inkColor: Int
    let ratio: CGFloat
    let apply: (MathGraph, Bool) -> Bool
    @Environment(\.dismiss) private var dismiss
    @State var prompt: String
    @State private var history = [[String: String]]()
    @State private var candidate: MathGraph?
    @State private var explanation = ""
    @State private var error = ""
    @State private var request: Task<Void, Never>?
    @State private var key = UUID()
    @State private var showImage = true

    @State private var mode: SketchMode?
    private var source: MathGraph { graph.layers.isEmpty ? captured ?? graph : graph }
    private var hasDraft: Bool { source.layers.contains { !$0.hidden && $0.kind == .sketch } }
    private var active: SketchMode { mode ?? (hasDraft && prompt.tutorTrim.isEmpty ? .recognize : .ask) }

    var body: some View {
        NavigationStack {
            Form {
                if hasDraft {
                    Picker("草图处理", selection: Binding(get: { active }, set: { mode = $0 })) {
                        ForEach(SketchMode.allCases, id: \.self) { item in
                            Text(LocalizedStringKey(item.rawValue)).tag(item)
                        }
                    }.pickerStyle(.segmented).disabled(request != nil)
                        .accessibilityIdentifier("graph-sketch-mode")
                }
                if active == .ask {
                    conversation
                } else {
                    SketchReview(source: source, mode: active,
                                 fromLasso: graph.layers.isEmpty && captured != nil, ratio: ratio) {
                        apply($0, false)
                    }
                }
            }
            .navigationTitle("数学助教").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
            .onAppear { if mode == nil { mode = active } }
            .onDisappear { stop() }
        }
    }

    @ViewBuilder private var conversation: some View {
        if let image {
            Section {
                Toggle("附上当前图或圈选草图", isOn: $showImage)
                if showImage { Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 155) }
            }
        }
        Section {
            TextField("画一张供需图，标出均衡点", text: $prompt, axis: .vertical).lineLimit(2...5)
            if request != nil {
                HStack {
                    ProgressView()
                    Spacer()
                    Button("停止") { stop() }
                }
            } else {
                Button("仅在本机生成预览", systemImage:"iphone") { offline() }
                Text("只处理上面的文字，不发送图片或对话。支持的设备可用系统语言模型。", tableName: "Canvas")
                    .font(.footnote).foregroundStyle(.secondary)
                Button("发送并生成可编辑预览", systemImage: "wand.and.stars") { send(false) }
                Button("只讲解这张图", systemImage: "text.bubble") { send(true) }
            }
        } footer: {
            Text("发送时仅向当前助教提供问题、本次对话、图形数据及勾选的图片。草图刻度可能是估计值，请核对。", tableName: "Canvas")
        }
        if !error.isEmpty { Text(verbatim: error).foregroundStyle(.red) }
        if let candidate {
            Section("建议图形") {
                GraphPicture(graph: candidate).aspectRatio(1.5, contentMode: .fit)
                ForEach(candidate.layers) { layer in
                    Text(verbatim: layer.title + (layer.label.isEmpty ? "" : "   " + layer.equation)).font(
                        .caption.monospaced())
                }
                if !explanation.isEmpty { Text(verbatim: explanation).textSelection(.enabled) }
                Button("采用建议并保留草图") {
                    if apply(candidate, true) { dismiss() }
                    else { error = String(localized: "请检查图形范围、公式和点数。") }
                }
                Button("采用建议替换图中内容") {
                    if apply(candidate, false) { dismiss() }
                    else { error = String(localized: "请检查图形范围、公式和点数。") }
                }
            }.disabled(request != nil)
        } else if !explanation.isEmpty {
            Section("讲解") { Text(verbatim: explanation).textSelection(.enabled) }
        }
    }
    private func offline() {
        guard request == nil else { return }
        let job = UUID()
        key = job
        let question = prompt
        error = ""
        request = Task { @MainActor in
            defer { if key == job { request = nil } }
            do {
                let next = try await OfflineGraph.preview(question, base: graph, color: inkColor)
                try Task.checkCancellation()
                guard job == key else { return }
                candidate = next
                explanation = String(localized:"本机生成，未发送到云端。请核对公式后再采用。", table: "Canvas")
            } catch is CancellationError {} catch { if key == job { self.error = error.localizedDescription } }
        }
    }
    private func stop() {
        key = UUID()
        request?.cancel()
        request = nil
    }
    private func send(_ explain: Bool) {
        guard request == nil else { return }
        let job = UUID()
        key = job
        let cleanup = !explain && prompt.tutorTrim.isEmpty && candidate == nil
        let question = prompt.tutorTrim.isEmpty
            ? (explain ? String(localized: "只讲解这张图") : String(localized: "根据整张草图的意图作图。把直线画直、抛物线画成标准抛物线，圆和椭圆用方程表示。保留标注、端点和交点，按原图判断其他形状。", table: "Canvas"))
            : prompt.tutorTrim
        let picture = showImage ? image : nil
        let input: MathGraph
        // A first, unprompted cleanup may include fitted geometry for the
        // attached image. Never derive extra context from an unchecked image.
        if cleanup, picture != nil, hasDraft,
           let fitted = try? GraphSketch.preview(source, only: nil, count: nil) {
            input = fitted.graph
        } else { input = candidate ?? graph }
        error = ""
        request = Task { @MainActor in
            defer { if key == job { request = nil } }
            do {
                let raw = try await GraphTutor.request(
                    account: account, graph: input, image: picture, prompt: question, history: history, explain: explain)
                try Task.checkCancellation()
                guard job == key else { return }
                if explain {
                    explanation = raw
                } else {
                    (candidate, explanation) = try GraphProposal.read(
                        raw, base: input, color: inkColor, tidySketch: cleanup && picture != nil)
                }
                history.append(["role": "user", "content": question.tutorLimit(700)])
                history.append(["role": "assistant", "content": explanation.tutorLimit(1800)])
                if history.count > 6 { history.removeFirst(2) }
                prompt = ""
            } catch is CancellationError {} catch { if key == job { self.error = error.localizedDescription } }
        }
    }
}

#if canImport(FoundationModels)
import FoundationModels

@available(iOS 26.0, *)
@Generable
private struct LocalGraphIntent {
    var equations: [String]
    var clarification: String
}
#endif

enum OfflineGraph {
    static func preview(_ prompt: String, base: MathGraph, color: Int = GraphLayer.black) async throws -> MathGraph {
        let source = prompt.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !source.isEmpty, source.utf8.count <= 1024 else { throw GraphError("请输入简短的作图要求。") }
        let lines = source.components(separatedBy: .newlines).filter { !$0.isEmpty }
        if lines.count <= 4 && lines.allSatisfy({ GraphRule.cached($0) != nil }) {
            return try adding(lines, to: base, color: color)
        }
        if GraphRule.needsLineData(source) {
            throw GraphError("请补充直线的斜率或另一个点。")
        }
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            let model = SystemLanguageModel.default
            switch model.availability {
            case .available: break
            case .unavailable(.modelNotReady):
                throw GraphError("本机语言模型仍在准备。现在可直接输入公式，每行一条。")
            case .unavailable(.appleIntelligenceNotEnabled):
                throw GraphError("请在系统设置中启用 Apple Intelligence，或直接输入公式。")
            case .unavailable(.deviceNotEligible):
                throw GraphError("这台设备不支持本机语言模型。可直接输入公式，每行一条。")
            case .unavailable:
                throw GraphError("本机语言模型不可用。可直接输入公式，每行一条。")
            @unknown default:
                throw GraphError("本机语言模型不可用。可直接输入公式，每行一条。")
            }
            guard model.supportsLocale(Locale.current) else {
                throw GraphError("本机语言模型不支持当前语言。可直接输入公式，每行一条。")
            }
            let instructions = try TutorPrompts.joined(["offlineGraph", "formatLanguage"])
            let session = LanguageModelSession(model: model, instructions: instructions)
            let intent: LocalGraphIntent
            do {
                intent = try await session.respond(to: source, generating: LocalGraphIntent.self).content
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                throw GraphError("本机模型未能理解这次作图要求，请简化文字或直接输入公式。")
            }
            try Task.checkCancellation()
            guard intent.clarification.isEmpty else { throw GraphError(String(intent.clarification.prefix(240))) }
            return try adding(intent.equations, to: base, color: color)
        }
        #endif
        throw GraphError("本机语言模型不可用。可直接输入公式，每行一条。")
    }

    private static func adding(_ equations: [String], to base: MathGraph, color: Int) throws -> MathGraph {
        guard (1...4).contains(equations.count) else { throw GraphError("请输入一至四条完整公式。") }
        var copy = base
        for eq in equations {
            guard GraphRule.cached(eq) != nil else { throw GraphError("请检查公式、区间或控制点。") }
            copy.layers.append(GraphLayer(kind: .formula, text: eq, color: color))
        }
        copy.reconcile()
        guard copy.valid else { throw GraphError("请检查公式、区间或控制点。") }
        return copy
    }
}

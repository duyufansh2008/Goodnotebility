import PencilKit
import SwiftUI

enum InkMath {
    static func latex(_ source: String) -> String {
        var result = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let substitutions = ["−": "-", "–": "-", "×": "\\times ", "÷": "\\div ", "π": "\\pi ",
                             "≤": "\\le ", "≥": "\\ge ", "≠": "\\ne ", "∞": "\\infty ",
                             "∫": "\\int ", "∑": "\\sum ", "±": "\\pm ", "²": "^{2}", "³": "^{3}",
                             "α": "\\alpha ", "β": "\\beta ", "θ": "\\theta ", "$": ""]
        for (symbol, tex) in substitutions { result = result.replacingOccurrences(of: symbol, with: tex) }
        result = result.replacingOccurrences(of: #"√\s*\(([^()]+)\)"#, with: #"\\sqrt{$1}"#, options: .regularExpression)
        result = result.replacingOccurrences(of: #"√\s*([a-zA-Z0-9]+)"#, with: #"\\sqrt{$1}"#, options: .regularExpression)
        result = result.replacingOccurrences(of: #"([a-zA-Z0-9)])([\^_])([+-]?\d+|[a-zA-Z])(?!\w)"#,
                                             with: "$1$2{$3}", options: .regularExpression)
        result = result.replacingOccurrences(of: #"(?<![a-zA-Z0-9])([a-zA-Z0-9])\s*/\s*([a-zA-Z0-9])(?=$|[+\-=])"#,
                                             with: #"\\frac{$1}{$2}"#, options: .regularExpression)
        return result.replacingOccurrences(of: #"^([a-zA-Z0-9]+)\s*/\s*([a-zA-Z0-9]+)$"#,
                                           with: #"\\frac{$1}{$2}"#, options: .regularExpression)
    }

    static func recognize(_ ink: PKDrawing, book: Notebook? = nil) async throws -> String {
        try SearchModel.checkPower()
        let rect = ink.bounds
        guard !rect.isEmpty, rect.width <= 4000, rect.height <= 4000, ink.strokes.count <= 1200 else {
            throw RecordingError(String(localized: "请缩小圈选范围。"))
        }
        let reader = BoardSearchIndex.shared
        func read(_ strokes: [PKStroke]) async throws -> String {
            guard !strokes.isEmpty else { return "" }
            let component = PKDrawing(strokes: strokes)
            return try await reader.transcribe(component, rect: component.bounds, book: book)
        }
        let strokes = ink.strokes
        // Isolate the horizontal span of a local fraction. Never discard
        // crossing strokes, and fall back to the complete expression if unsure.
        for (index, stroke) in strokes.enumerated() {
            let bar = stroke.renderBounds
            guard bar.width > max(5 * bar.height, rect.height * 0.32) else { continue }
            let others = strokes.enumerated().filter { $0.offset != index }.map(\.element)
            let left = others.filter { $0.renderBounds.maxX < bar.minX }
            let right = others.filter { $0.renderBounds.minX > bar.maxX }
            let inside = others.filter { (bar.minX...bar.maxX).contains($0.renderBounds.midX) }
            let above = inside.filter { $0.renderBounds.maxY < bar.midY }
            let below = inside.filter { $0.renderBounds.minY > bar.midY }
            guard !above.isEmpty, !below.isEmpty, above.count + below.count + left.count + right.count == others.count,
                  above.contains(where: { $0.renderBounds.height > bar.height * 1.5 }),
                  below.contains(where: { $0.renderBounds.height > bar.height * 1.5 }) else { continue }
            let numerator = try await read(above)
            let denominator = try await read(below)
            let prefix = try await read(left)
            let suffix = try await read(right)
            if !numerator.isEmpty, !denominator.isEmpty, left.isEmpty || !prefix.isEmpty, right.isEmpty || !suffix.isEmpty {
                return latex(prefix) + "\\frac{\(latex(numerator))}{\(latex(denominator))}" + latex(suffix)
            }
            break
        }
        // An overbar belongs to a radical only if a low checkmark rises to
        // the left end and the enclosed term fits underneath the stroke.
        for (index, stroke) in strokes.enumerated() where stroke.path.count >= 5 {
            let box = stroke.renderBounds
            guard box.width > box.height * 1.25, box.height > rect.height * 0.58,
                  let tip = stroke.path.last?.location.applying(stroke.transform),
                  tip.x > box.maxX - 0.15 * box.width, tip.y < box.minY + 0.22 * box.height else { continue }
            let points = stroke.path.map { $0.location.applying(stroke.transform) }
            guard let valley = points.max(by: { $0.y < $1.y }), valley.x < box.midX,
                  points.contains(where: { $0.x < valley.x && $0.y < box.midY + box.height * 0.26 }),
                  points.contains(where: { $0.x > valley.x && $0.x < box.midX && $0.y < box.minY + box.height * 0.2 }) else { continue }
            let rest = strokes.enumerated().filter { $0.offset != index }.map(\.element)
            let left = rest.filter { $0.renderBounds.maxX < box.minX }
            let right = rest.filter { $0.renderBounds.minX > box.maxX }
            let enclosed = rest.filter { box.contains($0.renderBounds) && $0.renderBounds.minX > valley.x }
            guard !enclosed.isEmpty, left.count + right.count + enclosed.count == rest.count else { continue }
            let term = try await read(enclosed)
            let prefix = try await read(left)
            let suffix = try await read(right)
            if !term.isEmpty, left.isEmpty || !prefix.isEmpty, right.isEmpty || !suffix.isEmpty {
                return latex(prefix) + "\\sqrt{\(latex(term))}" + latex(suffix)
            }
            break
        }
        // A small final group wholly above/below the baseline may be a script.
        let high = strokes.filter { $0.renderBounds.maxY < rect.midY - 0.04 * rect.height }
        let low = strokes.filter { $0.renderBounds.minY > rect.midY + 0.04 * rect.height }
        for (group, sign) in [(high, "^"), (low, "_")] where !group.isEmpty && group.count < strokes.count {
            let box = PKDrawing(strokes: group).bounds
            let main = strokes.filter { $0.renderBounds.midX < box.minX }
            guard main.count + group.count == strokes.count, !main.isEmpty,
                  box.height < rect.height * 0.52, box.width < rect.width * 0.54,
                  abs(PKDrawing(strokes: main).bounds.maxX - box.minX) < rect.height * 0.34 else { continue }
            let script = try await read(group)
            guard script.range(of: #"^[a-zA-Z0-9+-]{1,5}$"#, options: .regularExpression) != nil else { break }
            let base = try await read(main)
            if !base.isEmpty { return latex(base) + sign + "{" + script + "}" }
            break
        }
        let lines = try await reader.transcribe(ink, rect: rect, book: book).split(separator: "\n")
        let rows = lines.map { latex(String($0)) }
        if rows.count > 1 {
            let cells = rows.map { $0.split(whereSeparator: { $0.isWhitespace || $0 == "," }) }
            if let width = cells.first?.count, width > 1,
               cells.allSatisfy({ $0.count == width && $0.allSatisfy { Double($0) != nil } }) {
                return "\\begin{bmatrix}" + cells.map { $0.joined(separator: "&") }.joined(separator: "\\\\") + "\\end{bmatrix}"
            }
            return "\\begin{aligned}" + rows.joined(separator: "\\\\") + "\\end{aligned}"
        }
        return rows.first ?? ""
    }

    static func curve(_ source: String, lower: Double = -6, upper: Double = 6) -> [Double?] {
        guard lower.isFinite, upper.isFinite, lower < upper, abs(lower) <= 1e6, abs(upper) <= 1e6 else { return [] }
        let input = source.replacingOccurrences(of: " ", with: "").lowercased()
        let parts = input.components(separatedBy: "=")
        guard parts.count == 1 || (parts.count == 2 && ["y", "f(x)"].contains(parts[0])),
              var rhs = parts.last, !rhs.isEmpty, rhs.count < 120 else { return [] }
        rhs = rhs.replacingOccurrences(of: "\\times", with: "*").replacingOccurrences(of: "\\cdot", with: "*")
            .replacingOccurrences(of: #"\\frac\{([^{}]+)\}\{([^{}]+)\}"#, with: "(($1)/($2))", options: .regularExpression)
            .replacingOccurrences(of: "\\sqrt", with: "sqrt")
            .replacingOccurrences(of: "{", with: "(").replacingOccurrences(of: "}", with: ")")
            .replacingOccurrences(of: #"([0-9)])x"#, with: "$1*x", options: .regularExpression)
        guard rhs.replacingOccurrences(of: "sqrt", with: "").allSatisfy({ "0123456789.x()+-*/^".contains($0) }) else { return [] }
        if !rhs.contains("x") {
            guard let constant = SheetFormula.curveValue(rhs), constant.isFinite else { return [] }
            return Array(repeating: Optional(constant), count: 241)
        }
        return (0...240).map { i in
            let value = lower + (upper - lower) * Double(i) / 240
            let x = String(format: lower == -6 && upper == 6 ? "%.3f" : "%.9f", locale: Locale(identifier: "en_US_POSIX"), value)
            return SheetFormula.curveValue(rhs.replacingOccurrences(of: "x", with: "(" + x + ")"))
        }
    }
}

private struct FunctionGraph: View {
    let values: [Double?]
    var body: some View {
        SwiftUI.Canvas { context, size in
            let step = min(size.width / 12, size.height / 8)
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            var grid = Path(), path = Path()
            for i in -6...6 {
                let x = center.x + step * CGFloat(i)
                grid.move(to: CGPoint(x: x, y: 0))
                grid.addLine(to: CGPoint(x: x, y: size.height))
                let y = center.y + step * CGFloat(i)
                grid.move(to: CGPoint(x: 0, y: y))
                grid.addLine(to: CGPoint(x: size.width, y: y))
            }
            context.stroke(grid, with: .color(.secondary.opacity(0.2)), lineWidth: 0.7)
            var axes = Path()
            axes.move(to: CGPoint(x: 0, y: center.y))
            axes.addLine(to: CGPoint(x: size.width, y: center.y))
            axes.move(to: CGPoint(x: center.x, y: 0))
            axes.addLine(to: CGPoint(x: center.x, y: size.height))
            context.stroke(axes, with: .color(.secondary), lineWidth: 1)
            var previous: CGFloat?
            for (i, value) in values.enumerated() {
                guard let value, abs(value) <= 8 else { previous = nil; continue }
                let p = CGPoint(x: center.x + CGFloat(i - 120) * step / 20, y: center.y - CGFloat(value) * step)
                if let previous, abs(previous - p.y) < size.height / 2 { path.addLine(to: p) }
                else { path.move(to: p) }
                previous = p.y
            }
            context.stroke(path, with: .color(.blue), lineWidth: 2.5)
            context.draw(Text("0").font(.caption2), at: CGPoint(x: center.x - 7, y: center.y + 9))
            context.draw(Text("1").font(.caption2), at: CGPoint(x: center.x + step, y: center.y + 9))
        }.clipped().accessibilityLabel("函数图像")
    }
}

struct EquationSheet: View {
    let ink: PKDrawing
    var book: Notebook?
    let explain: () -> Void
    let insert: (String) -> Void
    var graph: ((String) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var notice = ""
    @State private var busy = true
    @State private var samples: [Double?] = []
    @State private var original: UIImage?
    private var source: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var valid: Bool { !source.isEmpty && source.utf16.count <= 380 && !source.contains("$") }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let original {
                        Image(uiImage: original).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 135)
                            .accessibilityLabel("原始笔迹")
                    }
                    if busy { ProgressView("正在本机识别") }
                    if !notice.isEmpty { Text(notice).foregroundStyle(.secondary).font(.footnote) }
                } footer: { Text("请核对符号和上下标。插入公式会保留原始笔迹。") }
                Section("LaTeX") {
                    TextField("LaTeX", text: $text, axis: .vertical)
                        .font(.body.monospaced()).lineLimit(2...8).textInputAutocapitalization(.never)
                        .autocorrectionDisabled().disabled(busy)
                    if valid {
                        TutorRichText(source: "$$" + source + "$$", size: 23)
                            .frame(maxWidth: .infinity, minHeight: 60)
                    }
                    Button("复制 LaTeX") { UIPasteboard.general.string = source }.disabled(!valid)
                    if let graph {
                        Button("加入坐标系",systemImage:"chart.xyaxis.line") { dismiss(); graph(source) }
                            .disabled(!valid || busy)
                    }
                    Button("绘制函数图像") {
                        samples = InkMath.curve(source)
                        notice = samples.contains(where: { $0 != nil }) ? "" : String(localized: "请使用一元函数，例如 y=x^2 或 y=√(x+1)。")
                    }.disabled(!valid)
                    if samples.contains(where: { $0 != nil }) {
                        FunctionGraph(values: samples).aspectRatio(1.5, contentMode: .fit)
                    }
                }
                Button("请助教讲解圈选内容") { dismiss(); explain() }
            }
            .navigationTitle("识别公式").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("插入公式") { dismiss(); insert(source) }.disabled(!valid || busy)
                }
            }
            .onChange(of: text) { _, _ in samples = [] }
            .task {
                original = TutorFocus(ink)?.image
                defer { busy = false }
                do {
                    text = try await InkMath.recognize(ink, book: book)
                    if ["\\frac", "\\sqrt", "^{", "_{"].contains(where: { text.contains($0) }) {
                        notice = String(localized: "请对照原稿确认分式、根号范围和上下标。")
                    }
                    if text.isEmpty { notice = String(localized: "未识别出公式，可手动输入 LaTeX。") }
                } catch is CancellationError {
                    notice = searchText("暂时停止识别，退出省电模式或待设备降温后继续。")
                } catch { notice = String(localized: "未识别出公式，可手动输入 LaTeX。") }
            }
        }
    }
}

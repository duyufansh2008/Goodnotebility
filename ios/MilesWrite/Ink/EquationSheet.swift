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
        return result.replacingOccurrences(of: #"^([a-zA-Z0-9]+)\s*/\s*([a-zA-Z0-9]+)$"#,
                                           with: #"\\frac{$1}{$2}"#, options: .regularExpression)
    }

    static func recognize(_ ink: PKDrawing) async throws -> String {
        let rect = ink.bounds
        guard !rect.isEmpty, rect.width <= 4000, rect.height <= 4000, ink.strokes.count <= 1200 else {
            throw RecordingError(String(localized: "请缩小圈选范围。"))
        }
        let reader = BoardSearchIndex.shared
        // A separating bar with ink on both sides can be read as two smaller expressions.
        for (index, stroke) in ink.strokes.enumerated() {
            let bar = stroke.renderBounds
            guard bar.width > rect.width * 0.68, bar.width > 5 * bar.height else { continue }
            let others = ink.strokes.enumerated().filter { $0.offset != index }.map(\.element)
            let above = others.filter { $0.renderBounds.maxY < bar.midY }
            let below = others.filter { $0.renderBounds.minY > bar.midY }
            guard !above.isEmpty, !below.isEmpty, above.count + below.count == others.count else { continue }
            let a = PKDrawing(strokes: above), b = PKDrawing(strokes: below)
            let numerator = try await reader.transcribe(a, rect: a.bounds)
            let denominator = try await reader.transcribe(b, rect: b.bounds)
            if !numerator.isEmpty, !denominator.isEmpty {
                return "\\frac{\(latex(numerator))}{\(latex(denominator))}"
            }
        }
        let lines = try await reader.transcribe(ink, rect: rect).split(separator: "\n")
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
                    text = try await InkMath.recognize(ink)
                    if text.isEmpty { notice = String(localized: "未识别出公式，可手动输入 LaTeX。") }
                } catch { notice = String(localized: "未识别出公式，可手动输入 LaTeX。") }
            }
        }
    }
}

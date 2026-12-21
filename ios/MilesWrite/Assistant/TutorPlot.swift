import SwiftUI

/// Rebuild the preview and the splittable geometry from one editable expression.
struct TutorPlot: Codable, Equatable {
    var first: String
    var second = ""
    var lower = -6.0
    var upper = 6.0
    var xLabel = "x"
    var yLabel = "y"
    var valid: Bool {
        !first.tutorTrim.isEmpty && first.utf16.count <= 96 && second.utf16.count <= 96 &&
        xLabel.utf16.count <= 15 && yLabel.utf16.count <= 15 &&
        lower >= -1e6 && upper <= 1e6 && upper - lower >= 0.001 &&
        [first, second, xLabel, yLabel].allSatisfy { $0.rangeOfCharacter(from: .controlCharacters) == nil }
    }

    static func detect(in text: String) -> TutorPlot? {
        var found = [String]()
        for raw in text.split(whereSeparator: { $0.isNewline }).prefix(240) where raw.utf16.count < 130 {
            let equation = String(raw).trimmingCharacters(in: CharacterSet(charactersIn: "$\u{60} *。.,\t"))
                .replacingOccurrences(of: #"\["#, with: "").replacingOccurrences(of: #"\]"#, with: "")
                .replacingOccurrences(of: #"\("#, with: "").replacingOccurrences(of: #"\)"#, with: "")
            let compact = equation.replacingOccurrences(of: " ", with: "").lowercased()
            guard equation.utf16.count <= 96, compact.hasPrefix("y=") || compact.hasPrefix("f(x)="),
                  !found.contains(equation) else { continue }
            found.append(equation)
            if found.count == 2 { break }
        }
        guard let first = found.first else { return nil }
        return TutorPlot(first: first, second: found.dropFirst().first ?? "")
    }

    func geometry() throws -> TutorDiagram {
        guard valid else { throw TutorError() }
        let equations = [first, second].filter { !$0.tutorTrim.isEmpty }
        let samples = equations.map { equation -> [Double?] in
            let expression = equation.replacingOccurrences(of: "²", with: "^2")
                .replacingOccurrences(of: "³", with: "^3")
                .replacingOccurrences(of: "−", with: "-")
                .replacingOccurrences(of: "×", with: "*")
                .replacingOccurrences(of: "÷", with: "/")
            return InkMath.curve(expression, lower: lower, upper: upper)
        }
        let validValues = samples.flatMap { $0 }.compactMap { $0 }.filter { abs($0) <= 1e12 }
        guard samples.allSatisfy({ $0.count == 241 }), let minValue = validValues.min(), let maxValue = validValues.max() else {
            throw TutorError()
        }
        let low = min(minValue, 0), high = max(maxValue, 0)
        let span = max(high - low, 1e-10)
        func px(_ x: Double) -> Double { 68 + (x - lower) * 530 / (upper - lower) }
        func py(_ y: Double) -> Double { 328 - (y - low) * 252 / span }
        func number(_ value: Double) -> String { String(format: "%.5g", locale: Locale(identifier: "en_US_POSIX"), value) }
        var diagram = TutorDiagram()
        diagram.plot = self
        func line(_ points: [[Double]], _ color: String) {
            diagram.lines.append(.init(color: color, points: points))
        }
        func label(_ text: String, _ x: Double, _ y: Double) {
            diagram.labels.append(.init(x: x, y: y, text: text))
        }
        let axisX = min(598, max(68, px(0)))
        for i in 0...4 {
            let t = Double(i) / 4
            let x = 68 + t * 530, y = 76 + t * 252
            line([[x,76],[x,328]], "#DCE3EC")
            line([[68,y],[598,y]], "#DCE3EC")
            label(number(lower + (upper - lower) * t), x - 10, 346)
        }
        line([[68,py(0)],[598,py(0)]], "#627181")
        line([[axisX,76],[axisX,328]], "#627181")
        label(number(high), 4, 76)
        label(number(low), 4, 328)
        label(yLabel, 12, 49)
        label(xLabel, 598, 372)
        for (index, series) in samples.enumerated() {
            let color = index == 0 ? "#125DB3" : "#B64422"
            line([[22,20 + 24 * Double(index)],[46,20 + 24 * Double(index)]], color)
            label(equations[index], 56, 20 + 24 * Double(index))
            let count = diagram.lines.count
            var path = [[Double]]()
            func flush() {
                if path.count >= 2 { line(path, color) }
                path.removeAll(keepingCapacity: true)
            }
            for (i, value) in series.enumerated() {
                guard let value, abs(value) <= 1e12 else { flush(); continue }
                let y = py(value)
                if let prior = path.last, abs(prior[1] - y) > 185 { flush() }
                if path.count == 160, let previous = path.last { flush(); path.append(previous) }
                path.append([68 + 530 * Double(i) / 240, y])
            }
            flush()
            guard diagram.lines.count > count else { throw TutorError() }
        }
        // Label approximate intersections of the displayed polylines, not the roots of arbitrary code.
        if samples.count == 2 {
            var crossings = [String]()
            var previousX = -Double.infinity
            for i in 1...240 {
                guard let a = samples[0][i-1], let b = samples[0][i], let c = samples[1][i-1], let d = samples[1][i],
                      [a,b,c,d].allSatisfy({ abs($0) <= 1e12 }),
                      abs(py(a) - py(b)) <= 185, abs(py(c) - py(d)) <= 185 else { continue }
                let left = a - c, right = b - d
                guard left != right, left * right <= 0 else { continue }
                let t = left / (left - right)
                let x = lower + (upper - lower) * (Double(i-1) + t) / 240
                guard px(x) - previousX > 4 else { continue }
                let y = a + (b - a) * t
                let u = px(x), v = py(y)
                line([[u-4,v],[u,v-4],[u+4,v],[u,v+4],[u-4,v]], "#162A40")
                crossings.append("(\(number(x)), \(number(y)))")
                previousX = u
                if crossings.count == 3 { break }
            }
            if !crossings.isEmpty { label("≈ " + crossings.joined(separator: "   "), 68, 378) }
        }
        guard diagram.valid else { throw TutorError() }
        return diagram
    }

    @MainActor static func block(_ diagram: TutorDiagram) throws -> BoardBlock {
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(diagram))
        var item = try Tutor.output(["kind": "diagram", "title": String(localized: "函数图", table: "Assistant"), "place": false,
                                     "diagram": object], previous: nil)
        item.diagram = diagram
        guard item.valid else { throw TutorError() }
        return item
    }
}

struct TutorPlotEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: TutorPlot
    @State private var left: String
    @State private var right: String
    @State private var preview: BoardBlock?
    @State private var warning = ""
    let save: (BoardBlock) throws -> Void

    init(plot: TutorPlot, save: @escaping (BoardBlock) throws -> Void) {
        _draft = State(initialValue: plot)
        _left = State(initialValue: String(plot.lower))
        _right = State(initialValue: String(plot.upper))
        self.save = save
    }

    private var input: TutorPlot {
        var value = draft
        value.lower = Double(left.replacingOccurrences(of: ",", with: ".")) ?? 0
        value.upper = Double(right.replacingOccurrences(of: ",", with: ".")) ?? 0
        if Double(left.replacingOccurrences(of: ",", with: ".")) == nil || Double(right.replacingOccurrences(of: ",", with: ".")) == nil {
            value.upper = value.lower
        }
        return value
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let png = preview?.data, let image = UIImage(data: png) {
                        Image(uiImage: image).resizable().scaledToFit().accessibilityLabel(draft.first)
                    } else if warning.isEmpty { ProgressView() }
                    if !warning.isEmpty { Text(verbatim: warning).font(.footnote).foregroundStyle(.secondary) }
                }
                Section {
                    TextField("y=x^2", text: $draft.first)
                    TextField("第二条曲线（选填）", text: $draft.second)
                } footer: { Text("使用 x、数字、括号、+ − × / ^ 或 sqrt。两条曲线最多标出三个近似交点。", tableName: "Assistant") }
                .font(.body.monospacedDigit()).autocorrectionDisabled().textInputAutocapitalization(.never)
                Section("定义域") {
                    HStack {
                        TextField("最小值", text: $left)
                        Image(systemName: "arrow.right").foregroundStyle(.secondary)
                        TextField("最大值", text: $right)
                    }.keyboardType(.numbersAndPunctuation)
                    LabeledContent("横轴") { TextField("x", text: $draft.xLabel).multilineTextAlignment(.trailing) }
                    LabeledContent("纵轴") { TextField("y", text: $draft.yLabel).multilineTextAlignment(.trailing) }
                }
            }
            .navigationTitle("编辑函数图").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        guard let preview, preview.diagram?.plot == input else { return }
                        do { try save(preview); dismiss() }
                        catch { warning = error.localizedDescription }
                    }.disabled(preview?.diagram?.plot != input)
                }
            }
            .task(id: input) {
                let expression = input
                warning = ""
                do {
                    try await Task.sleep(for: .milliseconds(240))
                    let graph = try await Task.detached(priority: .userInitiated) { try expression.geometry() }.value
                    try Task.checkCancellation()
                    preview = try TutorPlot.block(graph)
                } catch {
                    if !Task.isCancelled {
                        preview = nil
                        warning = String(localized: "请检查函数表达式和定义域。", table: "Assistant")
                    }
                }
            }
        }
    }
}

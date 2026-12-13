import SwiftUI
import Charts

struct TutorAnswer: View {
    let text: String

    static func split(_ text: String) -> (body: String, code: String?) {
        guard let start = text.range(of: #"```openui[ \t]*\r?\n"#, options: [.regularExpression, .caseInsensitive]),
              let end = text.range(of: "```", range: start.upperBound..<text.endIndex) else { return (text, nil) }
        let body = String(text[..<start.lowerBound]) + String(text[end.upperBound...])
        return (body.tutorTrim, String(text[start.upperBound..<end.lowerBound]))
    }

    var body: some View {
        let parts = Self.split(text)
        if !parts.body.isEmpty { TutorRichText(source: parts.body) }
        if let code = parts.code {
            if let exercise = TutorExercise.parse(code) {
                TutorPlayground(exercise: exercise)
            } else {
                DisclosureGroup("查看互动内容原文") {
                    Text(verbatim: code).font(.footnote.monospaced()).textSelection(.enabled)
                }
            }
        }
    }
}

// Interpret only bounded literals and arithmetic in the supported interactive cards.
// No script evaluation, HTML, links, web views or model-specified actions.
struct TutorExercise: Equatable {
    enum Control: Equatable {
        case card(String, String, String)
        case slider(String, ClosedRange<Double>, Double, String)
        case check(String, String)
        case label(String, String?, String?, String?)
        case math(String)
        case choices(String, [String], String)
        case table([[String]])
        case chart(String, [Datum])
        case divider
    }

    struct Datum: Equatable, Identifiable {
        let id: Int
        let x: String
        let series: String
        let value: Double
    }

    var initial: [String: String] = [:]
    var controls: [Control] = []
    var values: [String: Double] = [:]

    static func parse(_ code: String) -> TutorExercise? {
        guard code.utf8.count < 16_000 else { return nil }
        let source = code as NSString
        let number = #"-?\d+(?:\.\d+)?"#
        let key = #"\$[A-Za-z_][A-Za-z0-9_]*"#
        let string = #""(?:[^"\\]|\\.)*""#
        let array = #"\[[^\[\]\n]*\]"#
        let patterns = [
            "(\(key))\\s*=\\s*(\(number)|true|false)",
            #"Flashcard\(\s*(\#(string))\s*,\s*(\#(string))(?:\s*,\s*(\#(string)))?\s*\)"#,
            #"Slider\(\s*(\#(key))\s*,\s*(\#(number))\s*,\s*(\#(number))\s*,\s*(\#(number))\s*,\s*(\#(string))\s*\)"#,
            #"Checkbox\(\s*(\#(key))\s*,\s*(\#(string))\s*\)"#,
            #"(?:Text|Title|Label|Badge)\(\s*(\#(string))(?:\s*\+\s*\(?\s*(\#(key))\s*(?:([+*/-])\s*(\#(key)|\#(number)))?\s*\)?)?\s*\)"#,
            #"Math\(\s*(\#(string))\s*\)"#,
            #"(?:RadioGroup|SegmentedControl)\(\s*(\#(key))\s*,\s*(\#(array))(?:\s*,\s*(\#(string)|true|false))?\s*\)"#,
            #"Table\(\s*(\#(array))\s*,\s*(\[\s*\#(array)(?:\s*,\s*\#(array))*\s*\])\s*\)"#,
            #"Chart\(\s*(\#(key)|\#(string))\s*,\s*(\#(array))\s*,\s*(\#(string))\s*,\s*(\#(array))\s*\)"#,
            #"(\#(key))\s*=\s*(\#(string))"#,
            #"Divider\(\s*\)"#
        ]
        var output = TutorExercise()
        var ordered: [(Int, Control)] = []
        for (index, pattern) in patterns.enumerated() {
            guard let matcher = try? NSRegularExpression(pattern: pattern) else { return nil }
            for match in matcher.matches(in: code, range: NSRange(location: 0, length: source.length)) {
                guard ordered.count < 24 else { return nil }
                func part(_ n: Int) -> String? {
                    let range = match.range(at: n)
                    return range.location == NSNotFound ? nil : source.substring(with: range)
                }
                func label(_ n: Int) -> String {
                    guard let value = part(n) else { return "" }
                    return (try? JSONDecoder().decode(String.self, from: Data(value.utf8))) ?? ""
                }
                func array(_ n: Int) -> [Any]? {
                    guard let text = part(n) else { return nil }
                    return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [Any]
                }
                let first = match.numberOfRanges > 1 ? (part(1) ?? "") : ""
                let control: Control
                switch index {
                case 0:
                    let value = part(2) ?? ""
                    let number = Double(value) ?? (value == "true" ? 1 : 0)
                    if number.isFinite { output.values[first] = number }
                    continue
                case 1: control = .card(label(1), label(2), label(3))
                case 2:
                    guard let low = Double(part(2) ?? ""), let high = Double(part(3) ?? ""), let step = Double(part(4) ?? ""),
                          low >= -1e6, high <= 1e6, low < high, step > 0, step <= high - low,
                          (high - low) / step <= 100_000 else { return nil }
                    control = .slider(first, low...high, step, label(5))
                case 3: control = .check(first, label(2))
                case 4: control = .label(label(1), part(2), part(3), part(4))
                case 5: control = .math(label(1))
                case 6:
                    guard let options = array(2) as? [String], (2...12).contains(options.count),
                          Set(options).count == options.count else { return nil }
                    control = .choices(first, options, label(3))
                case 7:
                    guard let headings = array(1) as? [String], (1...12).contains(headings.count),
                          let data = array(2) as? [[Any]], (1...60).contains(data.count),
                          data.allSatisfy({ $0.count == headings.count }),
                          let rows = try? data.map({ try $0.map { try Tutor.cell($0) } }) else { return nil }
                    control = .table([headings] + rows)
                case 8:
                    guard let rows = array(2) as? [TutorJSON], (1...100).contains(rows.count),
                          let fields = array(4) as? [String], (1...6).contains(fields.count) else { return nil }
                    var data: [Datum] = []
                    for row in rows {
                        guard let x = try? Tutor.cell(row[label(3)]) else { return nil }
                        for field in fields {
                            guard let y = row[field] as? Double, y.isFinite, abs(y) < 1e12 else { return nil }
                            data.append(Datum(id: data.count, x: x, series: field, value: y))
                        }
                    }
                    control = .chart(first.hasPrefix("$") ? first : label(1), data)
                case 9:
                    output.initial[first] = label(2)
                    continue
                default: control = .divider
                }
                ordered.append((match.range.location, control))
            }
        }
        output.controls = ordered.sorted { $0.0 < $1.0 }.map { $0.1 }
        return ordered.isEmpty ? nil : output
    }

    static func calculate(_ left: Double, _ operation: String?, _ right: Double) -> Double? {
        let value: Double
        switch operation {
        case "*": value = left * right
        case "+": value = left + right
        case "-": value = left - right
        case "/": value = left / right
        default: value = left
        }
        return value.isFinite ? value : nil
    }
}

private struct TutorPlayground: View {
    let exercise: TutorExercise
    @State private var answers: [String: Double] = [:]
    @State private var flipped = Set<Int>()
    @State private var selected: [String: String] = [:]
    private func value(_ key: String) -> Double { answers[key] ?? exercise.values[key] ?? Double(key) ?? 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(exercise.controls.indices, id: \.self) { index in
                control(exercise.controls[index], at: index)
            }
        }
        .padding().background(.thinMaterial, in: RoundedRectangle(cornerRadius: 18))
    }

    @ViewBuilder
    private func control(_ control: TutorExercise.Control, at index: Int) -> some View {
        switch control {
        case let .card(question, answer, hint):
            Button {
                withAnimation(.snappy) { if flipped.contains(index) { flipped.remove(index) } else { flipped.insert(index) } }
            } label: {
                VStack(spacing: 10) {
                    TutorRichText(source: flipped.contains(index) ? answer : question, size: 21)
                    Label(hint.isEmpty ? String(localized: "点按翻面") : hint, systemImage: "arrow.triangle.2.circlepath").font(.caption)
                }.frame(maxWidth: .infinity, minHeight: 105)
            }
        case let .slider(name, range, step, title):
            let current = min(range.upperBound, max(value(name), range.lowerBound))
            LabeledContent(title, value: current.formatted())
            Slider(value: Binding(get: { current }, set: { answers[name] = $0 }), in: range, step: step)
                .accessibilityLabel(title)
        case let .check(name, title):
            Toggle(title, isOn: Binding(get: { value(name) != 0 }, set: { answers[name] = $0 ? 1 : 0 }))
        case let .label(title, key, op, operand):
            if let key {
                let result = TutorExercise.calculate(value(key), op, value(operand ?? "0"))
                Text(title + (result?.formatted() ?? "—")).monospacedDigit()
            } else { Text(title) }
        case let .math(equation): TutorRichText(source: "$" + equation + "$")
        case let .choices(key, options, title):
            let value = selected[key] ?? exercise.initial[key] ?? options.first ?? ""
            let binding = Binding<String>(get: { value }, set: { selected[key] = $0 })
            let picker = Picker(title, selection: binding) {
                ForEach(options, id: \.self) { option in Text(option).tag(option) }
            }
            if options.count <= 4 { picker.pickerStyle(.segmented) } else { picker.pickerStyle(.menu) }
        case let .table(rows):
            ScrollView(.horizontal) {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                    ForEach(rows.indices, id: \.self) { i in
                        GridRow {
                            ForEach(rows[i].indices, id: \.self) { j in
                                Text(verbatim: rows[i][j]).fontWeight(i == 0 ? .semibold : .regular)
                            }
                        }
                        if i == 0 { Divider() }
                    }
                }
            }
        case let .chart(key, data):
            TutorChart(type: selected[key] ?? exercise.initial[key] ?? key, data: data)
        case .divider: Divider()
        }
    }
}

private struct TutorChart: View {
    let type: String
    let data: [TutorExercise.Datum]

    var body: some View {
        Chart(data) { row in
            switch type {
            case "pie", "donut":
                SectorMark(angle: .value("Value", max(0, row.value)), innerRadius: .ratio(type == "pie" ? 0 : 0.52))
                    .foregroundStyle(by: .value("Category", row.x))
            case "scatter":
                PointMark(x: .value("X", row.x), y: .value("Value", row.value))
                    .foregroundStyle(by: .value("Series", row.series))
            case "area":
                AreaMark(x: .value("X", row.x), y: .value("Value", row.value))
                    .foregroundStyle(by: .value("Series", row.series))
            case "line":
                LineMark(x: .value("X", row.x), y: .value("Value", row.value))
                    .foregroundStyle(by: .value("Series", row.series))
            default:
                BarMark(x: .value("X", row.x), y: .value("Value", row.value))
                    .foregroundStyle(by: .value("Series", row.series))
                    .position(by: .value("Series", row.series))
            }
        }
        .frame(height: 210)
    }
}

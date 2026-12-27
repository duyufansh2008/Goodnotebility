import SwiftUI
import Charts

struct TutorAnswer: View {
    let text: String

    nonisolated static func split(_ text: String) -> (body: String, code: String?) {
        guard let start = text.range(of: #"```openui[ \t]*\r?\n"#, options: [.regularExpression, .caseInsensitive]),
              let end = text.range(of: "```", range: start.upperBound..<text.endIndex) else { return (text, nil) }
        let body = String(text[..<start.lowerBound]) + String(text[end.upperBound...])
        return (body.tutorTrim, String(text[start.upperBound..<end.lowerBound]))
    }

    var body: some View {
        let parts = Self.split(text)
        if !parts.body.isEmpty { TutorMarkdown(source: parts.body) }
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
        case expression(String, String, String)
        case heading(String)
        case badge(String)
        case spacer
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

    static func evaluate(_ expression: String, values: [String: Double]) -> Double? {
        guard expression.utf8.count <= 220, let pattern = try? NSRegularExpression(pattern: #"\$[A-Za-z_][A-Za-z0-9_]*"#)
        else { return nil }
        let output = NSMutableString(string: expression)
        let matches = pattern.matches(in: expression, range: NSRange(location: 0, length: output.length))
        for match in matches.reversed() {
            let name = output.substring(with: match.range)
            guard let number = values[name], number.isFinite, abs(number) <= 1e9 else { return nil }
            let literal = String(format: "%.12f", locale: Locale(identifier: "en_US_POSIX"), number)
            output.replaceCharacters(in: match.range, with: "(" + literal + ")")
        }
        return SheetFormula.arithmetic(output as String)
    }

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
            #"Divider\(\s*\)"#,
            #"(?:Text|Label)\(\s*(\#(string))\s*\+\s*([\d\sA-Za-z_$+*/%.^()-]{1,220}?)(?:\s*\+\s*(\#(string)))?\s*\)(?=\s*(?:[,\]\)]|$|\n))"#,
            #"Spacer\(\s*\)"#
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
                case 4:
                    if part(2) == nil, part(0)?.hasPrefix("Title(") == true { control = .heading(label(1)) }
                    else if part(2) == nil, part(0)?.hasPrefix("Badge(") == true { control = .badge(label(1)) }
                    else { control = .label(label(1), part(2), part(3), part(4)) }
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
                case 10: control = .divider
                case 11:
                    guard let expression = part(2), !expression.isEmpty else { continue }
                    // The simpler label matcher may have consumed only a prefix.
                    // Keep it when both match the complete arithmetic expression.
                    let existing = ordered.firstIndex(where: { $0.0 == match.range.location })
                    if let existing {
                        if part(3) == nil && expression.filter({ "+-*/^".contains($0) }).count < 2 { continue }
                        ordered.remove(at: existing)
                    }
                    control = .expression(label(1), expression, label(3))
                case 12: control = .spacer
                default: return nil
                }
                ordered.append((match.range.location, control))
            }
        }
        output.controls = ordered.sorted { $0.0 < $1.0 }.map { $0.1 }
        for control in output.controls {
            if case .slider(let key, let range, _, _) = control {
                output.values[key] = min(range.upperBound, max(range.lowerBound, output.values[key] ?? range.lowerBound))
            }
        }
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

struct TutorPlayground: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
                withAnimation(reduceMotion ? nil : .snappy) {
                    if flipped.contains(index) { flipped.remove(index) } else { flipped.insert(index) }
                }
            } label: {
                VStack(spacing: 10) {
                    TutorRichText(source: flipped.contains(index) ? answer : question, size: 21)
                    Label(hint.isEmpty ? String(localized: "点按翻面", table: "Assistant") : hint, systemImage: "arrow.triangle.2.circlepath").font(.caption)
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
        case let .heading(title): TutorRichText(source: "## " + title, size: 18)
        case let .badge(title):
            Text(title).font(.caption.bold()).padding(.horizontal, 10).padding(.vertical, 5)
                .background(Color.accentColor.opacity(0.14), in: Capsule())
        case let .expression(title, expression, suffix):
            let result = TutorExercise.evaluate(expression, values: exercise.values.merging(answers) { _, new in new })
            Text(title + (result?.formatted() ?? "—") + suffix).monospacedDigit()
        case .spacer: Color.clear.frame(height: 8)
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

struct TutorMarkdown: View {
    let source: String
    var streaming = false

    enum Part: Equatable {
        case paragraph(String)
        case table([[String]])
        case code(String)
    }

    // Keep the full reply for continuation and final interactive cards. Only
    // the display copy waits for complete citations, formulas and table rows.
    nonisolated static func preview(_ source: String) -> String {
        var text = source
        let fence = String(repeating: "\u{60}", count: 3)
        if let open = text.range(of: fence + "openui", options: .caseInsensitive) {
            let end = text.range(of: fence, range: open.upperBound..<text.endIndex)?.upperBound ?? text.endIndex
            text.removeSubrange(open.lowerBound..<end)
        }
        if let start = text.range(of: "[[", options: .backwards) {
            let tail = text[start.lowerBound...]
            if "[[cite:".hasPrefix(tail) || "[[row:".hasPrefix(tail) ||
                ((tail.hasPrefix("[[cite:") || tail.hasPrefix("[[row:")) && !tail.contains("]]")) {
                text.removeSubrange(start.lowerBound...)
            }
        }
        // Keep ordinary currency amounts visible while waiting for TeX delimiters.
        for (open, close) in [("$$", "$$"), ("\\[", "\\]"), ("\\(", "\\)")] {
            guard let start = text.range(of: open, options: .backwards) else { continue }
            let unfinished = open == close
                ? text.components(separatedBy: open).count.isMultiple(of: 2)
                : !text[start.upperBound...].contains(close)
            if unfinished { text.removeSubrange(start.lowerBound...) }
        }
        if let start = text.lastIndex(of: "$") {
            let rest = text[text.index(after: start)...]
            if rest.hasPrefix("\\") && !rest.contains("\n") { text.removeSubrange(start...) }
        }
        return text
    }

    nonisolated static func parts(_ input: String, streaming: Bool = false) -> [Part] {
        let fence = String(repeating: "\u{60}", count: 3)
        guard input.contains("|") || input.contains(fence) else { return [.paragraph(input)] }
        var lines = input.components(separatedBy: "\n")
        if streaming, let tail = lines.last?.tutorTrim, tail.hasPrefix("|"),
           tail == "|" || !tail.hasSuffix("|") {
            lines.removeLast()
        }
        var result: [Part] = [], body: [String] = []
        var index = 0
        func flush() {
            let value = body.joined(separator: "\n").tutorTrim
            if !value.isEmpty { result.append(.paragraph(value)) }
            body.removeAll(keepingCapacity: true)
        }
        func cells(_ line: String) -> [String]? {
            var raw = line.tutorTrim
            guard raw.contains("|"), raw.utf16.count <= 4096 else { return nil }
            if raw.hasPrefix("|") { raw.removeFirst() }
            if raw.hasSuffix("|") { raw.removeLast() }
            var values = [String](), value = "", escaped = false
            for ch in raw {
                if escaped { value += ch == "|" ? "|" : "\\" + String(ch); escaped = false }
                else if ch == "\\" { escaped = true }
                else if ch == "|" { values.append(value.tutorTrim); value = "" }
                else { value.append(ch) }
            }
            if escaped { value.append("\\") }
            values.append(value.tutorTrim)
            guard (1...12).contains(values.count), values.allSatisfy({ $0.utf16.count <= 240 }) else { return nil }
            return values
        }
        while index < lines.count {
            if result.count >= 64 {
                body.append(contentsOf: lines[index...])
                break
            }
            let line = lines[index]
            if streaming, line.tutorTrim.hasPrefix("|"),
               index == lines.count - 1 || (index == lines.count - 2 && lines.last == "") { break }
            if line.tutorTrim.hasPrefix(fence),
               let end = lines[(index+1)...].firstIndex(where: { $0.tutorTrim == fence }) {
                flush()
                result.append(.code(lines[(index+1)..<end].joined(separator: "\n")))
                index = end + 1
            } else if streaming, line.tutorTrim.hasPrefix(fence) {
                flush()
                result.append(.code(lines[(index+1)...].joined(separator: "\n")))
                break
            } else if index + 1 < lines.count, let headings = cells(line),
                      let divider = cells(lines[index+1]), headings.count == divider.count,
                      divider.allSatisfy({ $0.range(of: #"^:?-{3,}:?$"#, options: .regularExpression) != nil }) {
                flush()
                var rows = [headings]
                index += 2
                while index < lines.count, rows.count < 60, let data = cells(lines[index]), data.count == headings.count {
                    rows.append(data)
                    index += 1
                }
                result.append(.table(rows))
            } else if streaming, index + 2 == lines.count, line.tutorTrim.hasPrefix("|"),
                      lines[index + 1].allSatisfy({ "|-: \t".contains($0) }) {
                // A divider like |---| can still be the first cell of three.
                break
            } else { body.append(line); index += 1 }
        }
        flush()
        return result
    }

    var body: some View {
        let entries = Self.parts(streaming ? Self.preview(source) : source, streaming: streaming)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(entries.indices, id: \.self) { index in
                switch entries[index] {
                case .paragraph(let text): TutorRichText(source:text,live:streaming)
                case .table(let rows):
                    ScrollView(.horizontal) {
                        Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                            ForEach(rows.indices, id: \.self) { row in
                                GridRow {
                                    ForEach(rows[row].indices, id: \.self) { column in
                                        TutorRichText(source: rows[row][column], size: row == 0 ? 15 : 14)
                                            .frame(width: 126, alignment: .leading).padding(8)
                                    }
                                }.background(Color.primary.opacity(row == 0 ? 0.10 : (row.isMultiple(of: 2) ? 0.04 : 0)))
                            }
                        }.clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                case .code(let code):
                    ScrollView(.horizontal) {
                        Text(verbatim: code).textSelection(.enabled).font(.system(.footnote, design: .monospaced)).padding(12)
                    }.background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                }
            }
        }
    }
}

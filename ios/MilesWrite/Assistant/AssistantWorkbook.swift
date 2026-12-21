import Foundation
import ZIPFoundation

enum TutorWorkbook {
    /// Stream the existing CSV dialect into an unpublished sibling. Quotes can split
    /// across chunks: the output is UTF-8 bytes, not independently decoded strings.
    static func writeCSV(_ rows: [[String]], to url: URL) throws {
        let fm = FileManager.default
        let stage = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".partial")
        try Task.checkCancellation()
        try Data().write(to: stage, options: [.withoutOverwriting, .completeFileProtectionUnlessOpen])
        defer { try? fm.removeItem(at: stage) }
        let handle = try FileHandle(forWritingTo: stage)
        do {
            let capacity = 64 * 1024
            var buffer: [UInt8] = [0xef, 0xbb, 0xbf] // UTF-8 BOM
            buffer.reserveCapacity(capacity + 8)
            func flush() throws {
                try Task.checkCancellation()
                if !buffer.isEmpty {
                    try handle.write(contentsOf: Data(buffer))
                    buffer.removeAll(keepingCapacity: true)
                }
            }
            for (r, row) in rows.enumerated() {
                try Task.checkCancellation()
                if r != 0 { buffer.append(contentsOf: [13, 10]) }
                for (c, cell) in row.enumerated() {
                    if c != 0 { buffer.append(44) }
                    buffer.append(34)
                    // Preserve the existing finite-number exception and injection guard.
                    if Double(cell)?.isFinite != true && cell.tutorTrim.first.map({ "=+-@".contains($0) }) == true {
                        buffer.append(39)
                    }
                    // Preserve Foundation's quote-replacement semantics (including Unicode).
                    // Plain cells use the original string; only one escaped cell is live at once.
                    let escaped = cell.utf8.contains(34) ? cell.replacingOccurrences(of: "\"", with: "\"\"") : cell
                    for byte in escaped.utf8 {
                        buffer.append(byte)
                        if buffer.count >= capacity { try flush() }
                    }
                    buffer.append(34)
                    if buffer.count >= capacity { try flush() }
                }
            }
            try flush()
            try handle.synchronize()
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }
        try Task.checkCancellation()
        try fm.moveItem(at: stage, to: url)
    }

    static func xml(_ text: String) -> String {
        String(text.unicodeScalars.filter { $0.value >= 32 || [9, 10, 13].contains($0.value) })
            .replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    static func write(_ block: BoardBlock, excel: Bool) throws -> URL {
        guard block.kind == .sheet, !block.rows.isEmpty, block.rows.count <= 60,
              block.rows.allSatisfy({ !$0.isEmpty && $0.count <= 12 }) else { throw TutorError("表格数据无效", table: "Assistant") }
        var block = block
        SheetFormula.recalculate(&block)
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        // The UUID directory must be newly owned before error cleanup can remove it.
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let stem = (block.title as NSString).deletingPathExtension.replacingOccurrences(of: #"[/\\:*?"<>|\x00-\x1f]"#, with: "_", options: .regularExpression)
        let safe = stem.isEmpty ? "Goodnotebility" : stem.tutorLimit(56)
        let url = directory.appendingPathComponent(safe + (excel ? ".xlsx" : ".csv"))
        guard excel else {
            do {
                try writeCSV(block.rows, to: url)
            } catch {
                try? FileManager.default.removeItem(at: directory)
                throw error
            }
            return url
        }
        let archive = try Archive(url: url, accessMode: .create)
        func add(_ path: String, _ xml: String) throws {
            let data = Data(xml.utf8)
            try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count), compressionMethod: .deflate) { position, size in
                let start = Int(position)
                return data.subdata(in: start..<min(data.count, start + size))
            }
        }
        let ns = "http://schemas.openxmlformats.org"
        let spreadsheet = "\(ns)/spreadsheetml/2006/main"
        let relationship = "\(ns)/officeDocument/2006/relationships"
        func rel(_ type: String, _ path: String) -> String {
            #"<Relationships xmlns="\#(ns)/package/2006/relationships"><Relationship Id="rId1" Type="\#(relationship)/\#(type)" Target="\#(path)"/></Relationships>"#
        }
        try add("[Content_Types].xml", #"<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/></Types>"#)
        try add("_rels/.rels", rel("officeDocument", "xl/workbook.xml"))
        try add("xl/_rels/workbook.xml.rels", rel("worksheet", "worksheets/sheet1.xml"))
        try add("xl/workbook.xml", #"<workbook xmlns="\#(spreadsheet)" xmlns:r="\#(relationship)"><sheets><sheet name="Goodnotebility" sheetId="1" r:id="rId1"/></sheets></workbook>"#)
        var content = #"<worksheet xmlns="\#(spreadsheet)"><sheetData>"#
        for (r, row) in block.rows.enumerated() {
            content += #"<row r="\#(r + 1)">"#
            for (c, value) in row.enumerated() {
                let ref = "\(UnicodeScalar(65 + c)!)\(r + 1)"
                let position = r * 12 + c
                if let formula = block.formulaCells?[position], let number = block.numberCells?[position], number.isFinite {
                    // Only successfully parsed, recalculated expressions reach a real XLSX formula.
                    content += #"<c r="\#(ref)"><f>\#(xml(String(formula.dropFirst())))</f><v>\#(xml(value))</v></c>"#
                } else if let typed = block.numberCells, let number = typed[position], Double(value) == number, number.isFinite {
                    content += #"<c r="\#(ref)"><v>\#(xml(value))</v></c>"#
                } else if block.numberCells == nil, let number = Double(value), number.isFinite, value.range(of: #"^-?(0|[1-9]\d{0,13})(\.\d+)?$"#, options: .regularExpression) != nil {
                    content += #"<c r="\#(ref)"><v>\#(xml(value))</v></c>"#
                } else {
                    content += #"<c r="\#(ref)" t="inlineStr"><is><t xml:space="preserve">\#(xml(value))</t></is></c>"#
                }
            }
            content += "</row>"
        }
        try add("xl/worksheets/sheet1.xml", content + "</sheetData></worksheet>")
        return url
    }
}

/// Local, side-effect-free spreadsheet expressions. There is no scripting engine,
/// named range lookup, cross-sheet access, URL, string literal or command execution.
enum SheetFormula {
    enum Failure: String, Error {
        case invalid = "#VALUE!", zero = "#DIV/0!", cycle = "#CYCLE!", ref = "#REF!", limit = "#NUM!"
    }

    private final class Evaluation {
        let rows: [[String]]
        let numbers: [Int: Double]?
        let formulas: [Int: String]
        private var active = Set<Int>()
        private var results: [Int: Result<Double, Failure>] = [:]
        private var steps = 120_000

        init(_ block: BoardBlock) {
            rows = block.rows
            numbers = block.numberCells
            formulas = block.formulaCells ?? [:]
        }

        func value(_ index: Int, range: Bool = false) throws -> Double? {
            steps -= 1
            guard steps >= 0, active.count < 48 else { throw Failure.limit }
            let row = index / 12, column = index % 12
            guard (0..<720).contains(index), rows.indices.contains(row), rows[row].indices.contains(column)
            else { throw Failure.ref }
            if let cached = results[index] { return try cached.get() }
            guard let formula = formulas[index] else {
                if range, let numbers { return numbers[index] }
                let text = rows[row][column].tutorTrim
                if text.isEmpty { return range ? nil : 0 }
                guard let value = Double(text), value.isFinite else {
                    if range { return nil }
                    throw Failure.invalid
                }
                return value
            }
            guard active.insert(index).inserted else { throw Failure.cycle }
            defer { active.remove(index) }
            do {
                var parser = try Parser(formula, evaluator: self)
                let value = try parser.read()
                results[index] = .success(value)
                return value
            } catch {
                let reason = error as? Failure ?? .invalid
                results[index] = .failure(reason)
                throw reason
            }
        }
    }

    private struct Parser {
        let tokens: [UInt8]
        let evaluator: Evaluation
        var index = 0
        var current: UInt8 { index < tokens.count ? tokens[index] : 0 }

        // Spreadsheet formulas keep their existing unary and left-associative power rules.
        let graph: Bool

        init(_ text: String, evaluator: Evaluation, graph: Bool = false) throws {
            self.graph = graph
            guard text.first == "=", (2...240).contains(text.utf8.count),
                  text.utf8.allSatisfy({ (32...126).contains($0) }) else { throw Failure.invalid }
            tokens = Array(text.dropFirst().uppercased().utf8)
            self.evaluator = evaluator
        }

        mutating func spaces() { while current == 32 { index += 1 } }
        mutating func take(_ symbol: UInt8) -> Bool {
            spaces()
            guard current == symbol else { return false }
            index += 1
            return true
        }

        mutating func read() throws -> Double {
            let result = try expression(0, 0)
            spaces()
            guard index == tokens.count, result.isFinite else { throw Failure.invalid }
            return result
        }

        mutating func expression(_ precedence: Int, _ depth: Int) throws -> Double {
            guard depth < 24 else { throw Failure.limit }
            var value: Double
            if take(45) { value = try -expression(graph ? 3 : 4, depth + 1) }
            else if take(43) { value = try expression(graph ? 3 : 4, depth + 1) }
            else if take(40) {
                value = try expression(0, depth + 1)
                guard take(41) else { throw Failure.invalid }
            } else if (48...57).contains(current) || current == 46 {
                let first = index
                while (48...57).contains(current) || current == 46 { index += 1 }
                guard let number = Double(String(decoding: tokens[first..<index], as: UTF8.self)), number.isFinite
                else { throw Failure.invalid }
                value = number
            } else if let address = try reference() {
                value = try evaluator.value(address) ?? 0
            } else {
                value = try function(depth + 1)
            }
            if take(37) { value /= 100 }
            while true {
                spaces()
                let op = current
                let rank: Int
                switch op {
                case 43, 45: rank = 1
                case 42, 47: rank = 2
                case 94: rank = 3
                default: return value
                }
                guard rank >= precedence else { return value }
                index += 1
                let rhs = try expression(graph && op == 94 ? rank : rank + 1, depth + 1)
                switch op {
                case 43: value += rhs
                case 45: value -= rhs
                case 42: value *= rhs
                case 47:
                    guard rhs != 0 else { throw Failure.zero }
                    value /= rhs
                default: value = pow(value, rhs)
                }
                guard value.isFinite else { throw Failure.limit }
            }
        }

        mutating func reference() throws -> Int? {
            let start = index
            _ = take(36)
            guard (65...76).contains(current) else { index = start; return nil }
            let column = Int(current - 65)
            index += 1
            if current == 36 { index += 1 }
            let first = index
            while (48...57).contains(current) { index += 1 }
            guard first != index else { index = start; return nil }
            guard let row = Int(String(decoding: tokens[first..<index], as: UTF8.self)), (1...60).contains(row)
            else { throw Failure.ref }
            return (row - 1) * 12 + column
        }

        mutating func function(_ depth: Int) throws -> Double {
            let start = index
            while (65...90).contains(current) { index += 1 }
            let name = String(decoding: tokens[start..<index], as: UTF8.self)
            guard ["SUM", "AVERAGE", "COUNT", "MIN", "MAX", "ABS", "ROUND", "SQRT", "PRODUCT"].contains(name),
                  take(40) else { throw Failure.invalid }
            var values: [Double] = []
            repeat {
                let start = index
                if let first = try reference(), take(58) {
                    guard let last = try reference() else { throw Failure.ref }
                    let r1 = first / 12, r2 = last / 12, c1 = first % 12, c2 = last % 12
                    for row in min(r1, r2)...max(r1, r2) {
                        for column in min(c1, c2)...max(c1, c2) {
                            if let number = try evaluator.value(row * 12 + column, range: true) { values.append(number) }
                        }
                    }
                } else {
                    index = start
                    values.append(try expression(0, depth))
                }
                guard values.count <= 1440 else { throw Failure.limit }
            } while take(44)
            guard take(41) else { throw Failure.invalid }
            let result: Double
            switch name {
            case "SUM": result = values.reduce(0, +)
            case "AVERAGE":
                guard !values.isEmpty else { throw Failure.zero }
                result = values.reduce(0, +) / Double(values.count)
            case "MIN": result = values.min() ?? 0
            case "MAX": result = values.max() ?? 0
            case "COUNT": result = Double(values.count)
            case "PRODUCT": result = values.isEmpty ? 0 : values.reduce(1, *)
            case "ABS" where values.count == 1: result = abs(values[0])
            case "SQRT" where values.count == 1: result = sqrt(values[0])
            case "ROUND" where values.count == 2 && abs(values[1]) <= 12:
                let unit = pow(10, values[1].rounded(.towardZero))
                result = (values[0] * unit).rounded() / unit
            default: throw Failure.invalid
            }
            guard result.isFinite else { throw Failure.limit }
            return result
        }
    }

    static func curveValue(_ expression: String) -> Double? {
        guard expression.utf8.count <= 238 else { return nil }
        var parser = try? Parser("=" + expression, evaluator: Evaluation(BoardBlock(kind: .sheet)), graph: true)
        return try? parser?.read()
    }

    static func arithmetic(_ source: String) -> Double? {
        guard source.utf8.count <= 238,
              source.utf8.allSatisfy({ (48...57).contains($0) || [32, 37, 40, 41, 42, 43, 45, 46, 47, 94].contains($0) })
        else { return nil }
        var parser = try? Parser("=" + source, evaluator: Evaluation(BoardBlock(kind: .sheet)))
        return try? parser?.read()
    }

    static func recalculate(_ block: inout BoardBlock) {
        guard block.kind == .sheet else { return }
        let rows = block.rows
        func valid(_ index: Int) -> Bool {
            (0..<720).contains(index) && rows.indices.contains(index / 12) && rows[index / 12].indices.contains(index % 12)
        }
        block.formulaCells = block.formulaCells?.filter { valid($0.key) }
        block.numberCells = block.numberCells?.filter { valid($0.key) }
        guard let formulas = block.formulaCells, !formulas.isEmpty else { return }
        if block.numberCells == nil { block.numberCells = [:] }
        let engine = Evaluation(block)
        for index in formulas.keys.sorted() {
            do {
                let result = try engine.value(index) ?? 0
                block.rows[index / 12][index % 12] = String(format: "%.15g", locale: Locale(identifier: "en_US_POSIX"), result)
                block.numberCells?[index] = result
            } catch {
                block.rows[index / 12][index % 12] = (error as? Failure ?? .invalid).rawValue
                block.numberCells?[index] = nil
            }
        }
    }

    static func edit(_ text: String, row: Int, column: Int, block: inout BoardBlock) {
        guard row >= 0, row < 60, block.rows.indices.contains(row), (0..<12).contains(column) else { return }
        while block.rows[row].count <= column { block.rows[row].append("") }
        let index = row * 12 + column
        if block.numberCells == nil {
            var numbers = [Int: Double]()
            for (r, values) in block.rows.enumerated() {
                for (c, cell) in values.enumerated() {
                    if cell.range(of: #"^-?(0|[1-9]\d{0,13})(\.\d+)?$"#, options: .regularExpression) != nil,
                       let number = Double(cell), number.isFinite { numbers[r * 12 + c] = number }
                }
            }
            block.numberCells = numbers
        }
        let entry = text.tutorLimit(240)
        block.rows[row][column] = entry
        if entry.hasPrefix("=") {
            if block.formulaCells == nil { block.formulaCells = [:] }
            block.formulaCells?[index] = entry
        } else {
            block.formulaCells?[index] = nil
            let numeric = entry.range(of: #"^-?(0|[1-9]\d{0,13})(\.\d+)?$"#, options: .regularExpression) != nil
            if block.numberCells == nil { block.numberCells = [:] }
            block.numberCells?[index] = numeric ? Double(entry) : nil
        }
        recalculate(&block)
    }
}

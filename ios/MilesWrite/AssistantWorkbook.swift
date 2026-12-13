import Foundation
import ZIPFoundation

enum TutorWorkbook {
    // Never let model- or file-supplied strings turn into formulas when opened externally.
    static func csv(_ rows: [[String]]) -> String {
        let lines = rows.map { row in
            row.map { cell -> String in
                let numeric = Double(cell)?.isFinite == true
                let value = !numeric && cell.tutorTrim.first.map({ "=+-@".contains($0) }) == true ? "'" + cell : cell
                return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            }.joined(separator: ",")
        }
        return "\u{feff}" + lines.joined(separator: "\r\n")
    }

    static func xml(_ text: String) -> String {
        String(text.unicodeScalars.filter { $0.value >= 32 || [9, 10, 13].contains($0.value) })
            .replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    static func write(_ block: BoardBlock, excel: Bool) throws -> URL {
        guard block.kind == .sheet, !block.rows.isEmpty, block.rows.count <= 60,
              block.rows.allSatisfy({ !$0.isEmpty && $0.count <= 12 }) else { throw TutorError("表格数据无效") }
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stem = (block.title as NSString).deletingPathExtension.replacingOccurrences(of: #"[/\\:*?"<>|\x00-\x1f]"#, with: "_", options: .regularExpression)
        let safe = stem.isEmpty ? "Miles Write" : stem.tutorLimit(56)
        let url = directory.appendingPathComponent(safe + (excel ? ".xlsx" : ".csv"))
        guard excel else {
            try csv(block.rows).write(to: url, atomically: true, encoding: .utf8)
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
        try add("xl/workbook.xml", #"<workbook xmlns="\#(spreadsheet)" xmlns:r="\#(relationship)"><sheets><sheet name="Miles Write" sheetId="1" r:id="rId1"/></sheets></workbook>"#)
        var content = #"<worksheet xmlns="\#(spreadsheet)"><sheetData>"#
        for (r, row) in block.rows.enumerated() {
            content += #"<row r="\#(r + 1)">"#
            for (c, value) in row.enumerated() {
                let ref = "\(UnicodeScalar(65 + c)!)\(r + 1)"
                if let typed = block.numberCells, let number = typed[r * 12 + c], Double(value) == number, number.isFinite {
                    content += #"<c r="\#(ref)"><v>\#(number)</v></c>"#
                } else if block.numberCells == nil, let number = Double(value), number.isFinite, value.range(of: #"^-?(0|[1-9]\d{0,13})(\.\d+)?$"#, options: .regularExpression) != nil {
                    content += #"<c r="\#(ref)"><v>\#(number)</v></c>"#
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

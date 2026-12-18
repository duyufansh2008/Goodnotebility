import Foundation
import UIKit
import CoreText
import ZIPFoundation

/// Read entries directly from the archive. Never extract a document's paths to disk.
struct DocumentPackage {
    private let archive: Archive
    private var files: [String: Entry] = [:]

    init(_ data: Data) throws {
        try Task.checkCancellation()
        archive = try Archive(data: data, accessMode: .read)
        var remaining: UInt64 = 192 * 1024 * 1024
        for (index, entry) in archive.enumerated() {
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            guard index < 20_000, entry.uncompressedSize <= remaining else { throw DocumentError.large }
            remaining -= entry.uncompressedSize
            if entry.type == .directory { continue }
            let path = entry.path
            guard entry.type == .file, !path.hasPrefix("/"), !path.contains("\\"),
                  !path.split(separator: "/").contains(".."), files[path] == nil else { throw DocumentError.invalid }
            files[path] = entry
        }
    }

    var paths: [String] { Array(files.keys) }

    func read(_ path: String, limit: Int = 8 * 1024 * 1024) throws -> Data {
        guard let entry = files[path] else { throw DocumentError.invalid }
        guard entry.uncompressedSize <= UInt64(limit) else { throw DocumentError.large }
        var bytes = Data()
        let checksum = try archive.extract(entry) { chunk in
            try Task.checkCancellation()
            guard chunk.count <= limit - bytes.count else { throw DocumentError.large }
            bytes.append(chunk)
        }
        guard bytes.count == Int(entry.uncompressedSize), entry.checksum == checksum else { throw DocumentError.invalid }
        return bytes
    }

    func validateOffice(slides: Bool) throws {
        let root = slides ? "ppt/presentation.xml" : "word/document.xml"
        guard files[root] != nil else { throw DocumentError.invalid }
        if slides && files.keys.filter({ $0.hasPrefix("ppt/slides/slide") && $0.hasSuffix(".xml") }).count > 120 {
            throw DocumentError.slides
        }
    }

    private func xml(_ path: String, visit: @escaping (DocumentXML.Event) throws -> Void) throws {
        let data = try read(path)
        let utf16 = data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff])
        guard var source = String(data: data, encoding: utf16 ? .utf16 : .utf8),
              !source.localizedCaseInsensitiveContains("<!ENTITY") else { throw DocumentError.invalid }
        source = source.replacingOccurrences(of: #"<\?xml\s[^?]*\?>|<!DOCTYPE[^>]*>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
        let parser = XMLParser(data: Data(source.utf8))
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        let listener = DocumentXML(visit)
        parser.delegate = listener
        guard parser.parse(), listener.failure == nil else { throw listener.failure ?? DocumentError.invalid }
    }

    private func relative(_ href: String?, to base: String) -> String? {
        guard let href, let source = URL(string: "https://local.invalid/")?.appendingPathComponent(base),
              let url = URL(string: href, relativeTo: source)?.absoluteURL, url.host == source.host,
              url.scheme == "https" else { return nil }
        return String(url.path.dropFirst())
    }

    // A presentation's visible order is defined by sldIdLst. The numeric
    // suffix of a slide file can predate reordering or deletion in PowerPoint.
    private func slidePaths() throws -> [String] {
        var ids = [String]()
        try xml("ppt/presentation.xml") { event in
            if case .start("sldId", let attrs) = event {
                guard ids.count < 120, let id = attrs["r:id"] ?? attrs["id"] else { throw DocumentError.slides }
                ids.append(id)
            }
        }
        var targets = [String: String]()
        try xml("ppt/_rels/presentation.xml.rels") { event in
            if case .start("Relationship", let attrs) = event,
               let id = attrs["Id"], attrs["TargetMode"] != "External",
               let path = relative(attrs["Target"], to: "ppt/presentation.xml"),
               path.hasPrefix("ppt/slides/"), path.hasSuffix(".xml") {
                targets[id] = path
            }
        }
        guard !ids.isEmpty else { throw DocumentError.invalid }
        return try ids.map { id in
            guard let path = targets[id], files[path] != nil else { throw DocumentError.invalid }
            return path
        }
    }

    func officeText(slides: Bool) throws -> [String] {
        let paths = try slides ? slidePaths() : ["word/document.xml"]
        var result: [String] = []
        for path in paths {
            try Task.checkCancellation()
            var text = "", capture = false
            try xml(path) { event in
                switch event {
                case .start("t", _): capture = true
                case .text(let value) where capture: text += value
                case .end("t"): capture = false
                case .start("tab", _): text += "\t"
                case .start("br", let attrs):
                    if !slides && (attrs["w:type"] ?? attrs["type"]) == "page" {
                        guard result.count < 119 else { throw DocumentError.large }
                        result.append(text)
                        text = ""
                    } else { text += "\n" }
                case .end("p"): text += "\n"
                default: break
                }
            }
            result.append(text)
        }
        return result
    }

    func sheet() throws -> [[String]] { try workbook().rows }

    func workbook() throws -> BoardBlock {
        var shared: [String] = []
        var current = ""
        var capture = false
        if files["xl/sharedStrings.xml"] != nil {
            try xml("xl/sharedStrings.xml") { event in
                switch event {
                case .start("si", _): current = ""
                case .start("t", _): capture = true
                case .text(let value) where capture: current += value
                case .end("t"): capture = false
                case .end("si"): shared.append(current)
                default: break
                }
            }
        }
        var first: String?
        try xml("xl/workbook.xml") { event in
            if case .start("sheet", let attrs) = event, first == nil { first = attrs["r:id"] ?? attrs["id"] }
        }
        var path: String?
        try xml("xl/_rels/workbook.xml.rels") { event in
            if case .start("Relationship", let attrs) = event, let first, attrs["Id"] == first {
                path = relative(attrs["Target"], to: "xl/workbook.xml")
            }
        }
        guard let path, path.hasPrefix("xl/worksheets/") else { throw DocumentError.invalid }
        var rows: [[String]] = []
        var column = 0, row = 0
        var kind = "", formula = ""
        var readingFormula = false
        var formulas = [Int: String](), numbers = [Int: Double]()
        try xml(path) { event in
            switch event {
            case .start("row", let attrs):
                let index = Int(attrs["r"] ?? "") ?? (row + 1)
                guard index > row, index <= 60 else { throw DocumentError.spreadsheet }
                row = index
                while rows.count < row { rows.append([]) }
                column = 0
            case .start("c", let attrs):
                if let reference = attrs["r"] {
                    let letters = reference.utf8.prefix(while: { $0 >= 65 && $0 <= 90 })
                    guard letters.count == 1, let first = letters.first else { throw DocumentError.spreadsheet }
                    column = Int(first - 65)
                }
                guard row > 0, column < 12 else { throw DocumentError.spreadsheet }
                current = ""
                formula = ""
                kind = attrs["t"] ?? ""
            case .start("f", _): readingFormula = true
            case .end("f"): readingFormula = false
            case .text(let value) where readingFormula: formula += value
            case .start("v", _), .start("t", _): capture = true
            case .text(let value) where capture: current += value
            case .end("v"), .end("t"): capture = false
            case .end("c"):
                guard row > 0, column < 12 else { throw DocumentError.invalid }
                if kind == "s" {
                    guard let index = Int(current), shared.indices.contains(index) else { throw DocumentError.invalid }
                    current = shared[index]
                }
                guard current.utf16.count <= 240 else { throw DocumentError.spreadsheet }
                while rows[row-1].count <= column { rows[row-1].append("") }
                rows[row-1][column] = current
                let position = (row - 1) * 12 + column
                if !formula.isEmpty, formula.utf8.count < 240 { formulas[position] = "=" + formula }
                if (kind == "n" || kind.isEmpty), let number = Double(current), number.isFinite { numbers[position] = number }
                column += 1
            default: break
            }
        }
        guard let width = rows.map(\.count).max(), width > 0 else { throw DocumentError.invalid }
        let normalized = rows.map { $0 + Array(repeating: "", count: width - $0.count) }
        var result = BoardBlock(kind: .sheet, rows: normalized, numberCells: numbers, formulaCells: formulas)
        SheetFormula.recalculate(&result)
        // An unsupported XLSX expression remains a cached scalar. Never re-emit
        // an unrecognized expression into an executable formula cell.
        for index in formulas.keys where result.numberCells?[index] == nil {
            result.formulaCells?[index] = nil
            result.rows[index / 12][index % 12] = normalized[index / 12][index % 12]
            result.numberCells?[index] = numbers[index]
        }
        return result
    }

    /// Called in an `async let` owned by the reader's SwiftUI task. The reader
    /// needs chapter text, not the cover JPEG used when importing an EPUB.
    nonisolated static func readerChapters(_ data: Data) throws -> (pages: [String], chapters: [Int: String]) {
        let book = try DocumentPackage(data).book(includeCover: false)
        try Task.checkCancellation()
        return (book.pages, book.chapters)
    }

    func book(includeCover: Bool = true) throws -> (pages: [String], cover: Data?, chapters: [Int: String]) {
        var root: String?
        try xml("META-INF/container.xml") { event in
            if case .start("rootfile", let attrs) = event, root == nil { root = attrs["full-path"] }
        }
        guard let root else { throw DocumentError.invalid }
        var manifest: [String: String] = [:], chapters: [String] = [], coverID: String?
        try xml(root) { event in
            guard case .start(let tag, let attrs) = event else { return }
            if tag == "item", let id = attrs["id"] {
                manifest[id] = relative(attrs["href"], to: root)
                if attrs["properties"]?.contains("cover-image") == true { coverID = id }
            }
            if tag == "meta", attrs["name"] == "cover" { coverID = attrs["content"] }
            if tag == "itemref", let id = attrs["idref"] { chapters.append(id) }
        }
        var names: [Int: String] = [:]
        var cover = coverID.flatMap { manifest[$0] }
        var pages: [String] = [], visited = Set<String>(), length = 0
        func append(_ content: String) throws {
            try Task.checkCancellation()
            let cleaned = content.replacingOccurrences(of: "[ \t\r]+", with: " ", options: .regularExpression)
                .replacingOccurrences(of: " *\n *", with: "\n", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let chars = Array(cleaned.utf16)
            length += chars.count
            guard length <= 12_000_000 else { throw DocumentError.large }
            var start = 0
            while start < chars.count {
                try Task.checkCancellation()
                var end = min(start + 750, chars.count)
                if end < chars.count {
                    if let stop = chars[(start+481)...end].lastIndex(where: { [10, 32, 0x3002].contains($0) }) {
                        end = stop + 1
                    }
                    if (0xd800...0xdbff).contains(chars[end-1]) { end -= 1 }
                }
                pages.append(String(decoding: chars[start..<end], as: UTF16.self))
                start = end
            }
        }
        for id in chapters {
            try Task.checkCancellation()
            guard let path = manifest[id], visited.insert(path).inserted else { continue }
            let startPage = pages.count
            var skipped = 0, content = "", heading = "", headingLevel: String?
            let ignore: Set<String> = ["script","style","head","iframe","object","audio","video","noscript"]
            let lines: Set<String> = ["p","h1","h2","h3","h4","h5","h6","br","li","div","section","tr","blockquote"]
            try xml(path) { event in
                switch event {
                case .start(let tag, let attrs):
                    if ignore.contains(tag) { skipped += 1 }
                    guard skipped == 0 else { return }
                    if ["h1", "h2", "h3"].contains(tag), heading.isEmpty { headingLevel = tag }
                    if lines.contains(tag) { content += "\n" }
                    if ["img", "image"].contains(tag),
                       let picture = relative(attrs["src"] ?? attrs["href"] ?? attrs["xlink:href"], to: path),
                       files[picture] != nil {
                        try append(content)
                        content = ""
                        if cover == nil, pages.isEmpty { cover = picture }
                        if cover != picture || !pages.isEmpty { pages.append("\u{2}" + picture) }
                    }
                case .end(let tag):
                    if ignore.contains(tag) { skipped -= 1 }
                    if skipped == 0, lines.contains(tag) { content += "\n" }
                    if tag == headingLevel { headingLevel = nil }
                case .text(let value) where skipped == 0:
                    content += value
                    if headingLevel != nil && heading.utf16.count < 160 { heading += String(value.prefix(160)) }
                default: break
                }
                guard pages.count < 100_000 else { throw DocumentError.large }
            }
            try append(content)
            if pages.count > startPage {
                let line = pages[startPage].components(separatedBy: "\n").first ?? ""
                let title = heading.tutorTrim.isEmpty ? line.tutorTrim : heading.tutorTrim
                if !title.isEmpty && !title.hasPrefix("\u{2}") {
                    names[startPage] = title.tutorLimit(120)
                }
            }
        }
        if pages.isEmpty, let cover { pages.append("\u{2}" + cover) }
        guard !pages.isEmpty, pages.count < 100_000 else { throw DocumentError.invalid }
        guard includeCover else { return (pages, nil, names) }
        let thumbnail = cover.flatMap { try? read($0) }.flatMap { Documents.thumbnail($0, maxPixel: 1080) }
        return (pages, thumbnail?.jpegData(compressionQuality: 0.9), names)
    }
}

private final class DocumentXML: NSObject, XMLParserDelegate {
    enum Event {
        case start(String, [String: String]), text(String), end(String)
    }
    var failure: Error?
    private var depth = 0
    let visit: (Event) throws -> Void
    init(_ visit: @escaping (Event) throws -> Void) { self.visit = visit }

    private func send(_ event: Event, parser: XMLParser) {
        do {
            guard depth <= 128 else { throw DocumentError.large }
            try visit(event)
        } catch {
            failure = error
            parser.abortParsing()
        }
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes attrs: [String: String] = [:]) {
        depth += 1
        send(.start(name, attrs), parser: parser)
    }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        send(.end(name), parser: parser)
        depth -= 1
    }
    func parser(_ parser: XMLParser, foundCharacters text: String) { send(.text(text), parser: parser) }
    func parser(_ parser: XMLParser, foundCDATA data: Data) {
        if let text = String(data: data, encoding: .utf8) { send(.text(text), parser: parser) }
    }
}

// Render only local text and embedded bitmap resources. Office relationships
// that point outside the archive are never fetched or handed to a browser.
extension DocumentPackage {
    struct OfficePage {
        let preview: DocumentPreviewPage
        let text: String
    }

    private func pictures(for path: String) throws -> [String: String] {
        let directory = (path as NSString).deletingLastPathComponent
        let name = (path as NSString).lastPathComponent
        let rels = directory + "/_rels/" + name + ".rels"
        guard files[rels] != nil else { return [:] }
        var map = [String: String]()
        try xml(rels) { event in
            if case .start("Relationship", let attrs) = event, let id = attrs["Id"],
               attrs["TargetMode"] != "External",
               let target = relative(attrs["Target"], to: path), files[target] != nil,
               target.hasPrefix("ppt/media/") || target.hasPrefix("word/media/") {
                map[id] = target
            }
        }
        return map
    }

    private struct PageBuilder {
        var pages: [OfficePage] = []
        var bytes = 0
        var readBudget = 128 * 1024 * 1024
        var items: [OfficeItem] = []
        var size = CGSize(width: 612, height: 792)
        var background = UIColor.white

        mutating func finish(_ package: DocumentPackage) throws {
            try Task.checkCancellation()
            guard pages.count < 120, max(size.width, size.height) <= 4096, min(size.width, size.height) >= 32,
                  items.count <= 4096 else { throw DocumentError.large }
            let pageSize = size
            let format = UIGraphicsImageRendererFormat()
            format.opaque = true
            format.scale = min(2, 1440 / max(size.width, size.height))
            let frame = CGRect(origin: .zero, size: pageSize)
            let layer = items
            let paper = background
            var remaining = readBudget
            let jpeg = try autoreleasepool { () throws -> Data in
                var renderError: Error?
                let data = UIGraphicsImageRenderer(size: pageSize, format: format).jpegData(withCompressionQuality: 0.84) { renderer in
                    paper.setFill()
                    renderer.fill(frame)
                    for item in layer {
                        guard frame.intersects(item.rect), renderError == nil else { continue }
                        renderer.cgContext.saveGState()
                        defer { renderer.cgContext.restoreGState() }
                        if item.rotation != 0 {
                            renderer.cgContext.translateBy(x: item.rect.midX, y: item.rect.midY)
                            renderer.cgContext.rotate(by: item.rotation)
                            renderer.cgContext.translateBy(x: -item.rect.midX, y: -item.rect.midY)
                        }
                        if let color = item.fill {
                            color.setFill()
                            if item.ellipse { UIBezierPath(ovalIn: item.rect).fill() }
                            else { renderer.fill(item.rect) }
                        }
                        if let path = item.picture {
                            do {
                                let bytes = try package.read(path, limit: min(remaining, 16 * 1024 * 1024))
                                remaining -= bytes.count
                                if let image = Documents.thumbnail(bytes, maxPixel: 1440) {
                                    image.draw(in: item.rect)
                                }
                            } catch { renderError = error }
                        }
                        if let text = item.content {
                            let area = item.rect.insetBy(dx: item.padding, dy: item.padding)
                            if area.width > 0, area.height > 0 {
                                text.draw(with: area, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
                            }
                        }
                    }
                }
                if let renderError { throw renderError }
                return data
            }
            readBudget = remaining
            bytes += jpeg.count
            guard bytes <= 48 * 1024 * 1024 else { throw DocumentError.large }
            let image = DocumentPreviewPage(width: size.width, height: size.height, image: jpeg, png: false)
            let text = items.compactMap { $0.content?.string }.joined(separator: "\n")
            pages.append(OfficePage(preview: image, text: text))
            items.removeAll(keepingCapacity: true)
            background = .white
        }
    }

    private struct OfficeItem {
        var rect: CGRect
        var fill: UIColor?
        var ellipse = false
        var rotation: CGFloat = 0
        var picture: String?
        var content: NSAttributedString?
        var padding: CGFloat = 0
    }

    private struct OfficeStyle {
        var size: CGFloat = 12
        var bold = false
        var italic = false
        var underline = false
        var foreground = UIColor.black
        var alignment: NSTextAlignment = .natural

        func run(_ text: String) -> NSAttributedString {
            let base = UIFont.systemFont(ofSize: max(5, min(144, size)), weight: bold ? .bold : .regular)
            var font = base
            if italic, let descriptor = base.fontDescriptor.withSymbolicTraits(base.fontDescriptor.symbolicTraits.union(.traitItalic)) {
                font = UIFont(descriptor: descriptor, size: base.pointSize)
            }
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = alignment
            paragraph.lineBreakMode = .byWordWrapping
            return NSAttributedString(string: text, attributes: [
                .font: font, .foregroundColor: foreground, .paragraphStyle: paragraph,
                .underlineStyle: underline ? NSUnderlineStyle.single.rawValue : 0
            ])
        }

        static func align(_ value: String?) -> NSTextAlignment {
            switch value {
            case "center", "ctr": return .center
            case "right", "end", "r": return .right
            case "justify", "both", "just": return .justified
            default: return .natural
            }
        }
    }

    func officePages(slides: Bool) throws -> [OfficePage] {
        var builder = PageBuilder()
        if slides {
            let paths = try slidePaths()
            builder.size = CGSize(width: 960, height: 540)
            try xml("ppt/presentation.xml") { event in
                if case .start("sldSz", let attrs) = event,
                   let cx = Int(attrs["cx"] ?? ""), let cy = Int(attrs["cy"] ?? ""),
                   (400_000...52_000_000).contains(cx), (400_000...52_000_000).contains(cy) {
                    builder.size = CGSize(width: CGFloat(cx) / 12700, height: CGFloat(cy) / 12700)
                }
            }
            for path in paths {
                try renderSlide(path, builder: &builder)
            }
        } else { try renderWord(builder: &builder) }
        guard !builder.pages.isEmpty else { throw DocumentError.invalid }
        return builder.pages
    }

    private func renderSlide(_ path: String, builder: inout PageBuilder) throws {
        let resources = try pictures(for: path)
        var page = builder
        var item: OfficeItem?
        var body = NSMutableAttributedString(string: "")
        var style = OfficeStyle(size: 20)
        var capture = false, textStyle = false, inBackground = false, solid = false
        var placeholder = "", operations = 0
        func units(_ value: String?) -> CGFloat? {
            guard let n = Int(value ?? ""), (-128_000_000...128_000_000).contains(n) else { return nil }
            return CGFloat(n) / 12700
        }
        try xml(path) { event in
            operations += 1
            guard operations < 80_000, body.length <= 60_000, page.items.count <= 4096 else { throw DocumentError.large }
            switch event {
            case .start("bg", _): inBackground = true
            case .end("bg"): inBackground = false
            case .start("pic", _), .start("sp", _), .start("graphicFrame", _):
                item = OfficeItem(rect: .zero)
                body = NSMutableAttributedString(string: "")
                placeholder = ""
                style = OfficeStyle(size: 20)
            case .start("ph", let attrs):
                placeholder = attrs["type"] ?? "body"
                if ["title", "ctrTitle"].contains(placeholder) { style.size = 32; style.bold = true }
            case .start("prstGeom", let attrs): item?.ellipse = attrs["prst"] == "ellipse"
            case .start("xfrm", let attrs):
                if let rotation = Int(attrs["rot"] ?? "") {
                    item?.rotation = CGFloat(rotation % 21_600_000) * .pi / 10_800_000
                }
            case .start("off", let attrs):
                if let x = units(attrs["x"]), let y = units(attrs["y"]) { item?.rect.origin = CGPoint(x: x, y: y) }
            case .start("ext", let attrs):
                if let w = units(attrs["cx"]), let h = units(attrs["cy"]), w > 0, h > 0 {
                    item?.rect.size = CGSize(width: w, height: h)
                }
            case .start("blip", let attrs):
                if let id = attrs["r:embed"] ?? attrs["embed"] { item?.picture = resources[id] }
            case .start("solidFill", _): solid = true
            case .end("solidFill"): solid = false
            case .start("srgbClr", let attrs) where solid:
                if let hex = attrs["val"], let color = ("#" + hex).tutorColor {
                    if inBackground { page.background = color }
                    else if textStyle { style.foreground = color }
                    else { item?.fill = color }
                }
            case .start("pPr", let attrs): style.alignment = OfficeStyle.align(attrs["algn"])
            case .start("rPr", let attrs), .start("defRPr", let attrs):
                textStyle = true
                if let size = Int(attrs["sz"] ?? "") { style.size = CGFloat(size) / 100 }
                if let bold = attrs["b"] { style.bold = bold == "1" || bold == "true" }
                style.italic = attrs["i"] == "1"
                style.underline = attrs["u"] == "sng"
            case .end("rPr"), .end("defRPr"): textStyle = false
            case .start("t", _): capture = true
            case .text(let text) where capture: body.append(style.run(text))
            case .end("t"): capture = false
            case .start("br", _), .end("p"):
                if body.length > 0 { body.append(style.run("\n")) }
            case .end("pic"), .end("sp"), .end("graphicFrame"):
                guard var shape = item else { return }
                if body.length > 0 { shape.content = body; shape.padding = 4 }
                if shape.rect.isEmpty {
                    let title = ["title", "ctrTitle"].contains(placeholder)
                    let top: CGFloat = title ? 0.04 : 0.24
                    shape.rect = CGRect(x: page.size.width * 0.06, y: page.size.height * top,
                                        width: page.size.width * 0.88, height: page.size.height * (title ? 0.17 : 0.70))
                }
                page.items.append(shape)
                item = nil
                body = NSMutableAttributedString(string: "")
            default: break
            }
        }
        if body.length > 0 {
            let rect = CGRect(origin: .zero, size: page.size).insetBy(dx: 32, dy: 32)
            page.items.append(OfficeItem(rect: rect, content: body))
        }
        try page.finish(self)
        builder = page
    }

    private func renderWord(builder: inout PageBuilder) throws {
        let path = "word/document.xml"
        let resources = try pictures(for: path)
        var page = builder
        var left: CGFloat = 54, right: CGFloat = 54, top: CGFloat = 54, bottom: CGFloat = 54
        // A section commonly declares its paper geometry after all its paragraphs.
        try xml(path) { event in
            switch event {
            case .start("pgSz", let attrs):
                if let w = Int(attrs["w:w"] ?? attrs["w"] ?? ""), let h = Int(attrs["w:h"] ?? attrs["h"] ?? ""),
                   (4000...80_000).contains(w), (4000...80_000).contains(h) {
                    page.size = CGSize(width: CGFloat(w) / 20, height: CGFloat(h) / 20)
                }
            case .start("pgMar", let attrs):
                func margin(_ name: String) -> CGFloat {
                    min(144, max(0, CGFloat(Int(attrs["w:" + name] ?? attrs[name] ?? "") ?? 1080) / 20))
                }
                left = margin("left")
                right = margin("right")
                top = margin("top")
                bottom = margin("bottom")
            default: break
            }
        }
        let width = page.size.width - left - right, end = page.size.height - bottom
        guard width >= 72, end - top >= 72 else { throw DocumentError.invalid }
        var y = top
        var paragraph = NSMutableAttributedString(string: "")
        var style = OfficeStyle(), baseline = OfficeStyle()
        var capture = false, extent = CGSize.zero, operations = 0
        func nextPage() throws {
            try page.finish(self)
            y = top
        }
        func flush() throws {
            guard paragraph.length > 0 else { return }
            let framesetter = CTFramesetterCreateWithAttributedString(paragraph as CFAttributedString)
            var start = 0
            while start < paragraph.length {
                if y + 16 >= end { try nextPage() }
                let rect = CGRect(x: 0, y: 0, width: width, height: end - y)
                let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: start, length: 0),
                                                     CGPath(rect: rect, transform: nil), nil)
                let count = CTFrameGetVisibleStringRange(frame).length
                if count == 0 {
                    if y == top { throw DocumentError.invalid }
                    try nextPage()
                    continue
                }
                let text = paragraph.attributedSubstring(from: NSRange(location: start, length: count))
                let measured = text.boundingRect(with: rect.size, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
                let height = min(end - y, max(16, ceil(measured.height) + 2))
                page.items.append(OfficeItem(rect: CGRect(x: left, y: y, width: width, height: height), content: text))
                start += count
                y += height + 5
                if start < paragraph.length { try nextPage() }
            }
            paragraph = NSMutableAttributedString(string: "")
        }
        try xml(path) { event in
            operations += 1
            guard operations <= 200_000, paragraph.length <= 100_000 else { throw DocumentError.large }
            switch event {
            case .start("p", _): baseline = OfficeStyle(); style = baseline
            case .start("r", _): style = baseline
            case .start("pStyle", let attrs):
                let kind = attrs["w:val"] ?? attrs["val"] ?? ""
                if kind.hasPrefix("Heading") || kind == "Title" {
                    baseline.bold = true
                    baseline.size = kind == "Title" ? 24 : 18
                }
            case .start("jc", let attrs): baseline.alignment = OfficeStyle.align(attrs["w:val"] ?? attrs["val"])
            case .start("b", let attrs): style.bold = (attrs["w:val"] ?? attrs["val"]) != "0"
            case .start("i", let attrs): style.italic = (attrs["w:val"] ?? attrs["val"]) != "0"
            case .start("u", let attrs): style.underline = (attrs["w:val"] ?? attrs["val"]) != "none"
            case .start("color", let attrs):
                if let hex = attrs["w:val"] ?? attrs["val"], let color = ("#" + hex).tutorColor { style.foreground = color }
            case .start("sz", let attrs):
                if let size = Int(attrs["w:val"] ?? attrs["val"] ?? "") { style.size = CGFloat(size) / 2 }
            case .start("t", _): capture = true
            case .text(let text) where capture: paragraph.append(style.run(text))
            case .end("t"): capture = false
            case .end("p"): try flush()
            case .start("tab", _): paragraph.append(style.run("\t"))
            case .start("br", let attrs):
                if (attrs["w:type"] ?? attrs["type"]) == "page" { try flush(); try nextPage() }
                else { paragraph.append(style.run("\n")) }
            case .start("pageBreakBefore", _):
                if !page.items.isEmpty { try nextPage() }
            case .start("extent", let attrs):
                if let w = Int(attrs["cx"] ?? ""), let h = Int(attrs["cy"] ?? ""), w > 0, h > 0 {
                    extent = CGSize(width: CGFloat(w) / 12700, height: CGFloat(h) / 12700)
                }
            case .start("blip", let attrs):
                guard let id = attrs["r:embed"] ?? attrs["embed"], let image = resources[id] else { return }
                try flush()
                if extent == .zero { extent = CGSize(width: 240, height: 180) }
                let room = CGSize(width: min(width, extent.width), height: min(end - top, extent.height))
                let size = Documents.fit(extent, in: room)
                if y + size.height > end { try nextPage() }
                page.items.append(OfficeItem(rect: CGRect(x: left, y: y, width: size.width, height: size.height), picture: image))
                y += size.height + 8
                extent = .zero
            default: break
            }
        }
        try flush()
        if !page.items.isEmpty || page.pages.isEmpty { try page.finish(self) }
        builder = page
    }
}

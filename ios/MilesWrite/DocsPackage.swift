import Foundation
import ZIPFoundation

/// Read entries directly from the archive. Never extract a document's paths to disk.
struct DocumentPackage {
    private let archive: Archive
    private var files: [String: Entry] = [:]

    init(_ data: Data) throws {
        archive = try Archive(data: data, accessMode: .read)
        var remaining: UInt64 = 192 * 1024 * 1024
        for (index, entry) in archive.enumerated() {
            guard index < 20_000, entry.uncompressedSize <= remaining else { throw DocumentError.large }
            remaining -= entry.uncompressedSize
            if entry.type == .directory { continue }
            let path = entry.path
            guard entry.type == .file, !path.hasPrefix("/"), !path.contains("\\"),
                  !path.split(separator: "/").contains(".."), files[path] == nil else { throw DocumentError.invalid }
            files[path] = entry
        }
    }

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

    func sheet() throws -> [[String]] {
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
        var kind = ""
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
                kind = attrs["t"] ?? ""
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
                column += 1
            default: break
            }
        }
        guard let width = rows.map(\.count).max(), width > 0 else { throw DocumentError.invalid }
        return rows.map { $0 + Array(repeating: "", count: width - $0.count) }
    }

    func book() throws -> (pages: [String], cover: Data?) {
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
        var cover = coverID.flatMap { manifest[$0] }
        var pages: [String] = [], visited = Set<String>(), length = 0
        func append(_ content: String) throws {
            let cleaned = content.replacingOccurrences(of: "[ \t\r]+", with: " ", options: .regularExpression)
                .replacingOccurrences(of: " *\n *", with: "\n", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let chars = Array(cleaned.utf16)
            length += chars.count
            guard length <= 12_000_000 else { throw DocumentError.large }
            var start = 0
            while start < chars.count {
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
            var skipped = 0, content = ""
            let ignore: Set<String> = ["script","style","head","iframe","object","audio","video","noscript"]
            let lines: Set<String> = ["p","h1","h2","h3","h4","h5","h6","br","li","div","section","tr","blockquote"]
            try xml(path) { event in
                switch event {
                case .start(let tag, let attrs):
                    if ignore.contains(tag) { skipped += 1 }
                    guard skipped == 0 else { return }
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
                case .text(let value) where skipped == 0: content += value
                default: break
                }
                guard pages.count < 100_000 else { throw DocumentError.large }
            }
            try append(content)
        }
        if pages.isEmpty, let cover { pages.append("\u{2}" + cover) }
        guard !pages.isEmpty, pages.count < 100_000 else { throw DocumentError.invalid }
        let thumbnail = cover.flatMap { try? read($0) }.flatMap { Documents.thumbnail($0, maxPixel: 1080) }
        return (pages, thumbnail?.jpegData(compressionQuality: 0.9))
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

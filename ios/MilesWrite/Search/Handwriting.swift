import PencilKit
import UIKit

enum InkOptions {
    static var interval: Int {
        let value = UserDefaults.standard.integer(forKey: "inkInterval")
        return [15, 30, 60].contains(value) ? value : 30
    }
    static var enabled: Bool { UserDefaults.standard.bool(forKey: "localOCR") }
    static var images: Bool { UserDefaults.standard.bool(forKey: "imageOCR") }
    static var mode: String { UserDefaults.standard.string(forKey: "inkEngine") ?? "pencil" }
    static var model: SearchModel {
        if mode == "medium" { return .medium }
        if mode == "small" || images { return .small }
        return .vision
    }
    static func scope(_ book: Notebook) -> String {
        let root = URL.applicationSupportDirectory.standardizedFileURL.path
        let path = book.directory.standardizedFileURL.path
        let relative = path.hasPrefix(root + "/") || path == root ? String(path.dropFirst(root.count)) : path
        return SearchStore.hash(Data(relative.utf8))
    }
    static func languageKey(_ book: Notebook) -> String { "inkLanguage." + scope(book) + book.id.uuidString }
    static func language(_ book: Notebook?) -> String {
        guard let book else { return "zh-Hans" }
        return UserDefaults.standard.string(forKey: languageKey(book)) ?? "zh-Hans"
    }
    static func googleTag(_ language: String) -> String {
        let preferred = language == "auto" ? Locale.preferredLanguages.first ?? "" : language
        if preferred.hasPrefix("en") { return "en-US" }
        return preferred.hasPrefix("zh-Hant") ? "zh-Hani-TW" : "zh-Hani-CN"
    }
    @available(iOS 27.0, *)
    static func reader(_ language: String) -> PKStrokeRecognizer {
        if language == "auto" { return PKStrokeRecognizer() }
        let supported = PKStrokeRecognizer.supportedLanguages
        let codes = language == "mixed" ? ["zh-Hans", "en-US", "zh-Hant"] : [language, "en-US"]
        let languages = codes.compactMap { code -> Locale.Language? in
            let target = Locale.Language(identifier: code)
            if supported.contains(target) { return target }
            return supported.first { $0.languageCode == target.languageCode && $0.script == target.script }
        }
        return PKStrokeRecognizer(preferredLanguages: languages.isEmpty ? nil : languages)
    }

    static func normalized(_ drawing: PKDrawing) -> PKDrawing {
        let transform = recognitionTransform(drawing)
        return transform.isIdentity ? drawing : drawing.transformed(using: transform)
    }

    static func recognitionTransform(_ drawing: PKDrawing) -> CGAffineTransform {
        let heights = drawing.strokes.map(\.renderBounds).filter {
            $0.height > 1 && $0.width < $0.height * 4 && $0.height.isFinite
        }.map(\.height).sorted()
        guard !heights.isEmpty else { return .identity }
        let height = heights[heights.count * 3 / 4]
        guard height < 12 || height > 44 else { return .identity }
        let scale = min(8, max(0.125, 22 / height))
        let origin = drawing.bounds.origin
        guard origin.x.isFinite, origin.y.isFinite else { return .identity }
        return CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: -origin.x * scale, ty: -origin.y * scale)
    }
    static func bitmap(_ drawing: PKDrawing) -> CGImage? {
        let rect = drawing.bounds.insetBy(dx: -2, dy: -2)
        let scale = min(4, 1920 / max(rect.width, rect.height))
        guard scale.isFinite, scale > 0, rect.height * scale > 1 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        return UIGraphicsImageRenderer(size: rect.size, format: format).image { context in
            let box = CGRect(origin: .zero, size: rect.size)
            UIColor.white.setFill()
            context.fill(box)
            context.cgContext.beginTransparencyLayer(auxiliaryInfo: nil)
            drawing.image(from: rect, scale: scale).draw(at: .zero)
            UIColor.black.setFill()
            context.cgContext.setBlendMode(.sourceIn)
            context.cgContext.fill(box)
            context.cgContext.endTransparencyLayer()
        }.cgImage
    }
}

/// One protected file per workspace. No ink samples, synchronization or training.
struct InkCorrections: Codable {
    var lines: [String: String] = [:]
    var terms: [String] = []
    static func url(_ book: Notebook) -> URL {
        URL.applicationSupportDirectory.appending(path: "LocalInkHints").appending(path: InkOptions.scope(book) + ".corrections")
    }
    static func load(_ book: Notebook?) throws -> Self {
        guard let book, FileManager.default.fileExists(atPath: url(book).path) else { return Self() }
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url(book)))
    }
    func save(_ book: Notebook) throws {
        let file = Self.url(book)
        var folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try folder.setResourceValues(flags)
        try JSONEncoder().encode(self).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        UserDefaults.standard.set(UUID().uuidString, forKey: "inkRevision." + InkOptions.scope(book))
    }
    // Erasing can change only a mask, including the outline of a dot whose
    // centerline is unchanged. Hash path-local geometry so moving a whole page
    // keeps its corrections. Unmasked lines keep their existing keys.
    static func maskDigest(_ stroke: PKStroke) -> String? {
        guard let mask = stroke.mask else { return nil }
        var bytes = Data([mask.usesEvenOddFillRule ? 1 : 0])
        mask.cgPath.applyWithBlock { pointer in
            let element = pointer.pointee
            bytes.append(UInt8(element.type.rawValue))
            let count: Int
            switch element.type {
            case .moveToPoint, .addLineToPoint: count = 1
            case .addQuadCurveToPoint: count = 2
            case .addCurveToPoint: count = 3
            case .closeSubpath: count = 0
            @unknown default: count = 0
            }
            for i in 0..<count {
                for value in [element.points[i].x, element.points[i].y] {
                    var bits = Double(value).bitPattern.littleEndian
                    withUnsafeBytes(of: &bits) { bytes.append(contentsOf: $0) }
                }
            }
        }
        return SearchStore.hash(bytes)
    }

    static func key(_ book: Notebook?, _ strokes: [PKStroke]) -> String {
        let identities = strokes.map { stroke in
            let base = [stroke.groupKey, String(stroke.randomSeed), String(stroke.path.count)].joined(separator: "-")
            guard let digest = maskDigest(stroke) else { return base }
            return base + "-" + digest
        }
        return (book?.id.uuidString ?? "") + "." + SearchStore.hash(Data(identities.joined(separator: "/").utf8))
    }
    func rank(_ values: [String]) -> [String] {
        guard !terms.isEmpty else { return values }
        let preferred = values.filter { value in terms.contains { value.contains($0) } }
        return preferred + values.filter { !preferred.contains($0) }
    }
}

extension BoardSearchIndex {
    struct Reading {
        var choices: [String] = []
        var variants: [String] = []

        var searchVariants: [String] {
            (choices + variants).filter { !BoardSearchIndex.fold($0).isEmpty }
        }
    }
    func readLine(_ original: PKDrawing, language: String, automatic pass: HandwritingPass?, review: Bool) async throws -> Reading {
        guard !original.strokes.isEmpty else { return Reading() }
        try checkHandwriting(pass)
        try await LocalWorkScheduler.shared.checkpoint(.recognition)
        try checkHandwriting(pass)
        let index = pass != nil
        #if DEBUG && targetEnvironment(simulator)
        if let lineReaderForTesting {
            let reading = lineReaderForTesting(index)
            try checkHandwriting(pass)
            return reading
        }
        #endif
        let timing = BoardSignposts.begin("Handwriting inference")
        defer { BoardSignposts.end("Handwriting inference", timing) }
        let drawing = InkOptions.normalized(original)
        var result = Reading()
        func add(_ value: String?) {
            if let text = value?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
               !result.choices.contains(text) { result.choices.append(text) }
        }
        var legacy = true
        if #available(iOS 27.0, *) {
            legacy = false
            let reader = InkOptions.reader(language)
            await reader.updateDrawing(drawing)
            try checkHandwriting(pass)
            add(await reader.recognizedText())
            if index {
                try checkHandwriting(pass)
                let variants = await reader.indexableContent
                if let variants { result.variants.append(variants) }
            }
        }
        let mode = InkOptions.mode
        let missing = result.choices.isEmpty || (result.choices.first?.count ?? 0) * 22 < original.strokes.count
        try checkHandwriting(pass)
        if mode == "google" {
            let tag = InkOptions.googleTag(language)
            if let candidates = try? await DigitalInkReader.read(drawing, tag: tag) {
                candidates.forEach { add($0) }
            }
        }
        if index {
            try checkHandwriting(pass)
            try requireInkEngine()
        }
        if ["small", "medium"].contains(mode), review || missing || legacy,
           let engine, engine.model.rawValue == mode, let image = InkOptions.bitmap(drawing) {
            // A cold indexed pass cannot commit a system-only fallback under a
            // Paddle fingerprint if its installed files have disappeared.
            let ticket = workspaceEpoch
            let value = try await LocalInferenceGate.recognition(index ? .background : .interactive) {
                try self.checkHandwriting(pass)
                guard self.workspaceEpoch == ticket, self.engine === engine, InkOptions.mode == mode else {
                    throw CancellationError()
                }
                if index { try engine.restoreIfNeeded() }
                return try? engine.readLine(image)
            }
            if let value {
                add(value.text)
                result.variants.append(contentsOf: value.alternatives)
            }
        }
        if (result.choices.isEmpty && (legacy || mode == "pencil" || mode == "google")) ||
            (mode == "vision" && (review || missing)) {
            try checkHandwriting(pass)
            let words = try await recognizeInk(drawing, language: language, automatic: pass)
            add(words.map(\.text).joined(separator: " "))
            result.variants.append(contentsOf: words.flatMap(\.alternatives))
        }
        try checkHandwriting(pass)
        return result
    }

    func readings(_ drawing: PKDrawing, rect: CGRect, book: Notebook?, review: Bool = true) async throws -> [String] {
        let selected = Self.selection(drawing, rect: rect)
        guard !selected.strokes.isEmpty else { return [] }
        try SearchModel.checkPower()
        manualInk.begin()
        beginRuntime(.ocr)
        defer { manualInk.end(); endRuntime(.ocr) }
        let hints = try InkCorrections.load(book)
        let language = InkOptions.language(book)
        var rows = [[String]]()
        for line in try await lines(selected, key: nil) {
            let drawing = PKDrawing(strokes: line.strokes)
            var result = try await readLine(drawing, language: language, automatic: nil, review: review)
            result.choices = hints.rank(result.choices)
            if let corrected = hints.lines[InkCorrections.key(book, line.strokes)] { result.choices.insert(corrected, at: 0) }
            rows.append(result.choices)
        }
        var choices = [String]()
        for i in 0..<(rows.map(\.count).max() ?? 0) {
            let text = rows.map { $0.indices.contains(i) ? $0[i] : ($0.first ?? "") }.joined(separator: "\n")
            if !text.isEmpty && !choices.contains(text) { choices.append(text) }
        }
        return choices
    }

    func correct(_ book: Notebook, drawing: PKDrawing, rect: CGRect, text: String?, remember: Bool) async throws -> InkCorrections {
        let rows = try await lines(Self.selection(drawing, rect: rect), key: nil)
        let values = text?.components(separatedBy: "\n") ?? []
        guard !rows.isEmpty, text == nil || rows.count == values.count else { throw SearchModelError.changed }
        let before = try InkCorrections.load(book)
        var hints = before
        for (index, row) in rows.enumerated() {
            let key = InkCorrections.key(book, row.strokes)
            let value = text == nil ? "" : values[index].trimmingCharacters(in: .whitespacesAndNewlines)
            hints.lines[key] = value.isEmpty ? nil : value
            if remember && !value.isEmpty && value.count <= 48 && !hints.terms.contains(value) {
                hints.terms = Array((hints.terms + [value]).suffix(128))
            }
        }
        try hints.save(book)
        if InkOptions.enabled {
            Task(priority: LocalWorkScheduler.automaticIndexPriority()) { await self.warm(book) }
        }
        return before
    }
}

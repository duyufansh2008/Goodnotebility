import Accelerate
import CryptoKit
import Foundation
import PencilKit

/// All inference is performed by the search actor. Inputs are the ordered
/// measured strokes, not flattened page images or speculative Pencil samples.
final class SearchTemporal {
    struct Point {
        let x: Double, y: Double, t: Double
        init(_ x: Double, _ y: Double, _ t: Double) { self.x = x; self.y = y; self.t = t }
    }
    typealias Stroke = [Point]
    private struct Bucket: Decodable {
        let count: Int, labels: String, values: Data
    }
    private struct Catalog: Decodable {
        let version: Int, buckets: [Bucket]
    }
    private struct Network: Decodable {
        let version: Int, labels: String
        let hidden, output, bias, offset: [Float]
    }
    private struct Prototypes {
        let labels: [String]
        let features: [Float]
    }
    struct Candidate {
        let text: String
        let confidence: Float
    }
    enum Mode: String, CaseIterable {
        case mixed = "自动", hanzi = "汉字", latin = "字母", math = "数学"
    }
    private let network: Network
    private let classes: [Character]
    private var prototypes = [Int: Prototypes]()

    init(hanzi: URL, notation: URL) throws {
        let decoder = JSONDecoder()
        let file = try decoder.decode(Catalog.self, from: Data(contentsOf: hanzi))
        let net = try decoder.decode(Network.self, from: Data(contentsOf: notation))
        guard file.version == 1, net.version == 1, net.labels.count == 86,
              net.hidden.count == 73 * 96, net.bias.count == 96,
              net.output.count == 96 * 86, net.offset.count == 86 else { throw SearchModelError.invalid }
        network = net
        classes = Array(net.labels)
        var count = 0
        for bucket in file.buckets {
            let labels = bucket.labels.unicodeScalars.map { String($0) }
            guard (1...33).contains(bucket.count), prototypes[bucket.count] == nil,
                  bucket.values.count == labels.count * bucket.count * 8 else { throw SearchModelError.invalid }
            prototypes[bucket.count] = Prototypes(labels: labels, features: bucket.values.map { Float($0) })
            count += labels.count
        }
        guard count == 9574 else { throw SearchModelError.invalid }
    }

    // Parameterize by distance along pen-down segments. A lift contributes
    // no artificial straight connector. Preserve relative sampling time.
    static func resample(_ strokes: [Stroke], to count: Int) -> [Point] {
        var flat = [Point]()
        var lengths = [Double]()
        var length = 0.0
        for stroke in strokes {
            for (i, p) in stroke.enumerated() {
                if i > 0 {
                    let q = stroke[i - 1]
                    length += hypot(p.x - q.x, p.y - q.y)
                }
                lengths.append(length)
                flat.append(p)
            }
        }
        guard let first = flat.first, let last = flat.last, length.isFinite else { return [] }
        let duration = last.t - first.t
        var index = 0
        return (0..<count).map { i in
            let f = Double(i) / Double(count - 1)
            let seek = length * f
            while index + 1 < flat.count && lengths[index + 1] <= seek { index += 1 }
            let next = min(flat.count - 1, index + 1)
            let p = flat[index], q = flat[next]
            let k = (seek - lengths[index]) / max(1e-9, lengths[next] - lengths[index])
            let time = p.t + (q.t - p.t) * k
            let relative = duration > 0 ? max(0, min(1, (time - first.t) / duration)) : f
            return Point(p.x + (q.x - p.x) * k, p.y + (q.y - p.y) * k, relative - f)
        }
    }

    static func signature(_ strokes: [Stroke]) -> Data {
        guard !strokes.isEmpty, strokes.count <= 33 else { return Data() }
        let points = strokes.flatMap { resample([$0], to: 4) }
        guard points.count == strokes.count * 4 else { return Data() }
        let xs = points.map(\.x), ys = points.map(\.y)
        let left = xs.min()!, top = ys.min()!
        let w = xs.max()! - left, h = ys.max()! - top
        let span = max(w, h, 1e-6)
        guard span.isFinite else { return Data() }
        let sx = 0.7 * w + 0.3 * span, sy = 0.7 * h + 0.3 * span
        var key = Data(capacity: points.count * 2)
        func byte(_ v: Double) -> UInt8 { UInt8((255 * max(0, min(1, 0.5 + v))).rounded()) }
        for p in points {
            key.append(byte((p.x - left - w / 2) / sx))
            key.append(byte((p.y - top - h / 2) / sy))
        }
        return key
    }

    func chinese(_ signature: Data) -> [Candidate] {
        guard !signature.isEmpty, signature.count.isMultiple(of: 8),
              let bucket = prototypes[signature.count / 8] else { return [] }
        let input = signature.map { Float($0) }
        var best = [(Int, Float)]()
        // Evaluate only the matching stroke-count bucket, in contiguous rows.
        input.withUnsafeBufferPointer { sample in
            bucket.features.withUnsafeBufferPointer { matrix in
                for i in bucket.labels.indices {
                    var distance: Float = 0
                    vDSP_distancesq(sample.baseAddress!, 1, matrix.baseAddress! + i * input.count, 1,
                                    &distance, vDSP_Length(input.count))
                    if best.count == 3 && best[2].1 <= distance { continue }
                    best.append((i, distance))
                    best.sort { $0.1 < $1.1 }
                    if best.count > 3 { best.removeLast() }
                }
            }
        }
        return best.map { index, distance in
            let mse = distance / Float(input.count * 255 * 255)
            // A ranking score for the fusion policy, not a calibrated probability.
            return Candidate(text: bucket.labels[index], confidence: exp(-mse * 38))
        }
    }

    func notation(_ strokes: [Stroke], mode: Mode, timing: InkTiming = InkTiming()) -> [Candidate] {
        guard !strokes.isEmpty, strokes.count <= 5 else { return [] }
        let all = strokes.flatMap { $0 }
        guard let left = all.map(\.x).min(), let top = all.map(\.y).min(),
              let right = all.map(\.x).max(), let bottom = all.map(\.y).max() else { return [] }
        let w = right - left, h = bottom - top, span = max(w, h)
        guard span.isFinite, span > 0.01 else { return [] }
        let sample = Self.resample(strokes, to: 24)
        guard sample.count == 24 else { return [] }
        var input = [Float]()
        for (i, p) in sample.enumerated() {
            input.append(Float(2 * (p.x - left - w / 2) / span))
            input.append(Float(2 * (p.y - top - h / 2) / span))
            input.append(Float(p.t) - timing.adjustment(i))
        }
        input.append(Float(strokes.count) / 3)
        let hidden = Self.layer(input, network.hidden, network.bias).map { max(0, $0) }
        let logits = Self.layer(hidden, network.output, network.offset)
        let order = classes.indices.filter { i in
            let asciiLetter = classes[i].isASCII && classes[i].isLetter
            if mode == .latin { return asciiLetter }
            if mode == .math { return !asciiLetter }
            return true
        }.sorted { logits[$0] > logits[$1] }
        guard let first = order.first else { return [] }
        let total = order.reduce(Float.zero) { $0 + exp(logits[$1] - logits[first]) }
        return order.prefix(3).map { i in
            Candidate(text: String(classes[i]), confidence: exp(logits[i] - logits[first]) / total)
        }
    }

    private static func layer(_ input: [Float], _ weights: [Float], _ bias: [Float]) -> [Float] {
        var output = bias
        input.withUnsafeBufferPointer { x in
            weights.withUnsafeBufferPointer { matrix in
                for i in output.indices {
                    var dot: Float = 0
                    vDSP_dotpr(x.baseAddress!, 1, matrix.baseAddress! + i * input.count, 1,
                               &dot, vDSP_Length(input.count))
                    output[i] += dot
                }
            }
        }
        return output
    }


    struct Fusion {
        var text: String
        var alternatives: [String]
        var signatures: [Data]
    }

    // Split on real horizontal whitespace, using the raster hypothesis only
    // when Chinese components (e.g. 亻+ 尔) would otherwise be split apart.
    private static func groups(_ row: PaddleSearch.Line, image: [Character], mode: Mode) -> [[PKStroke]] {
        let strokes = row.strokes
        guard !strokes.isEmpty, strokes.count <= 384, row.bounds.height > 0,
              strokes.allSatisfy({ ($0.mask == nil || $0.hasMilesFootprint) && !$0.path.isEmpty && $0.path.count <= 4096 }) else { return [] }
        let ratio = row.bounds.width / row.bounds.height
        if (mode == .hanzi || image.first.map(isChinese) == true) && ratio < 1.45 && image.count <= 1 {
            return [strokes]
        }
        let byX = strokes.indices.sorted { strokes[$0].renderBounds.minX < strokes[$1].renderBounds.minX }
        var right = -CGFloat.infinity
        var regions = [[Int]]()
        for index in byX {
            let bounds = strokes[index].renderBounds
            if bounds.minX > right + row.bounds.height * 0.025 { regions.append([]) }
            regions[regions.count - 1].append(index)
            right = max(right, bounds.maxX)
        }
        if image.count > 1 && image.count <= 24 && image.count != regions.count && image.allSatisfy(isChinese) {
            let width = row.bounds.width / CGFloat(image.count)
            if width > row.bounds.height * 0.42 && width < row.bounds.height * 1.6 {
                var cells = [[PKStroke]](repeating: [], count: image.count)
                for stroke in strokes {
                    let position = (stroke.renderBounds.midX - row.bounds.minX) / width
                    guard position.isFinite, position >= 0, position < CGFloat(image.count) else { return [] }
                    cells[Int(position)].append(stroke)
                }
                if cells.allSatisfy({ !$0.isEmpty }) { return cells }
            }
        }
        guard regions.count <= 48 else { return [] }
        return regions.map { group in group.sorted().map { strokes[$0] } }
    }

    static func isChinese(_ value: Character) -> Bool {
        guard let scalar = value.unicodeScalars.first else { return false }
        return (0x3400...0x9fff).contains(scalar.value) || (0x20000...0x323af).contains(scalar.value)
    }

    private static func traces(_ glyph: [PKStroke]) -> [Stroke] {
        var strokes = [Stroke]()
        var time = 0.0
        for stroke in glyph {
            let path = stroke.path
            let step = max(1, path.count / 256)
            var trace = [Point]()
            var indices = Array(stride(from: 0, to: path.count, by: step))
            if indices.last != path.count - 1 { indices.append(path.count - 1) }
            for i in indices {
                let sample = path[i]
                let p = sample.location.applying(stroke.transform)
                guard p.x.isFinite, p.y.isFinite, abs(p.x) < 1e9, abs(p.y) < 1e9,
                      sample.timeOffset.isFinite else { return [] }
                let t = time + max(0, sample.timeOffset - path[0].timeOffset)
                trace.append(Point(Double(p.x), Double(p.y), t))
            }
            time = (trace.last?.t ?? time) + 0.005
            strokes.append(trace)
        }
        return strokes
    }

    func fuse(_ row: PaddleSearch.Line, image: String, confidence: Float,
              mode: Mode, personal: InkCorrections, trainer: InkTrainer? = nil) throws -> Fusion {
        let fallback = Fusion(text: image, alternatives: [], signatures: [])
        let printed = Array(image.filter { !$0.isWhitespace })
        let groups = Self.groups(row, image: printed, mode: mode)
        guard !groups.isEmpty else { return fallback }
        let aligned = printed.count == groups.count
        var signatures = [Data](), glyphs = [String](), best = [String](), suggestions = [[String]]()
        var learned = false
        for (i, glyph) in groups.enumerated() {
            try SearchModel.checkPower()
            let strokes = Self.traces(glyph)
            let signature = Self.signature(strokes)
            guard !signature.isEmpty else { return fallback }
            signatures.append(signature)
            let hint = aligned ? String(printed[i]) : ""
            let cjk = chinese(signature)
            let letters = notation(strokes, mode: mode, timing: trainer?.timing ?? InkTiming())
            let preferChinese = mode == .hanzi || (mode == .mixed &&
                (strokes.count >= 5 || hint.first.map(Self.isChinese) == true ||
                 (strokes.count >= 3 && (cjk.first?.confidence ?? 0) > 0.85)))
            let choices = preferChinese ? cjk + letters : letters + cjk
            guard let lead = choices.first else { return fallback }
            if mode == .mixed && aligned && hint == lead.text && confidence >= 0.96 && lead.confidence >= 0.9 {
                trainer?.collect(signature, label: hint)
            }
            var selected = lead.text
            if mode == .mixed && !hint.isEmpty {
                let agreement = choices.prefix(3).contains { $0.text == hint }
                if agreement || confidence >= 0.72 || lead.confidence < 0.8 { selected = hint }
            }
            if let correction = personal.match(signature, allowAutomatic: hint.isEmpty || confidence < 0.85),
               mode == .mixed {
                selected = correction
                learned = true
            }
            glyphs.append(selected)
            best.append(lead.text)
            suggestions.append(choices.map(\.text))
        }
        let fused = glyphs.joined()
        let result: String
        if mode != .mixed || image.isEmpty || learned {
            result = fused
        } else if !aligned || fused == String(printed) {
            result = image
        } else { result = fused }
        var alternatives = [String]()
        func offer(_ value: String) {
            if !value.isEmpty && value != result && !alternatives.contains(value) && alternatives.count < 16 {
                alternatives.append(value)
            }
        }
        offer(image)
        offer(best.joined())
        for i in glyphs.indices {
            for variant in suggestions[i] where variant != glyphs[i] {
                var changed = glyphs
                changed[i] = variant
                offer(changed.joined())
            }
        }
        return Fusion(text: result, alternatives: alternatives, signatures: signatures)
    }
}

/// Manual corrections and automatic examples have separate budgets. Neither
/// contains original coordinates, wall-clock times, board identifiers or queries.
struct InkCorrections: Codable, Sendable {
    private struct Example: Codable, Sendable {
        let signature: Data
        let replacement: String
    }
    private var examples: [Example] = []
    private var automatic: [Example]?
    var count: Int { examples.count }
    var automaticCount: Int { automatic?.count ?? 0 }

    static func file(workspace: String) -> URL {
        let id = SHA256.hash(data: Data(workspace.utf8)).map { String(format: "%02x", $0) }.joined()
        return URL.applicationSupportDirectory.appending(path: "LocalInkHints")
            .appending(path: id + ".json")
    }

    static func read(_ file: URL) -> Self {
        guard let data = try? Data(contentsOf: file), data.count <= 256 * 1024,
              let contents = try? JSONDecoder().decode(Self.self, from: data),
              contents.count <= 96, contents.automaticCount <= 256 else { return InkCorrections() }
        return contents
    }

    func write(_ file: URL) throws {
        try Self.save(self, to: file)
    }

    static func save<T: Encodable>(_ profile: T, to file: URL) throws {
        var folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var keys = URLResourceValues()
        keys.isExcludedFromBackup = true
        try folder.setResourceValues(keys)
        try JSONEncoder().encode(profile).write(to: file, options: [.atomic, .completeFileProtection])
    }

    mutating func remember(_ signature: Data, as text: String) {
        guard !signature.isEmpty, signature.count <= 264, text.count == 1,
              text.utf8.count <= 16, text.first?.isWhitespace == false else { return }
        examples.removeAll { $0.signature == signature }
        examples.insert(Example(signature: signature, replacement: text), at: 0)
        if examples.count > 96 { examples.removeLast() }
    }

    @discardableResult mutating func sample(_ signature: Data, label: String, confirmed: Bool) -> Bool {
        guard !signature.isEmpty, signature.count <= 264, label.count == 1, label.utf8.count <= 16,
              label.first?.isWhitespace == false, !examples.contains(where: { $0.signature == signature }) else { return false }
        if let entry = automatic?.first(where: { $0.signature == signature }) {
            guard confirmed && entry.replacement != label else { return false }
            automatic?.removeAll { $0.signature == signature }
        }
        if automatic == nil { automatic = [] }
        automatic?.insert(Example(signature: signature, replacement: label), at: 0)
        if automaticCount > 256 { automatic?.removeLast() }
        return true
    }

    func match(_ signature: Data, allowAutomatic: Bool = true) -> String? {
        guard !signature.isEmpty, signature.count <= 264 else { return nil }
        if let manual = nearest(signature, in: examples, threshold: 36) { return manual }
        guard allowAutomatic, let automatic else { return nil }
        return nearest(signature, in: automatic, threshold: 16)
    }

    private func nearest(_ signature: Data, in pool: [Example], threshold: Int) -> String? {
        var closest = threshold * signature.count
        var result: String?
        for example in pool where example.signature.count == signature.count {
            var distance = 0
            for (a, b) in zip(example.signature, signature) {
                let delta = Int(a) - Int(b)
                distance += delta * delta
                if distance >= closest { break }
            }
            if distance < closest {
                closest = distance
                result = example.replacement
            }
        }
        return result
    }
}

struct InkTranscript: Sendable {
    struct Line: Sendable {
        let text: String
        let choices: [String]
        let signatures: [Data]
    }
    var lines: [Line] = []
    var text: String { lines.map(\.text).joined(separator: "\n") }

    func changedGlyphs(_ revised: String) -> [(Data, String)] {
        let edits = revised.components(separatedBy: "\n")
        guard edits.count == lines.count else { return [] }
        var changes = [(Data, String)]()
        for (line, edited) in zip(lines, edits) {
            let before = Array(line.text.filter { !$0.isWhitespace })
            let after = Array(edited.filter { !$0.isWhitespace })
            guard line.signatures.count == after.count, after.count == before.count else { continue }
            for i in after.indices where before[i] != after[i] {
                changes.append((line.signatures[i], String(after[i])))
            }
        }
        return changes
    }
}

/// One running mean of relative time at 24 path fractions. No drawing is
/// retained. At 64 observations the update becomes an exponential moving mean.
struct InkTiming: Codable, Sendable {
    private(set) var count = 0
    private var drift = [Float](repeating: 0, count: 24)

    static func file(workspace: String) -> URL {
        InkCorrections.file(workspace: workspace).deletingPathExtension().appendingPathExtension("motion")
    }

    static func read(workspace: String) -> Self {
        guard let data = try? Data(contentsOf: file(workspace: workspace)), data.count <= 4096,
              let profile = try? JSONDecoder().decode(Self.self, from: data),
              profile.drift.count == 24, (1...64).contains(profile.count) else { return Self() }
        return profile
    }

    mutating func update(_ points: [InkSample]) -> Bool {
        guard (6...2048).contains(points.count), let a = points.first, let b = points.last,
              (0.035...3.0).contains(b.time - a.time) else { return false }
        var path = SearchTemporal.Stroke()
        var length = 0.0
        for p in points {
            let x = Double(p.point.x), y = Double(p.point.y)
            guard x.isFinite, y.isFinite, p.time.isFinite else { return false }
            if let previous = path.last {
                guard previous.t < p.time else { return false }
                length += hypot(x - previous.x, y - previous.y)
            }
            path.append(SearchTemporal.Point(x, y, p.time))
        }
        guard length >= 3, length.isFinite else { return false }
        let sample = SearchTemporal.resample([path], to: 24)
        guard sample.count == 24 else { return false }
        count = min(count + 1, 64)
        for i in sample.indices {
            let delta = max(-0.15, min(0.15, Float(sample[i].t)))
            drift[i] += (delta - drift[i]) / Float(count)
        }
        return true
    }

    func adjustment(_ index: Int) -> Float {
        guard count >= 8, drift.indices.contains(index) else { return 0 }
        return max(-0.04, min(0.04, drift[index] * 0.3))
    }
}

/// One transient batch per recognition request, confined to BoardSearchIndex.
/// Never train from the personalized prediction itself.
final class InkTrainer {
    static var enabled: Bool { UserDefaults.standard.object(forKey: "inkSampling") as? Bool ?? true }
    let timing: InkTiming
    let initial: InkCorrections
    private let file: URL
    private var learned: InkCorrections
    private var changed = false
    private var additions = 0

    init(workspace: String) {
        file = InkCorrections.file(workspace: workspace)
        initial = InkCorrections.read(file)
        learned = initial
        timing = InkTiming.read(workspace: workspace)
    }

    func collect(_ signature: Data, label: String, confirmed: Bool = false) {
        guard additions < 64, Self.enabled else { return }
        if learned.sample(signature, label: label, confirmed: confirmed) {
            changed = true
            additions += 1
        }
    }

    @discardableResult func persist() -> Bool {
        guard changed, Self.enabled, !Task.isCancelled else { return false }
        do { try learned.write(file); return true }
        catch { return false }
    }
}
